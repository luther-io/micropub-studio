import Foundation
import Testing
@testable import MPCMSKit

@Suite("IndieAuth Flow & PKCE")
struct IndieAuthFlowTests {
    @Test("PKCE S256 matches RFC 7636 Appendix B test vector")
    func pkceTestVector() {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let expectedChallenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        #expect(PKCEGenerator.challenge(for: verifier) == expectedChallenge)

        let generated = PKCEGenerator.generate()
        #expect(generated.verifier.count == 43)
        #expect(generated.challenge == PKCEGenerator.challenge(for: generated.verifier))
        #expect(!generated.verifier.contains("+"))
        #expect(!generated.verifier.contains("/"))
        #expect(!generated.verifier.contains("="))
    }

    @Test("Builds authorization URL and validates state, issuer, and denial")
    func authorizationAndCallbackValidation() throws {
        let client = IndieAuthClient()
        let issuer = URL(string: "http://localhost:8787/sites/garden")!
        let discovered = DiscoveredEndpoints(
            meURL: URL(string: "http://localhost:8787/sites/garden/")!,
            metadata: IndieAuthMetadata(
                issuer: issuer,
                authorizationEndpoint: URL(string: "http://localhost:8787/sites/garden/auth")!,
                tokenEndpoint: URL(string: "http://localhost:8787/token")!,
                revocationEndpoint: URL(string: "http://localhost:8787/token")!
            ),
            authorizationEndpoint: URL(string: "http://localhost:8787/sites/garden/auth")!,
            tokenEndpoint: URL(string: "http://localhost:8787/token")!,
            revocationEndpoint: URL(string: "http://localhost:8787/token")!,
            micropubEndpoint: URL(string: "http://localhost:8787/micropub")!,
            mediaEndpoint: nil
        )

        let pkce = PKCEGenerator.generate()
        let authURL = try client.buildAuthorizationURL(
            discovered: discovered,
            clientID: URL(string: "http://127.0.0.1:54321/")!,
            redirectURI: URL(string: "http://127.0.0.1:54321/callback")!,
            state: "state-xyz",
            pkce: pkce,
            meURL: discovered.meURL
        )
        let components = try #require(URLComponents(url: authURL, resolvingAgainstBaseURL: false))
        let query = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        #expect(query["response_type"] == "code")
        #expect(query["code_challenge_method"] == "S256")
        #expect(query["code_challenge"] == pkce.challenge)
        #expect(query["client_id"] == "http://127.0.0.1:54321/")
        #expect(query["redirect_uri"] == "http://127.0.0.1:54321/callback")

        // Valid callback
        let validCallback = URL(
            string: "mpcms-studio://auth-callback?code=abc123&state=state-xyz&iss=http%3A%2F%2Flocalhost%3A8787%2Fsites%2Fgarden"
        )!
        let code = try client.validateCallback(
            callbackURL: validCallback,
            expectedState: "state-xyz",
            expectedIssuer: issuer
        )
        #expect(code == "abc123")

        // State mismatch
        let wrongState = URL(
            string: "mpcms-studio://auth-callback?code=abc123&state=wrong&iss=http%3A%2F%2Flocalhost%3A8787%2Fsites%2Fgarden"
        )!
        #expect(throws: IndieAuthError.stateMismatch) {
            _ = try client.validateCallback(callbackURL: wrongState, expectedState: "state-xyz", expectedIssuer: issuer)
        }

