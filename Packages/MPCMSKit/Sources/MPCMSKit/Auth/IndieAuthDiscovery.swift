import Foundation

public struct IndieAuthDiscovery: Sendable {
    private static let maxDiscoveryHTMLBytes = 512 * 1024

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public static func isLoopbackHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    public static func effectivePort(for url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    public static func hasSameOrigin(_ a: URL, _ b: URL) -> Bool {
        guard
            let schemeA = a.scheme?.lowercased(),
            let schemeB = b.scheme?.lowercased(),
            let hostA = a.host?.lowercased(),
            let hostB = b.host?.lowercased()
        else {
            return false
        }
        return schemeA == schemeB && hostA == hostB && effectivePort(for: a) == effectivePort(for: b)
    }

    public static func hasDotSegments(in path: String) -> Bool {
        path.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == "." || $0 == ".." }
    }

    /// Validates an IndieAuth/Micropub endpoint URL:
    /// - Rejects non-HTTP(S) schemes (`file://`, `javascript:`, `data:`, etc.).
    /// - Rejects embedded credentials and fragments.
    /// - Rejects cleartext `http://` unless `allowingHTTP` is true (loopback local dev only).
    @discardableResult
    public static func validateEndpointURL(_ url: URL, allowingHTTP: Bool) throws -> URL {
        guard
            let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
            let scheme = components.scheme?.lowercased(),
            scheme == "https" || (allowingHTTP && scheme == "http" && isLoopbackHost(components.host)),
            let host = components.host,
            !host.isEmpty,
            components.user == nil,
            components.password == nil,
            components.fragment == nil
        else {
            throw IndieAuthError.discoveryFailed("Rejected unsafe endpoint URL: \(url.absoluteString)")
        }
        return url
    }

    /// Validates an IndieAuth 1.1 / RFC 8414 §3.3 issuer against the metadata URL it was fetched from.
    public static func validateIssuer(_ issuer: URL, againstMetadataURL metadataURL: URL, allowingHTTP: Bool) throws {
        try validateEndpointURL(issuer, allowingHTTP: allowingHTTP)
        guard
            let issuerComponents = URLComponents(url: issuer, resolvingAgainstBaseURL: true),
            issuerComponents.query == nil,
            issuerComponents.fragment == nil,
            !hasDotSegments(in: issuerComponents.path),
            hasSameOrigin(issuer, metadataURL)
        else {
            throw IndieAuthError.issuerMismatch(
                expected: metadataURL.absoluteString,
                actual: issuer.absoluteString
            )
        }

        let issuerPath = issuerComponents.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let metaPath = (URLComponents(url: metadataURL, resolvingAgainstBaseURL: true)?.path ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        if !issuerPath.isEmpty {
            let matchesPrefix = metaPath == issuerPath
                || metaPath.hasPrefix(issuerPath + "/")
                || metaPath.hasPrefix(".well-known/")
            guard matchesPrefix else {
                throw IndieAuthError.issuerMismatch(
                    expected: metadataURL.absoluteString,
                    actual: issuer.absoluteString
                )
            }
        }
    }

    public static func normalizeMeURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw IndieAuthError.invalidURL(raw)
        }

        let candidateString: String
        if trimmed.contains("://") {
            candidateString = trimmed
        } else {
            // Probe host via URLComponents so domains like `localhost.example.com` stay https://.
            if let probe = URLComponents(string: "https://" + trimmed),
               isLoopbackHost(probe.host)
            {
                candidateString = "http://" + trimmed
            } else {
                candidateString = "https://" + trimmed
            }
        }

        guard
            var components = URLComponents(string: candidateString),
            let scheme = components.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = components.host,
            !host.isEmpty,
            components.user == nil,
            components.password == nil,
            components.fragment == nil,
            !hasDotSegments(in: components.path)
        else {
            throw IndieAuthError.invalidURL(raw)
        }

