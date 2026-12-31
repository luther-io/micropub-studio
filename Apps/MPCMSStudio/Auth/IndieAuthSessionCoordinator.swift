import AuthenticationServices
import Foundation
import MPCMSKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
private final class WebAuthPresentationContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let active = scenes.first(where: { $0.activationState == .foregroundActive }),
           let keyWindow = active.windows.first(where: \.isKeyWindow)
        {
            return keyWindow
        }
        if let anyWindow = scenes.flatMap(\.windows).first {
            return anyWindow
        }
        guard let scene = scenes.first else {
            preconditionFailure("No UIWindowScene available for web authentication.")
        }
        return UIWindow(windowScene: scene)
        #elseif canImport(AppKit)
        return NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first ?? NSWindow()
        #endif
    }
}

@MainActor
final class IndieAuthSessionCoordinator {
    private let discovery: IndieAuthDiscovery
    private let authClient: IndieAuthClient
    private let micropubClient: MicropubClient
    private let tokenStore: any TokenStore
    private let presentationProvider = WebAuthPresentationContextProvider()
    private var activeSession: ASWebAuthenticationSession?

    init(
        discovery: IndieAuthDiscovery = IndieAuthDiscovery(),
        authClient: IndieAuthClient = IndieAuthClient(),
        micropubClient: MicropubClient = MicropubClient(),
        tokenStore: any TokenStore = KeychainTokenStore(accessGroup: KeychainTokenStore.sharedAccessGroup)
    ) {
        self.discovery = discovery
        self.authClient = authClient
        self.micropubClient = micropubClient
        self.tokenStore = tokenStore
    }

    func signIn(
        rawMeURL: String,
        config: IndieAuthClientConfig,
        allowLocalhost: Bool = false,
        existingAccountID: UUID? = nil,
        expectedMeURL: URL? = nil
    ) async throws -> Account {
        let normalizedMe = try IndieAuthDiscovery.normalizeMeURL(rawMeURL)
        let isLoopback = IndieAuthDiscovery.isLoopbackHost(normalizedMe.host)
        if isLoopback && !allowLocalhost {
            throw IndieAuthError.localhostTestingDisabled
        }
        let allowHTTP = allowLocalhost && normalizedMe.scheme?.lowercased() == "http" && isLoopback
        let discovered = try await discovery.discover(meURL: normalizedMe, allowLocalhost: allowLocalhost)

        return try await completeSignIn(
            discovered: discovered,
            includeMeInAuthURL: true,
            verifyReturnedMeViaDiscovery: true,
            allowHTTP: allowHTTP,
            config: config,
            existingAccountID: existingAccountID,
            expectedMeURL: expectedMeURL,
            isMicroBlog: false
        )
    }

    func signInWithMicroBlog(
        config: IndieAuthClientConfig,
        existingAccountID: UUID? = nil,
        expectedMeURL: URL? = nil
    ) async throws -> Account {
        let discovered = DiscoveredEndpoints(
            meURL: IndieAuthClient.MicroBlogEndpoints.defaultMeURL,
            metadata: nil,
            authorizationEndpoint: IndieAuthClient.MicroBlogEndpoints.authorizationEndpoint,
            tokenEndpoint: IndieAuthClient.MicroBlogEndpoints.tokenEndpoint,
            revocationEndpoint: nil,
            micropubEndpoint: IndieAuthClient.MicroBlogEndpoints.micropubEndpoint,
            mediaEndpoint: IndieAuthClient.MicroBlogEndpoints.mediaEndpoint
        )

        return try await completeSignIn(
            discovered: discovered,
            includeMeInAuthURL: false,
            verifyReturnedMeViaDiscovery: false,
            allowHTTP: false,
            config: config,
            existingAccountID: existingAccountID,
            expectedMeURL: expectedMeURL,
            isMicroBlog: true
        )
    }

