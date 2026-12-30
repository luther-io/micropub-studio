import Foundation
import Network
import os

public enum LoopbackHTTPParser {
    public struct RequestLine: Sendable, Equatable {
        public let method: String
        public let path: String
        public let query: String

        public init(method: String, path: String, query: String) {
            self.method = method
            self.path = path
            self.query = query
        }
    }

    public static func isValidScheme(_ scheme: String) -> Bool {
        guard let first = scheme.unicodeScalars.first else { return false }
        let isAlpha = (first.value >= 65 && first.value <= 90) || (first.value >= 97 && first.value <= 122)
        guard isAlpha else { return false }
        return scheme.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 65 && v <= 90)
                || (v >= 97 && v <= 122)
                || (v >= 48 && v <= 57)
                || v == 43 // +
                || v == 45 // -
                || v == 46 // .
        }
    }

    public static func containsControlCharacters(_ string: String) -> Bool {
        string.unicodeScalars.contains { $0.value <= 0x1F || $0.value == 0x7F }
    }

    public static func parseRequestLine(_ requestData: Data) -> RequestLine? {
        guard let text = String(data: requestData, encoding: .utf8) else { return nil }
        // Inspect Unicode scalars so CRLF (`\r\n`, a single Swift Character grapheme cluster) and bare LF/CR are both caught.
        let scalars = text.unicodeScalars
        let firstLine: String
        if let newlineIndex = scalars.firstIndex(where: { $0.value == 0x0D || $0.value == 0x0A }) {
            firstLine = String(scalars[..<newlineIndex])
        } else {
            firstLine = text
        }
        guard !firstLine.isEmpty, !containsControlCharacters(firstLine) else { return nil }

        let tokens = firstLine.split(separator: " ", omittingEmptySubsequences: true)
        guard tokens.count == 3 else { return nil }
        let method = String(tokens[0]).uppercased()
        let target = String(tokens[1])
        let version = String(tokens[2])
        guard version.hasPrefix("HTTP/1."), target.hasPrefix("/") else { return nil }
        guard !containsControlCharacters(target) else { return nil }

        if let qIdx = target.firstIndex(of: "?") {
            let path = String(target[..<qIdx])
            let query = String(target[target.index(after: qIdx)...])
            return RequestLine(method: method, path: path, query: query)
        }
        return RequestLine(method: method, path: target, query: "")
    }

    /// Redirects the browser sheet to `<customScheme>://auth-callback` (optionally with a sanitized query).
    /// Rejects control characters (`\r`, `\n`, etc.) and invalid custom schemes to prevent HTTP response splitting.
    public static func buildRedirectResponse(customScheme: String, query: String = "") -> Data {
        let safeScheme = isValidScheme(customScheme) ? customScheme : "mpcms-studio"
        if containsControlCharacters(query) {
            return buildErrorResponse(status: "400 Bad Request", body: "Invalid callback query")
        }
        let location = query.isEmpty
            ? "\(safeScheme)://auth-callback"
            : "\(safeScheme)://auth-callback?\(query)"
        let response = [
            "HTTP/1.1 302 Found",
            "Location: \(location)",
            "Cache-Control: no-store",
            "Pragma: no-cache",
            "Content-Length: 0",
            "Connection: close",
            "",
            "",
        ].joined(separator: "\r\n")
        return Data(response.utf8)
    }

    public static func buildErrorResponse(status: String, body: String) -> Data {
        let bodyData = Data(body.utf8)
        let response = [
            "HTTP/1.1 \(status)",
            "Content-Type: text/plain; charset=utf-8",
            "Cache-Control: no-store",
            "Content-Length: \(bodyData.count)",
            "Connection: close",
            "",
            body,
        ].joined(separator: "\r\n")
        return Data(response.utf8)
    }
}

