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
        return NSApp.keyWindow ?? NSApp.mainWindow ?? NSWindow()
        #endif
    }
}

@MainActor
final class IndieAuthSessionCoordinator {
    private let flow: IndieAuthSignIn
    private let presentationProvider = WebAuthPresentationContextProvider()
    private var activeSession: ASWebAuthenticationSession?

    init(micropubClient: MicropubClient, tokenStore: any TokenStore) {
        self.flow = IndieAuthSignIn(micropub: micropubClient, tokens: tokenStore)
    }

    func signIn(
        _ request: IndieAuthSignIn.Request,
        config: IndieAuthClientConfig,
        allowLocalhost: Bool = false
    ) async throws -> Account {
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
        return try await flow.signIn(
            request, clientID: clientID, redirectURI: redirectURI, allowLocalhost: allowLocalhost
        ) { authURL in
            let sessionCallbackURL = try await runWebAuthSession(url: authURL, callback: callback)
            // Prefer the loopback URL captured strictly in-process over 127.0.0.1 TCP.
            return loopbackServer?.takeCapturedCallbackURL() ?? sessionCallbackURL
        }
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
