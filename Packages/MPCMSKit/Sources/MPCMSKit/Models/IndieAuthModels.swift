import Foundation

public struct IndieAuthMetadata: Sendable, Codable, Equatable, Hashable {
    public let issuer: URL
    public let authorizationEndpoint: URL
    public let tokenEndpoint: URL
    public let revocationEndpoint: URL?
    public let codeChallengeMethodsSupported: [String]?
    public let scopesSupported: [String]?

    enum CodingKeys: String, CodingKey {
        case issuer
        case authorizationEndpoint = "authorization_endpoint"
        case tokenEndpoint = "token_endpoint"
        case revocationEndpoint = "revocation_endpoint"
        case codeChallengeMethodsSupported = "code_challenge_methods_supported"
        case scopesSupported = "scopes_supported"
    }

    public init(
        issuer: URL,
        authorizationEndpoint: URL,
        tokenEndpoint: URL,
        revocationEndpoint: URL? = nil,
        codeChallengeMethodsSupported: [String]? = nil,
        scopesSupported: [String]? = nil
    ) {
        self.issuer = issuer
        self.authorizationEndpoint = authorizationEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.revocationEndpoint = revocationEndpoint
        self.codeChallengeMethodsSupported = codeChallengeMethodsSupported
        self.scopesSupported = scopesSupported
    }
}

public struct DiscoveredEndpoints: Sendable, Equatable, Hashable {
    public let meURL: URL
    public let metadata: IndieAuthMetadata?
    public let authorizationEndpoint: URL
    public let tokenEndpoint: URL
    public let revocationEndpoint: URL?
    public let micropubEndpoint: URL
    public let mediaEndpoint: URL?

    public init(
        meURL: URL,
        metadata: IndieAuthMetadata?,
        authorizationEndpoint: URL,
        tokenEndpoint: URL,
        revocationEndpoint: URL?,
        micropubEndpoint: URL,
        mediaEndpoint: URL?
    ) {
        self.meURL = meURL
        self.metadata = metadata
        self.authorizationEndpoint = authorizationEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.revocationEndpoint = revocationEndpoint
        self.micropubEndpoint = micropubEndpoint
        self.mediaEndpoint = mediaEndpoint
    }
}

public struct TokenResponse: Sendable, Codable, Equatable, Hashable {
    public let accessToken: String
    public let tokenType: String?
    public let scope: String?
    public let me: URL?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
        case scope
        case me
    }

    public init(accessToken: String, tokenType: String? = "Bearer", scope: String? = nil, me: URL? = nil) {
        self.accessToken = accessToken
        self.tokenType = tokenType
        self.scope = scope
        self.me = me
    }

    public var parsedScopes: [String] {
        guard let scope else { return [] }
        return scope
            .split(whereSeparator: { $0.isWhitespace || $0 == "," })
            .map { String($0).lowercased() }
            .filter { !$0.isEmpty }
    }
}

public struct TokenIntrospection: Sendable, Codable, Equatable, Hashable {
    public let me: URL
    public let clientId: String?
    public let scope: String

    enum CodingKeys: String, CodingKey {
        case me
        case clientId = "client_id"
        case scope
    }

    public init(me: URL, clientId: String?, scope: String) {
        self.me = me
        self.clientId = clientId
        self.scope = scope
    }
}

public enum IndieAuthError: LocalizedError, Sendable, Equatable {
    case invalidURL(String)
    case discoveryFailed(String)
    case missingEndpoint(String)
    case unsupportedPKCE
    case authorizationDenied(String)
    case stateMismatch
    case issuerMismatch(expected: String, actual: String?)
    case missingAuthorizationCode
    case tokenExchangeFailed(Int, String)
    case loopbackStartFailed(String)
    case universalLinkNotConfigured
    case localhostTestingDisabled
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            "Invalid sign-in address: \(raw)"
        case .discoveryFailed(let detail):
            "Could not discover IndieAuth endpoints: \(detail)"
        case .missingEndpoint(let name):
            "The site did not advertise a \(name) endpoint."
        case .unsupportedPKCE:
            "The IndieAuth server does not advertise PKCE S256 support."
        case .authorizationDenied(let detail):
            detail.isEmpty ? "Authorization was denied." : detail
        case .stateMismatch:
            "Authorization state mismatch. Please try signing in again."
        case .issuerMismatch(let expected, let actual):
            "Authorization issuer mismatch (expected \(expected), got \(actual ?? "none"))."
        case .missingAuthorizationCode:
            "Authorization callback did not include a code."
        case .tokenExchangeFailed(let status, let message):
            "Token exchange failed (HTTP \(status)): \(message)"
        case .loopbackStartFailed(let message):
            "Could not start local sign-in callback server: \(message)"
        case .universalLinkNotConfigured:
            "HTTPS Universal Link client ID and redirect URI must both use https:// with the same origin."
        case .localhostTestingDisabled:
            "Localhost and HTTP development servers are disabled by default. Enable Allow Localhost & HTTP Dev Servers in Advanced Setup to sign in to a local server."
        case .cancelled:
            "Sign-in was cancelled."
        }
    }
}