        components.scheme = scheme
        if components.path.isEmpty {
            components.path = "/"
        }
        guard let url = components.url else {
            throw IndieAuthError.invalidURL(raw)
        }
        return url
    }

    public func discover(meURL rawURL: URL, allowLocalhost: Bool = true) async throws -> DiscoveredEndpoints {
        let isLoopback = Self.isLoopbackHost(rawURL.host)
        if isLoopback && !allowLocalhost {
            throw IndieAuthError.localhostTestingDisabled
        }
        let allowHTTP = allowLocalhost && rawURL.scheme?.lowercased() == "http" && isLoopback
        try Self.validateEndpointURL(rawURL, allowingHTTP: allowHTTP)

        var request = URLRequest(url: rawURL)
        request.setValue(
            "text/html, application/xhtml+xml;q=0.9, */*;q=0.8",
            forHTTPHeaderField: "Accept"
        )

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw IndieAuthError.discoveryFailed("Non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw IndieAuthError.discoveryFailed("HTTP \(http.statusCode) fetching \(rawURL.absoluteString)")
        }

        let finalURL = http.url ?? rawURL
        try Self.validateEndpointURL(finalURL, allowingHTTP: allowHTTP)

        let linkHeaderValues = extractLinkHeaders(from: http)
        let headerLinks = Self.parseLinkHeaders(linkHeaderValues, baseURL: finalURL)

        let cappedData = data.prefix(Self.maxDiscoveryHTMLBytes)
        let html = String(data: cappedData, encoding: .utf8)
            ?? String(data: cappedData, encoding: .isoLatin1)
            ?? ""
        let htmlLinks = Self.parseHTMLLinkTags(html, baseURL: finalURL)

        func firstLink(for rel: String) -> URL? {
            headerLinks[rel]?.first ?? htmlLinks[rel]?.first
        }

        guard let rawMicropub = firstLink(for: "micropub") else {
            throw IndieAuthError.missingEndpoint("micropub")
        }
        let micropubEndpoint = try Self.validateEndpointURL(rawMicropub, allowingHTTP: allowHTTP)

        let mediaEndpoint: URL?
        if let rawMedia = firstLink(for: "media_endpoint") {
            mediaEndpoint = try Self.validateEndpointURL(rawMedia, allowingHTTP: allowHTTP)
        } else {
            mediaEndpoint = nil
        }

        if let rawMetadataURL = firstLink(for: "indieauth-metadata") {
            let metadataURL = try Self.validateEndpointURL(rawMetadataURL, allowingHTTP: allowHTTP)
            let metadata = try await fetchMetadata(from: metadataURL, allowingHTTP: allowHTTP)
            if let methods = metadata.codeChallengeMethodsSupported, !methods.contains("S256") {
                throw IndieAuthError.unsupportedPKCE
            }
            return DiscoveredEndpoints(
                meURL: finalURL,
                metadata: metadata,
                authorizationEndpoint: metadata.authorizationEndpoint,
                tokenEndpoint: metadata.tokenEndpoint,
                revocationEndpoint: metadata.revocationEndpoint,
                micropubEndpoint: micropubEndpoint,
                mediaEndpoint: mediaEndpoint
            )
        }

        guard let rawAuth = firstLink(for: "authorization_endpoint") else {
            throw IndieAuthError.missingEndpoint("indieauth-metadata or authorization_endpoint")
        }
        guard let rawToken = firstLink(for: "token_endpoint") else {
            throw IndieAuthError.missingEndpoint("token_endpoint")
        }

        let authEndpoint = try Self.validateEndpointURL(rawAuth, allowingHTTP: allowHTTP)
        let tokenEndpoint = try Self.validateEndpointURL(rawToken, allowingHTTP: allowHTTP)

        return DiscoveredEndpoints(
            meURL: finalURL,
            metadata: nil,
            authorizationEndpoint: authEndpoint,
            tokenEndpoint: tokenEndpoint,
            revocationEndpoint: nil,
            micropubEndpoint: micropubEndpoint,
            mediaEndpoint: mediaEndpoint
        )
    }

    private func fetchMetadata(from url: URL, allowingHTTP: Bool) async throws -> IndieAuthMetadata {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw IndieAuthError.discoveryFailed("HTTP \(status) fetching IndieAuth metadata")
        }
        let finalMetadataURL = http.url ?? url
        try Self.validateEndpointURL(finalMetadataURL, allowingHTTP: allowingHTTP)

        let metadata: IndieAuthMetadata
        do {
            metadata = try JSONDecoder().decode(IndieAuthMetadata.self, from: data)
        } catch {
            throw IndieAuthError.discoveryFailed("Invalid IndieAuth metadata JSON: \(error.localizedDescription)")
        }

        try Self.validateIssuer(metadata.issuer, againstMetadataURL: finalMetadataURL, allowingHTTP: allowingHTTP)
        try Self.validateEndpointURL(metadata.authorizationEndpoint, allowingHTTP: allowingHTTP)
        try Self.validateEndpointURL(metadata.tokenEndpoint, allowingHTTP: allowingHTTP)
        if let revocation = metadata.revocationEndpoint {
            try Self.validateEndpointURL(revocation, allowingHTTP: allowingHTTP)
        }
        return metadata
    }

    private func extractLinkHeaders(from response: HTTPURLResponse) -> [String] {
        var values: [String] = []
        for (key, value) in response.allHeaderFields {
            if let keyStr = key as? String, keyStr.lowercased() == "link",
               let valStr = value as? String
            {
                values.append(valStr)
            }
        }
        return values
    }

    /// Parses RFC 8288 HTTP `Link` header values into a `rel -> [URL]` map.
    public static func parseLinkHeaders(_ headers: [String], baseURL: URL) -> [String: [URL]] {
        var result: [String: [URL]] = [:]
        for header in headers {
            for entry in splitLinkEntries(header) {
                let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasPrefix("<"), let closeIdx = trimmed.firstIndex(of: ">") else {
                    continue
                }
                let hrefRaw = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard let resolved = URL(string: hrefRaw, relativeTo: baseURL)?.absoluteURL else {
                    continue
                }

                let paramsPart = String(trimmed[trimmed.index(after: closeIdx)...])
                let params = parseLinkParameters(paramsPart)
                guard let relValue = params["rel"] else { continue }
                for rel in relValue.split(whereSeparator: \.isWhitespace).map({ $0.lowercased() }) {
                    result[rel, default: []].append(resolved)
                }
            }
        }
        return result
    }

    /// Parses HTML `<link rel="..." href="...">` tags from `<head>` (when present),
    /// stripping HTML comments and script/style/template/textarea blocks first.
    public static func parseHTMLLinkTags(_ html: String, baseURL: URL) -> [String: [URL]] {
        let sanitized = sanitizeHTMLForLinkDiscovery(html)
        var result: [String: [URL]] = [:]
        guard let tagRegex = try? NSRegularExpression(pattern: #"<link\b([^>]*)/?>"#, options: [.caseInsensitive]) else {
            return result
        }
        let nsHTML = sanitized as NSString
        let matches = tagRegex.matches(in: sanitized, range: NSRange(location: 0, length: nsHTML.length))
        for match in matches {
            guard match.numberOfRanges > 1 else { continue }
            let attrsText = nsHTML.substring(with: match.range(at: 1))
            let attrs = parseHTMLAttributes(attrsText)
            guard
                let relRaw = attrs["rel"],
                let hrefRaw = attrs["href"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                !hrefRaw.isEmpty,
                let resolved = URL(string: hrefRaw, relativeTo: baseURL)?.absoluteURL
            else {
                continue
            }
            for rel in relRaw.split(whereSeparator: \.isWhitespace).map({ $0.lowercased() }) {
                result[rel, default: []].append(resolved)
            }
        }
        return result
    }

    private static func sanitizeHTMLForLinkDiscovery(_ html: String) -> String {
        var cleaned = html
        // Strip comments, script, style, template, and textarea blocks so injected content cannot smuggle <link>.
        let stripPatterns = [
            #"<!--[\s\S]*?-->"#,
            #"<script\b[^>]*>[\s\S]*?</script>"#,
            #"<style\b[^>]*>[\s\S]*?</style>"#,
            #"<template\b[^>]*>[\s\S]*?</template>"#,
            #"<textarea\b[^>]*>[\s\S]*?</textarea>"#,
        ]
        for pattern in stripPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(location: 0, length: (cleaned as NSString).length)
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
            }
        }
        // Restrict to <head>...</head> when present so user-generated <body> content cannot inject <link>.
        if let headRegex = try? NSRegularExpression(
            pattern: #"<head\b[^>]*>([\s\S]*?)</head>"#,
            options: [.caseInsensitive]
        ) {
            let ns = cleaned as NSString
            if let match = headRegex.firstMatch(in: cleaned, range: NSRange(location: 0, length: ns.length)),
               match.numberOfRanges > 1
            {
                return ns.substring(with: match.range(at: 1))
            }
        }
        return cleaned
    }

    private static func splitLinkEntries(_ header: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var inAngle = false
        var inQuotes = false
        for char in header {
            if char == "<", !inQuotes {
                inAngle = true
            } else if char == ">", !inQuotes {
                inAngle = false
            } else if char == "\"", !inAngle {
                inQuotes.toggle()
            } else if char == ",", !inAngle, !inQuotes {
                parts.append(current)
                current = ""
                continue
            }
            current.append(char)
        }
        if !current.isEmpty {
            parts.append(current)
        }
        return parts
    }

    private static func parseLinkParameters(_ raw: String) -> [String: String] {
        var params: [String: String] = [:]
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        for char in raw {
            if char == "\"" {
                inQuotes.toggle()
                current.append(char)
            } else if char == ";", !inQuotes {
                parts.append(current)
                current = ""
            } else {
                current.append(char)
            }
        }
        if !current.isEmpty { parts.append(current) }

        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 {
                val = String(val.dropFirst().dropLast())
            }
            if !key.isEmpty {
                params[key] = val
            }
        }
        return params
    }

    private static func parseHTMLAttributes(_ text: String) -> [String: String] {
        var attrs: [String: String] = [:]
        guard let attrRegex = try? NSRegularExpression(
            pattern: #"([a-zA-Z0-9_-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#,
            options: []
        ) else {
            return attrs
        }
        let ns = text as NSString
        let matches = attrRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches {
            let name = ns.substring(with: match.range(at: 1)).lowercased()
            let value: String
            if match.range(at: 2).location != NSNotFound {
                value = ns.substring(with: match.range(at: 2))
            } else if match.range(at: 3).location != NSNotFound {
                value = ns.substring(with: match.range(at: 3))
            } else if match.range(at: 4).location != NSNotFound {
                value = ns.substring(with: match.range(at: 4))
            } else {
                continue
            }
            attrs[name] = value
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&quot;", with: "\"")
        }
        return attrs
    }
}