/// Temporary `127.0.0.1` loopback HTTP listener used during IndieAuth local-dev sign-in.
/// Captures `code`, `state`, and `iss` strictly in-process over `127.0.0.1` TCP and replies with a
/// queryless `302 Found` to `<customScheme>://auth-callback` solely to dismiss `ASWebAuthenticationSession`.
public final class LoopbackCallbackServer: Sendable {
    public struct Endpoint: Sendable, Equatable {
        public let clientID: URL
        public let redirectURI: URL
        public let port: UInt16

        public init(clientID: URL, redirectURI: URL, port: UInt16) {
            self.clientID = clientID
            self.redirectURI = redirectURI
            self.port = port
        }
    }

    private struct State {
        var listener: NWListener?
        var port: UInt16 = 0
        var activeConnections: [ObjectIdentifier: NWConnection] = [:]
        var capturedCallbackURL: URL?
    }

    private static let maxConcurrentConnections = 8
    private static let readTimeoutSeconds: TimeInterval = 5.0

    private let customScheme: String
    private let queue = DispatchQueue(label: "io.luther.mpcms-studio.loopback-server")
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(customScheme: String = "mpcms-studio") {
        self.customScheme = LoopbackHTTPParser.isValidScheme(customScheme) ? customScheme : "mpcms-studio"
    }

    public func takeCapturedCallbackURL() -> URL? {
        state.withLock { s in
            let url = s.capturedCallbackURL
            s.capturedCallbackURL = nil
            return url
        }
    }

    public func start() async throws -> Endpoint {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw IndieAuthError.loopbackStartFailed(error.localizedDescription)
        }

        let customScheme = self.customScheme
        let queue = self.queue
        let stateLock = self.state