    private func completeSignIn(
        discovered: DiscoveredEndpoints,
        includeMeInAuthURL: Bool,
        verifyReturnedMeViaDiscovery: Bool,
        allowHTTP: Bool,
        config: IndieAuthClientConfig,
        existingAccountID: UUID?,
        expectedMeURL: URL?,
        isMicroBlog: Bool
    ) async throws -> Account {
        let pkce = PKCEGenerator.generate()
        let state = PKCEGenerator.randomState()

        let clientID: URL
        let redirectURI: URL
        let callback: ASWebAuthenticationSession.Callback
        var loopbackServer: LoopbackCallbackServer?

        switch config.mode {
        case .universalLink:
            guard let ul = config.validatedUniversalLink else {
                throw IndieAuthError.universalLinkNotConfigured
            }
            clientID = ul.clientID
            redirectURI = ul.redirectURI
            callback = .https(host: ul.host, path: ul.path)

        case .loopback:
            let safeScheme = LoopbackHTTPParser.isValidScheme(config.customScheme)
                ? config.customScheme
                : "mpcms-studio"
            let server = LoopbackCallbackServer(customScheme: safeScheme)
            let endpoint = try await server.start()
            loopbackServer = server
            clientID = endpoint.clientID
            redirectURI = endpoint.redirectURI
            callback = .customScheme(safeScheme)
        }

        defer { loopbackServer?.stop() }

        let authURL = try authClient.buildAuthorizationURL(
            discovered: discovered,
            clientID: clientID,
            redirectURI: redirectURI,
            state: state,
            pkce: pkce,
            scopes: IndieAuthClient.requestedScopes(for: discovered),
            meURL: includeMeInAuthURL ? discovered.meURL : nil
        )

        let sessionCallbackURL = try await runWebAuthSession(url: authURL, callback: callback)
        // Prefer the loopback URL captured strictly in-process over 127.0.0.1 TCP.
        let effectiveCallbackURL = loopbackServer?.takeCapturedCallbackURL() ?? sessionCallbackURL

        let code = try authClient.validateCallback(
            callbackURL: effectiveCallbackURL,
            expectedState: state,
            expectedIssuer: discovered.metadata?.issuer
        )

        let tokenResponse = try await authClient.exchangeCode(
            tokenEndpoint: discovered.tokenEndpoint,
            code: code,
            clientID: clientID,
            redirectURI: redirectURI,
            codeVerifier: pkce.verifier
        )

        // IndieAuth 1.1 §5.3.4: verify returned `me` URL before trusting or storing token.
        let resolvedMe: URL
        if let returnedMe = tokenResponse.me {
            let normalizedReturnedMe = try IndieAuthDiscovery.normalizeMeURL(returnedMe.absoluteString)
            try IndieAuthDiscovery.validateEndpointURL(normalizedReturnedMe, allowingHTTP: allowHTTP)
            if verifyReturnedMeViaDiscovery, normalizedReturnedMe != discovered.meURL {
                let rediscovered = try await discovery.discover(meURL: normalizedReturnedMe)
                let issuerMatches = rediscovered.metadata?.issuer == discovered.metadata?.issuer
                let authMatches = rediscovered.authorizationEndpoint == discovered.authorizationEndpoint
                guard issuerMatches && authMatches else {
                    throw IndieAuthError.issuerMismatch(
                        expected: discovered.authorizationEndpoint.absoluteString,
                        actual: rediscovered.authorizationEndpoint.absoluteString
                    )
                }
            }
            resolvedMe = normalizedReturnedMe
        } else {
            resolvedMe = discovered.meURL
        }

        // Prevent re-authorization from swapping an existing account UUID to a different site.
        if let expectedMeURL {
            let canonicalExpected = try IndieAuthDiscovery.normalizeMeURL(expectedMeURL.absoluteString)
            guard resolvedMe == canonicalExpected else {
                throw IndieAuthError.issuerMismatch(
                    expected: canonicalExpected.absoluteString,
                    actual: resolvedMe.absoluteString
                )
            }
        }

        let micropubConfig = try? await micropubClient.fetchConfig(
            endpoint: discovered.micropubEndpoint,
            token: tokenResponse.accessToken
        )

        let validatedConfigMedia: URL?
        if let rawConfigMedia = micropubConfig?.mediaEndpoint {
            validatedConfigMedia = try? IndieAuthDiscovery.validateEndpointURL(
                rawConfigMedia,
                allowingHTTP: allowHTTP
            )
        } else {
            validatedConfigMedia = nil
        }

        let primaryDestination = micropubConfig?.destinations.first
        let siteURL: URL
        if let uid = primaryDestination?.uid,
           let parsed = URL(string: uid),
           (try? IndieAuthDiscovery.validateEndpointURL(parsed, allowingHTTP: allowHTTP)) != nil
        {
            siteURL = parsed
        } else {
            siteURL = resolvedMe
        }
        let siteName = primaryDestination?.name ?? siteURL.host ?? resolvedMe.host ?? "Site"
        let accountID = existingAccountID ?? UUID()

        try tokenStore.saveToken(tokenResponse.accessToken, forAccountID: accountID)

        let fallbackScopes = isMicroBlog ? ["create"] : ["read"]
        return Account(
            id: accountID,
            siteName: siteName,
            meURL: resolvedMe,
            siteURL: siteURL,
            micropubEndpoint: discovered.micropubEndpoint,
            mediaEndpoint: validatedConfigMedia ?? discovered.mediaEndpoint,
            tokenEndpoint: discovered.tokenEndpoint,
            revocationEndpoint: discovered.revocationEndpoint,
            scopes: tokenResponse.parsedScopes.isEmpty ? fallbackScopes : tokenResponse.parsedScopes,
            supportedPostTypes: micropubConfig?.resolvedPostTypes ?? [.article, .note, .photo, .bookmark, .reply],
            destinations: micropubConfig?.destinations ?? [],
            syndicateTargets: micropubConfig?.syndicateTo ?? [],
            supportedVisibilities: micropubConfig?.visibility ?? []
        )
    }

    private nonisolated static func makeSession(
        url: URL,
        callback: ASWebAuthenticationSession.Callback,
        completionHandler: @escaping @Sendable (URL?, (any Error)?) -> Void
    ) -> ASWebAuthenticationSession {
        ASWebAuthenticationSession(
            url: url,
            callback: callback,
            completionHandler: completionHandler
        )
    }

    private func runWebAuthSession(
        url: URL,
        callback: ASWebAuthenticationSession.Callback
    ) async throws -> URL {
        defer { self.activeSession = nil }
        return try await withCheckedThrowingContinuation { continuation in
            let completionHandler = WebAuthCallbackBridge.makeCompletionHandler(
                resuming: continuation,
                canceledErrorDomain: ASWebAuthenticationSessionErrorDomain,
                canceledErrorCode: ASWebAuthenticationSessionError.canceledLogin.rawValue
            )
            let session = Self.makeSession(
                url: url,
                callback: callback,
                completionHandler: completionHandler
            )
            session.presentationContextProvider = presentationProvider
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            if !session.start() {
                self.activeSession = nil
                completionHandler(
                    nil,
                    NSError(
                        domain: ASWebAuthenticationSessionErrorDomain,
                        code: ASWebAuthenticationSessionError.canceledLogin.rawValue
                    )
                )
            }
        }
    }
}
