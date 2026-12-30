import Foundation

public struct IndieAuthClient: Sendable {
    public enum MicroBlogEndpoints {
        public static let authorizationEndpoint = URL(string: "https://micro.blog/indieauth/auth")!
        public static let tokenEndpoint = URL(string: "https://micro.blog/indieauth/token")!
        public static let micropubEndpoint = URL(string: "https://micro.blog/micropub")!
        public static let mediaEndpoint = URL(string: "https://micro.blog/micropub/media")!
        public static let defaultMeURL = URL(string: "https://micro.blog/")!
    }

    public static let defaultScopes: [String] = [
        "create",
        "update",
        "delete",
        "media",
        "read",
        "draft",
    ]

    public static let microBlogScopes: [String] = [
        "create",
        "update",
        "delete",
        "media",
        "read",
    ]

    public static func requestedScopes(for discovered: DiscoveredEndpoints) -> [String] {
        let authHost = discovered.authorizationEndpoint.host?.lowercased()
        let micropubHost = discovered.micropubEndpoint.host?.lowercased()
        if authHost == "micro.blog" || micropubHost == "micro.blog" {
            return microBlogScopes
        }
        if let supported = discovered.metadata?.scopesSupported, !supported.isEmpty {
            let allowed = Set(supported.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            let filtered = defaultScopes.filter { allowed.contains($0) }
            if !filtered.isEmpty {
                return filtered
            }
        }
        return defaultScopes
    }

    private let session: URLSession

    public init(session: URLSession = SecureURLSession.shared) {
        self.session = session
    }

    public func buildAuthorizationURL(
        discovered: DiscoveredEndpoints,
        clientID: URL,
        redirectURI: URL,
        state: String,
        pkce: PKCEPair,
        scopes: [String] = IndieAuthClient.defaultScopes,
        meURL: URL? = nil
    ) throws -> URL {
        guard var components = URLComponents(url: discovered.authorizationEndpoint, resolvingAgainstBaseURL: true) else {
            throw IndieAuthError.invalidURL(discovered.authorizationEndpoint.absoluteString)
        }
        var items = components.queryItems ?? []
        items.append(contentsOf: [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID.absoluteString),
            URLQueryItem(name: "redirect_uri", value: redirectURI.absoluteString),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: pkce.method),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
        ])
        if let meURL {
            items.append(URLQueryItem(name: "me", value: meURL.absoluteString))
        }
        components.queryItems = items
        guard let url = components.url else {
            throw IndieAuthError.invalidURL(discovered.authorizationEndpoint.absoluteString)
        }
        return url
    }

    /// Validates an IndieAuth 1.1 authorization callback URL (`state`, `iss` mix-up check, error check)
    /// and returns the authorization `code`.
    public func validateCallback(
        callbackURL: URL,
        expectedState: String,
        expectedIssuer: URL?
    ) throws -> String {
        guard let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            throw IndieAuthError.missingAuthorizationCode
        }
        let items = Dictionary(
            (components.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { first, _ in first }
        )

        guard let returnedState = items["state"], returnedState == expectedState else {
            throw IndieAuthError.stateMismatch
        }

        if let error = items["error"], !error.isEmpty {
            let desc = items["error_description"] ?? error
            throw IndieAuthError.authorizationDenied(desc)
        }

        if let expectedIssuer {
            let returnedIssuer = items["iss"]
            guard returnedIssuer == expectedIssuer.absoluteString else {
                throw IndieAuthError.issuerMismatch(
                    expected: expectedIssuer.absoluteString,
                    actual: returnedIssuer
                )
            }
        }

        guard let code = items["code"], !code.isEmpty else {
            throw IndieAuthError.missingAuthorizationCode
        }
        return code
    }

    public func exchangeCode(
        tokenEndpoint: URL,
        code: String,
        clientID: URL,
        redirectURI: URL,
        codeVerifier: String
    ) async throws -> TokenResponse {
        var request = URLRequest(url: tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Self.formEncode([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("client_id", clientID.absoluteString),
            ("redirect_uri", redirectURI.absoluteString),
            ("code_verifier", codeVerifier),
        ])

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw IndieAuthError.tokenExchangeFailed(0, "Non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = Self.extractErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw IndieAuthError.tokenExchangeFailed(http.statusCode, message)
        }
        do {
            return try JSONDecoder().decode(TokenResponse.self, from: data)
        } catch {
            throw IndieAuthError.tokenExchangeFailed(http.statusCode, "Invalid token JSON: \(error.localizedDescription)")
        }
    }

    public func verifyToken(
        tokenEndpoint: URL,
        accessToken: String
    ) async throws -> TokenIntrospection {
        var request = URLRequest(url: tokenEndpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MicropubError.invalidResponse("Non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MicropubError.fromHTTPResponse(statusCode: http.statusCode, data: data)
        }
        return try JSONDecoder().decode(TokenIntrospection.self, from: data)
    }

    public func revokeToken(
        revocationEndpoint: URL,
        accessToken: String
    ) async throws {
        var request = URLRequest(url: revocationEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Self.formEncode([
            ("action", "revoke"),
            ("token", accessToken),
        ])

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw MicropubError.fromHTTPResponse(statusCode: status, data: data)
        }
    }

    public static func formEncode(_ pairs: [(String, String)]) -> Data {
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        let encoded = pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        struct Err: Decodable {
            let error: String?
            let errorDescription: String?

            enum CodingKeys: String, CodingKey {
                case error
                case errorDescription = "error_description"
            }
        }
        guard let parsed = try? JSONDecoder().decode(Err.self, from: data) else { return nil }
        return parsed.errorDescription ?? parsed.error
    }
}
