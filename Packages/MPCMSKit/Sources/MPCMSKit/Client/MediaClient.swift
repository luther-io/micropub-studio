import Foundation
import os

private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let onProgress: @Sendable (Double) -> Void

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let allowed = SecureRedirectPolicy.sanitizedRedirectRequest(
            originalURL: task.originalRequest?.url,
            originalRequest: task.originalRequest,
            newRequest: request
        )
        completionHandler(allowed)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else { return }
        let fraction = min(max(Double(totalBytesSent) / Double(totalBytesExpectedToSend), 0), 1)
        onProgress(fraction)
    }
}

public struct MediaClient: Sendable {
    private let session: URLSession

    public init(session: URLSession = SecureURLSession.shared) {
        self.session = session
    }

    public func listMedia(
        account: Account,
        token: String,
        limit: Int = 24,
        offset: Int = 0,
        destination: String? = nil
    ) async throws -> MediaSourceResponse {
        guard let mediaEndpoint = account.mediaEndpoint else {
            throw MicropubError.missingMediaEndpoint
        }
        guard var components = URLComponents(url: mediaEndpoint, resolvingAgainstBaseURL: true) else {
            throw MicropubError.invalidResponse("Invalid media endpoint URL")
        }
        var items = components.queryItems ?? []
        items.append(contentsOf: [
            URLQueryItem(name: "q", value: "source"),
            URLQueryItem(name: "limit", value: String(min(max(limit, 1), 100))),
            URLQueryItem(name: "offset", value: String(max(offset, 0))),
        ])
        if let dest = try account.requestDestination(destination) {
            items.append(URLQueryItem(name: "mp-destination", value: dest))
        }
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else {
            throw MicropubError.invalidResponse("Could not construct media query URL")
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MicropubError.invalidResponse("Non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MicropubError.fromHTTPResponse(statusCode: http.statusCode, data: data)
        }
        return try JSONDecoder().decode(MediaSourceResponse.self, from: data)
    }

    public func uploadMedia(
        account: Account,
        token: String,
        fileURL: URL,
        filename: String,
        contentType: String,
        destination: String? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        guard let mediaEndpoint = account.mediaEndpoint else {
            throw MicropubError.missingMediaEndpoint
        }
        let multipart = try MultipartStreamWriter.writeFileUpload(
            fileURL: fileURL,
            fieldName: "file",
            filename: filename,
            contentType: contentType,
            destination: account.requestDestination(destination)
        )
        defer { try? FileManager.default.removeItem(at: multipart.tempFileURL) }

        var request = URLRequest(url: mediaEndpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(multipart.boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(String(multipart.contentLength), forHTTPHeaderField: "Content-Length")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let delegate: UploadProgressDelegate? = onProgress.map { UploadProgressDelegate(onProgress: $0) }
        let (data, response) = try await session.upload(
            for: request,
            fromFile: multipart.tempFileURL,
            delegate: delegate
        )

        guard let http = response as? HTTPURLResponse else {
            throw MicropubError.invalidResponse("Non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MicropubError.fromHTTPResponse(statusCode: http.statusCode, data: data)
        }

        onProgress?(1.0)

        if let locationHeader = http.value(forHTTPHeaderField: "Location"),
           let locationURL = URL(string: locationHeader, relativeTo: mediaEndpoint)?.absoluteURL,
           SecureRedirectPolicy.isHTTPOrHTTPS(locationURL)
        {
            return locationURL
        }
        struct UploadResponse: Decodable { let url: URL }
        if let parsed = try? JSONDecoder().decode(UploadResponse.self, from: data),
           SecureRedirectPolicy.isHTTPOrHTTPS(parsed.url)
        {
            return parsed.url
        }
        throw MicropubError.invalidResponse("Media upload response did not include a URL")
    }
}