        // Issuer mismatch (RFC 9207 mix-up protection)
        let wrongIssuer = URL(
            string: "mpcms-studio://auth-callback?code=abc123&state=state-xyz&iss=https%3A%2F%2Fevil.example.com"
        )!
        #expect(throws: IndieAuthError.issuerMismatch(expected: issuer.absoluteString, actual: "https://evil.example.com")) {
            _ = try client.validateCallback(callbackURL: wrongIssuer, expectedState: "state-xyz", expectedIssuer: issuer)
        }

        // Denied with valid state
        let denied = URL(string: "mpcms-studio://auth-callback?error=access_denied&state=state-xyz")!
        #expect(throws: IndieAuthError.authorizationDenied("access_denied")) {
            _ = try client.validateCallback(callbackURL: denied, expectedState: "state-xyz", expectedIssuer: issuer)
        }

        // Denied with wrong state must fail as stateMismatch (prevents pre-state error spoofing)
        let spoofedError = URL(string: "mpcms-studio://auth-callback?error=access_denied&error_description=Fake&state=wrong")!
        #expect(throws: IndieAuthError.stateMismatch) {
            _ = try client.validateCallback(callbackURL: spoofedError, expectedState: "state-xyz", expectedIssuer: issuer)
        }
    }

    @Test("Exchanges code, verifies token, and revokes token")
    func tokenExchangeVerifyAndRevoke() async throws {
        let session = MockURLProtocol.makeSession { request, body in
            let url = request.url!
            if request.httpMethod == "POST", url.path == "/token" {
                let text = String(data: body, encoding: .utf8) ?? ""
                if text.contains("action=revoke") {
                    #expect(text.contains("token=mp_secret123"))
                    return (makeHTTPResponse(url: url), Data("{}".utf8))
                }
                #expect(text.contains("grant_type=authorization_code"))
                #expect(text.contains("code=auth-code-1"))
                #expect(text.contains("code_verifier=my-verifier"))
                let json = """
                {
                  "access_token": "mp_secret123",
                  "token_type": "Bearer",
                  "scope": "create update delete media read draft",
                  "me": "http://localhost:8787/sites/garden/"
                }
                """
                return (makeHTTPResponse(url: url, headers: ["Content-Type": "application/json"]), Data(json.utf8))
            }
            if request.httpMethod == "GET", url.path == "/token" {
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer mp_secret123")
                let json = """
                {
                  "me": "http://localhost:8787/sites/garden/",
                  "client_id": "http://127.0.0.1:54321/",
                  "scope": "create update delete media read draft"
                }
                """
                return (makeHTTPResponse(url: url, headers: ["Content-Type": "application/json"]), Data(json.utf8))
            }
            return (makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let client = IndieAuthClient(session: session)
        let tokenEndpoint = URL(string: "http://localhost:8787/token")!

        let token = try await client.exchangeCode(
            tokenEndpoint: tokenEndpoint,
            code: "auth-code-1",
            clientID: URL(string: "http://127.0.0.1:54321/")!,
            redirectURI: URL(string: "http://127.0.0.1:54321/callback")!,
            codeVerifier: "my-verifier"
        )
        #expect(token.accessToken == "mp_secret123")
        #expect(token.parsedScopes == ["create", "update", "delete", "media", "read", "draft"])

        let info = try await client.verifyToken(tokenEndpoint: tokenEndpoint, accessToken: token.accessToken)
        #expect(info.me.absoluteString == "http://localhost:8787/sites/garden/")

        try await client.revokeToken(revocationEndpoint: tokenEndpoint, accessToken: token.accessToken)
    }

    @Test("Omits me query parameter when building direct Micro.blog authorization URL")
    func buildsMicroBlogAuthURLWithoutMe() throws {
        let client = IndieAuthClient()
        let discovered = DiscoveredEndpoints(
            meURL: IndieAuthClient.MicroBlogEndpoints.defaultMeURL,
            metadata: nil,
            authorizationEndpoint: IndieAuthClient.MicroBlogEndpoints.authorizationEndpoint,
            tokenEndpoint: IndieAuthClient.MicroBlogEndpoints.tokenEndpoint,
            revocationEndpoint: nil,
            micropubEndpoint: IndieAuthClient.MicroBlogEndpoints.micropubEndpoint,
            mediaEndpoint: IndieAuthClient.MicroBlogEndpoints.mediaEndpoint
        )
        let scopes = IndieAuthClient.requestedScopes(for: discovered)
        #expect(scopes == ["create", "update", "delete", "media", "read"])
        #expect(!scopes.contains("draft"))

        let url = try client.buildAuthorizationURL(
            discovered: discovered,
            clientID: URL(string: "http://127.0.0.1:54321/")!,
            redirectURI: URL(string: "http://127.0.0.1:54321/callback")!,
            state: "mb-state",
            pkce: PKCEGenerator.generate(),
            scopes: scopes,
            meURL: nil
        )
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        #expect(url.host == "micro.blog")
        #expect(items["me"] == nil)
        #expect(items["scope"] == "create update delete media read")
        #expect(items["code_challenge"] != nil)
        #expect(items["state"] == "mb-state")

        // Custom domain backed by Micro.blog endpoints also omits `draft`
        let customMicroBlog = DiscoveredEndpoints(
            meURL: URL(string: "https://mb.example.com/")!,
            metadata: nil,
            authorizationEndpoint: IndieAuthClient.MicroBlogEndpoints.authorizationEndpoint,
            tokenEndpoint: IndieAuthClient.MicroBlogEndpoints.tokenEndpoint,
            revocationEndpoint: nil,
            micropubEndpoint: IndieAuthClient.MicroBlogEndpoints.micropubEndpoint,
            mediaEndpoint: IndieAuthClient.MicroBlogEndpoints.mediaEndpoint
        )
        #expect(IndieAuthClient.requestedScopes(for: customMicroBlog) == ["create", "update", "delete", "media", "read"])

        // IndieAuth 1.1 server advertising scopes_supported filters to supported scopes
        let limitedServer = DiscoveredEndpoints(
            meURL: URL(string: "https://cms.example.com/sites/blog/")!,
            metadata: IndieAuthMetadata(
                issuer: URL(string: "https://cms.example.com/sites/blog")!,
                authorizationEndpoint: URL(string: "https://cms.example.com/sites/blog/auth")!,
                tokenEndpoint: URL(string: "https://cms.example.com/token")!,
                scopesSupported: ["create", "update", "media", "read"]
            ),
            authorizationEndpoint: URL(string: "https://cms.example.com/sites/blog/auth")!,
            tokenEndpoint: URL(string: "https://cms.example.com/token")!,
            revocationEndpoint: nil,
            micropubEndpoint: URL(string: "https://cms.example.com/micropub")!,
            mediaEndpoint: nil
        )
        #expect(IndieAuthClient.requestedScopes(for: limitedServer) == ["create", "update", "media", "read"])

        // mpcms_server without scopesSupported restriction keeps full default scopes including `draft`
        let mpcmsServer = DiscoveredEndpoints(
            meURL: URL(string: "https://cms.example.com/sites/main/")!,
            metadata: nil,
            authorizationEndpoint: URL(string: "https://cms.example.com/sites/main/auth")!,
            tokenEndpoint: URL(string: "https://cms.example.com/token")!,
            revocationEndpoint: nil,
            micropubEndpoint: URL(string: "https://cms.example.com/micropub")!,
            mediaEndpoint: nil
        )
        #expect(IndieAuthClient.requestedScopes(for: mpcmsServer) == IndieAuthClient.defaultScopes)
    }
}
