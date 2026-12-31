import Foundation

public struct IndieAuthSignIn: Sendable {
    public enum Request: Sendable {
        case address(String)
        case microBlog
        case reauthorize(Account)
    }

    private let discovery: IndieAuthDiscovery
    private let auth: IndieAuthClient
    private let micropub: MicropubClient
    private let tokens: any TokenStore

    public init(
        discovery: IndieAuthDiscovery = IndieAuthDiscovery(),
        auth: IndieAuthClient = IndieAuthClient(),
        micropub: MicropubClient = MicropubClient(),
        tokens: any TokenStore
    ) {
        self.discovery = discovery
        self.auth = auth
        self.micropub = micropub
        self.tokens = tokens
    }

    @MainActor
    public func signIn(
        _ request: Request,
        clientID: URL,
        redirectURI: URL,
        allowLocalhost: Bool = false,
        authorize: (URL) async throws -> URL
    ) async throws -> Account {
        let address: URL
        let direct: Bool
        let existing: Account?
        switch request {
        case .address(let raw):
            address = try IndieAuthDiscovery.normalizeMeURL(raw)
            direct = false
            existing = nil
        case .microBlog:
            address = IndieAuthClient.MicroBlogEndpoints.defaultMeURL
            direct = true
            existing = nil
        case .reauthorize(let account):
            address = account.signInURL
            direct = account.isMicroBlog && address == IndieAuthClient.MicroBlogEndpoints.defaultMeURL
            existing = account
        }

        let endpoints: DiscoveredEndpoints
        if direct {
            typealias MicroBlog = IndieAuthClient.MicroBlogEndpoints
            endpoints = DiscoveredEndpoints(
                meURL: address, metadata: nil,
                authorizationEndpoint: MicroBlog.authorizationEndpoint,
                tokenEndpoint: MicroBlog.tokenEndpoint, revocationEndpoint: nil,
                micropubEndpoint: MicroBlog.micropubEndpoint, mediaEndpoint: MicroBlog.mediaEndpoint
            )
        } else {
            endpoints = try await discovery.discover(meURL: address, allowLocalhost: allowLocalhost)
        }

        let pkce = PKCEGenerator.generate()
        let state = PKCEGenerator.randomState()
        let authURL = try auth.buildAuthorizationURL(
            discovered: endpoints, clientID: clientID, redirectURI: redirectURI,
            state: state, pkce: pkce, scopes: IndieAuthClient.requestedScopes(for: endpoints),
            meURL: direct ? nil : endpoints.meURL
        )
        let callback = try await authorize(authURL)
        let code = try auth.validateCallback(
            callbackURL: callback, expectedState: state, expectedIssuer: endpoints.metadata?.issuer
        )
        let token = try await auth.exchangeCode(
            tokenEndpoint: endpoints.tokenEndpoint, code: code, clientID: clientID,
            redirectURI: redirectURI, codeVerifier: pkce.verifier
        )
        let me = try IndieAuthDiscovery.normalizeMeURL((token.me ?? endpoints.meURL).absoluteString)
        let allowHTTP = allowLocalhost && address.scheme == "http" && IndieAuthDiscovery.isLoopbackHost(address.host)
        try IndieAuthDiscovery.validateEndpointURL(me, allowingHTTP: allowHTTP)
        if let existing {
            let expected = try IndieAuthDiscovery.normalizeMeURL(existing.meURL.absoluteString)
            guard me == expected else {
                throw IndieAuthError.issuerMismatch(expected: expected.absoluteString, actual: me.absoluteString)
            }
        }
        if !direct, me != endpoints.meURL {
            let profile = try await discovery.discover(meURL: me, allowLocalhost: allowLocalhost)
            guard profile.metadata?.issuer == endpoints.metadata?.issuer else {
                throw IndieAuthError.issuerMismatch(
                    expected: endpoints.metadata?.issuer.absoluteString ?? "none",
                    actual: profile.metadata?.issuer.absoluteString
                )
            }
            guard profile.authorizationEndpoint == endpoints.authorizationEndpoint else {
                throw IndieAuthError.issuerMismatch(
                    expected: endpoints.authorizationEndpoint.absoluteString,
                    actual: profile.authorizationEndpoint.absoluteString
                )
            }
        }

        let config: MicropubConfig
        do {
            config = try await micropub.fetchConfig(endpoint: endpoints.micropubEndpoint, token: token.accessToken)
        } catch MicropubError.notFound, MicropubError.badRequest {
            // A legacy single-Site provider may not support q=config.
            guard direct || me == endpoints.meURL else {
                throw MicropubError.invalidResponse("Could not verify the authorized Sites.")
            }
            config = MicropubConfig()
        }
        // Existing drafts still refer to this connection by ID. A new Site needs its own connection.
        if let previous = existing?.primaryDestinationUID, config.destinations.first?.uid != previous {
            throw IndieAuthError.authorizationDenied(
                "Choose the original Site to re-authorize it, or use Connect Another Site."
            )
        }
        var account = Account(
            id: existing?.id ?? UUID(), siteName: address.host ?? "Site",
            signInURL: address, meURL: me, siteURL: nil,
            micropubEndpoint: endpoints.micropubEndpoint, mediaEndpoint: endpoints.mediaEndpoint,
            tokenEndpoint: endpoints.tokenEndpoint, revocationEndpoint: endpoints.revocationEndpoint,
            scopes: token.parsedScopes.isEmpty ? (direct ? ["create"] : ["read"]) : token.parsedScopes
        )
        account.applyConfig(config)
        try Task.checkCancellation()
        try tokens.saveToken(token.accessToken, forAccountID: account.id)
        return account
    }
}