        listener.newConnectionHandler = { [weak self] connection in
            guard let self else {
                connection.cancel()
                return
            }
            let connID = ObjectIdentifier(connection)
            let accepted = stateLock.withLock { s -> Bool in
                guard s.activeConnections.count < Self.maxConcurrentConnections else {
                    return false
                }
                s.activeConnections[connID] = connection
                return true
            }
            guard accepted else {
                connection.cancel()
                return
            }
            self.handle(connection: connection, id: connID, customScheme: customScheme, queue: queue)
        }

        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)

            listener.stateUpdateHandler = { newState in
                switch newState {
                case .ready:
                    let shouldResume = resumed.withLock { done -> Bool in
                        if done { return false }
                        done = true
                        return true
                    }
                    guard shouldResume else { return }
                    if let rawPort = listener.port?.rawValue, rawPort > 0 {
                        stateLock.withLock { $0.port = rawPort }
                        continuation.resume(returning: rawPort)
                    } else {
                        listener.cancel()
                        continuation.resume(throwing: IndieAuthError.loopbackStartFailed("No ephemeral port assigned"))
                    }
                case .failed(let error):
                    let shouldResume = resumed.withLock { done -> Bool in
                        if done { return false }
                        done = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(throwing: IndieAuthError.loopbackStartFailed(error.localizedDescription))
                    }
                case .cancelled:
                    let shouldResume = resumed.withLock { done -> Bool in
                        if done { return false }
                        done = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(throwing: IndieAuthError.cancelled)
                    }
                default:
                    break
                }
            }

            stateLock.withLock {
                $0.listener = listener
                $0.capturedCallbackURL = nil
            }
            listener.start(queue: queue)
        }

        guard
            let clientID = URL(string: "http://127.0.0.1:\(port)/"),
            let redirectURI = URL(string: "http://127.0.0.1:\(port)/callback")
        else {
            stop()
            throw IndieAuthError.loopbackStartFailed("Could not form loopback URLs")
        }
        return Endpoint(clientID: clientID, redirectURI: redirectURI, port: port)
    }

    public func stop() {
        let (listener, connections) = state.withLock { s -> (NWListener?, [NWConnection]) in
            let l = s.listener
            let c = Array(s.activeConnections.values)
            s.listener = nil
            s.activeConnections.removeAll()
            return (l, c)
        }
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        for connection in connections {
            connection.cancel()
        }
    }

    private func handle(
        connection: NWConnection,
        id: ObjectIdentifier,
        customScheme: String,
        queue: DispatchQueue
    ) {
        let buffer = OSAllocatedUnfairLock(initialState: Data())
        let completed = OSAllocatedUnfairLock(initialState: false)

        // Enforce idle read timeout so stalled sockets cannot accumulate.
        queue.asyncAfter(deadline: .now() + Self.readTimeoutSeconds) { [weak self] in
            let timedOut = completed.withLock { done -> Bool in
                if done { return false }
                done = true
                return true
            }
            if timedOut {
                connection.cancel()
                _ = self?.state.withLock { $0.activeConnections.removeValue(forKey: id) }
            }
        }

        connection.start(queue: queue)
        receiveChunk(
            connection: connection,
            id: id,
            customScheme: customScheme,
            buffer: buffer,
            completed: completed
        )
    }

    private func finishConnection(
        _ connection: NWConnection,
        id: ObjectIdentifier,
        completed: OSAllocatedUnfairLock<Bool>,
        responseData: Data
    ) {
        let shouldSend = completed.withLock { done -> Bool in
            if done { return false }
            done = true
            return true
        }
        guard shouldSend else { return }
        connection.send(content: responseData, completion: .contentProcessed { [weak self] _ in
            connection.cancel()
            _ = self?.state.withLock { $0.activeConnections.removeValue(forKey: id) }
        })
    }

    private func receiveChunk(
        connection: NWConnection,
        id: ObjectIdentifier,
        customScheme: String,
        buffer: OSAllocatedUnfairLock<Data>,
        completed: OSAllocatedUnfairLock<Bool>
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if completed.withLock({ $0 }) { return }

            if let data, !data.isEmpty {
                let accumulated = buffer.withLock { buf -> Data in
                    buf.append(data)
                    return buf
                }
                let headerTerminator = Data("\r\n\r\n".utf8)
                let lfTerminator = Data("\n\n".utf8)
                if accumulated.range(of: headerTerminator) != nil
                    || accumulated.range(of: lfTerminator) != nil
                    || accumulated.count >= 16_384
                {
                    guard let req = LoopbackHTTPParser.parseRequestLine(accumulated) else {
                        self.finishConnection(
                            connection,
                            id: id,
                            completed: completed,
                            responseData: LoopbackHTTPParser.buildErrorResponse(
                                status: "400 Bad Request",
                                body: "Invalid request"
                            )
                        )
                        return
                    }
                    if req.method == "GET", req.path == "/callback" {
                        // Store sensitive OAuth query strictly in-process; redirect with empty query solely to dismiss ASWebAuthenticationSession.
                        let port = self.state.withLock { $0.port }
                        let fullURLString = req.query.isEmpty
                            ? "http://127.0.0.1:\(port)/callback"
                            : "http://127.0.0.1:\(port)/callback?\(req.query)"
                        if let captured = URL(string: fullURLString) {
                            self.state.withLock { s in
                                if s.capturedCallbackURL == nil {
                                    s.capturedCallbackURL = captured
                                }
                            }
                        }
                        self.finishConnection(
                            connection,
                            id: id,
                            completed: completed,
                            responseData: LoopbackHTTPParser.buildRedirectResponse(
                                customScheme: customScheme,
                                query: ""
                            )
                        )
                    } else {
                        self.finishConnection(
                            connection,
                            id: id,
                            completed: completed,
                            responseData: LoopbackHTTPParser.buildErrorResponse(
                                status: "404 Not Found",
                                body: "Not found"
                            )
                        )
                    }
                    return
                }
            }
            if isComplete || error != nil {
                completed.withLock { $0 = true }
                connection.cancel()
                _ = self.state.withLock { $0.activeConnections.removeValue(forKey: id) }
                return
            }
            self.receiveChunk(
                connection: connection,
                id: id,
                customScheme: customScheme,
                buffer: buffer,
                completed: completed
            )
        }
    }
}
