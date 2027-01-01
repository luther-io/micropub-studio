import Foundation
import os
import Testing
@testable import MPCMSKit

@Suite("Studio sign-in and authorized Sites")
@MainActor
struct IndieAuthSignInTests {
    private let root = "https://cms.example.com/"
    private let garden = "https://cms.example.com/sites/garden/"
    private let profile = "https://cms.example.com/profiles/abc/"

    private func connect(
        _ request: IndieAuthSignIn.Request,
        tokens: InMemoryTokenStore,
        address: String?,
        me: String,
        grant: String = "new",
        config: String = "{}",
        profileIssuer: String = "https://cms.example.com",
        profileAuth: String = "https://cms.example.com/auth",
        expectConfig: Bool = true
    ) async throws -> Account {
        let direct = address == nil
        let issuer = "https://cms.example.com"
        let endpoint = direct ? "https://micro.blog/micropub" : "\(issuer)/micropub"
        let challenge = OSAllocatedUnfairLock(initialState: "")
        let sawProfile = OSAllocatedUnfairLock(initialState: false)
        let session = MockURLProtocol.makeSession { req, body in
            let url = try #require(req.url)
            let bearer = req.value(forHTTPHeaderField: "Authorization")
            if url.absoluteString == "\(endpoint)?q=config" {
                #expect(expectConfig)
                #expect(bearer == "Bearer \(grant)")
                #expect(req.cachePolicy == .reloadIgnoringLocalCacheData)
                if !direct && me != address {
                    #expect(sawProfile.withLock { $0 })
                }
                return (makeHTTPResponse(url: url), Data(config.utf8))
            }
            #expect(bearer == nil)
            if url.absoluteString == (direct ? "https://micro.blog/indieauth/token" : "\(issuer)/token") {
                #expect(req.httpMethod == "POST")
                let fields = URLComponents(string: "?\(String(decoding: body, as: UTF8.self))")?.queryItems ?? []
                let verifier = try #require(fields.first { $0.name == "code_verifier" }?.value)
                #expect(PKCEGenerator.challenge(for: verifier) == challenge.withLock { $0 })
                #expect(fields.contains(URLQueryItem(name: "code", value: "approved")))
                let json = #"{"access_token":"\#(grant)","scope":"create read","me":"\#(me)"}"#
                return (makeHTTPResponse(url: url), Data(json.utf8))
            }
            guard !direct else { throw URLError(.unsupportedURL) }
            if url.absoluteString == address || url.absoluteString == me {
                let isProfile = url.absoluteString != address
                if isProfile { sawProfile.withLock { $0 = true } }
                let metadata = isProfile ? "profile" : "server"
                let links = "<\(issuer)/.well-known/\(metadata)>; rel=\"indieauth-metadata\", <\(endpoint)>; rel=\"micropub\""
                return (makeHTTPResponse(url: url, headers: ["Link": links]), Data())
            }
            if url.path.hasPrefix("/.well-known/") {
                let isProfile = url.lastPathComponent == "profile"
                let metadata = IndieAuthMetadata(
                    issuer: URL(string: isProfile ? profileIssuer : issuer)!,
                    authorizationEndpoint: URL(string: isProfile ? profileAuth : "\(issuer)/auth")!,
                    tokenEndpoint: URL(string: "\(issuer)/token")!,
                    codeChallengeMethodsSupported: ["S256"]
                )
                return (makeHTTPResponse(url: url), try JSONEncoder().encode(metadata))
            }
            throw URLError(.unsupportedURL)
        }
        let flow = IndieAuthSignIn(
            discovery: IndieAuthDiscovery(session: session), auth: IndieAuthClient(session: session),
            micropub: MicropubClient(session: session), tokens: tokens
        )
        return try await flow.signIn(
            request, clientID: URL(string: "http://127.0.0.1:54321/")!,
            redirectURI: URL(string: "http://127.0.0.1:54321/callback")!
        ) { url in
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func field(_ name: String) -> String? { query.first { $0.name == name }?.value }
            #expect(field("me") == address)
            #expect(field("code_challenge_method") == "S256")
            #expect(url.host == (direct ? "micro.blog" : "cms.example.com"))
            if direct { #expect(field("scope")?.contains("draft") == false) }
            let value = try #require(field("code_challenge"))
            challenge.withLock { $0 = value }
            let state = try #require(field("state"))
            let iss = direct ? "" : "&iss=\(issuer)"
            return URL(string: "http://127.0.0.1:54321/callback?code=approved&state=\(state)\(iss)")!
        }
    }

    @Test("multi-site/ISC-1,2: CMS and Site grants for one profile survive relaunch and reauthorization")
    func independentGrants() async throws {
        let tokens = InMemoryTokenStore()
        let broad = try await connect(
            .address("cms.example.com"), tokens: tokens, address: root, me: profile, grant: "broad",
            config: """
            {"destination":[{"uid":"Site:+A/1","name":"Notes","url":"https://notes.example.com/"},
                            {"uid":"garden","name":"Garden"}],"media-endpoint":"https://cms.example.com/media"}
            """
        )
        let restricted = try await connect(
            .address(garden), tokens: tokens, address: garden, me: profile, grant: "restricted",
            config: #"{"destination":[{"uid":"garden","name":"Garden"}]}"#
        )
        #expect(broad.id != restricted.id)
        #expect(broad.meURL == restricted.meURL)
        #expect(broad.meURL.absoluteString == profile)
        #expect(broad.sites.map(\.name) == ["Notes", "Garden"])
        #expect(broad.sites.first?.url?.absoluteString == "https://notes.example.com/")
        #expect(broad.micropubEndpoint.absoluteString == "https://cms.example.com/micropub")
        #expect(broad.mediaEndpoint?.absoluteString == "https://cms.example.com/media")
        #expect(restricted.siteURL == nil)
        var connections: [Account] = []
        connections.storeConnection(broad)
        connections.storeConnection(restricted)
        let data = try JSONEncoder().encode(StoredAppSettings(accounts: connections))
        let saved = try JSONDecoder().decode(StoredAppSettings.self, from: data)
        #expect(saved.accounts == [broad, restricted])
        let stored = try #require(saved.accounts.last)
        #expect(stored.signInURL.absoluteString == garden)
        #expect(stored.destinations.map(\.uid) == ["garden"])
        #expect(try tokens.loadToken(forAccountID: stored.id) == "restricted")
        let renewed = try await connect(
            .reauthorize(stored), tokens: tokens, address: garden, me: profile,
            config: #"{"destination":[{"uid":"garden","name":"Renamed"}]}"#
        )
        connections.storeConnection(renewed)
        #expect(connections == [broad, renewed])
        #expect(renewed.id == restricted.id)
        #expect(try tokens.loadToken(forAccountID: broad.id) == "broad")
        #expect(try tokens.loadToken(forAccountID: restricted.id) == "new")
        try await publish(try #require(broad.scoped(to: broad.sites[0].id)), destination: "Site:+A/1")
    }

    @Test("multi-site/ISC-1: profile issuer, authorization endpoint and identity must match before saving")
    func rejectSubstitution() async throws {
        let tokens = InMemoryTokenStore()
        let original = try await connect(.address(root), tokens: tokens, address: root, me: profile, grant: "original")
        for (me, issuer, auth) in [
            (profile, "https://cms.example.com/other", "https://cms.example.com/auth"),
            (profile, "https://cms.example.com", "https://cms.example.com/other"),
            ("https://cms.example.com/profiles/other/", "https://cms.example.com", "https://cms.example.com/auth"),
        ] {
            do {
                _ = try await connect(
                    .reauthorize(original), tokens: tokens, address: root, me: me,
                    profileIssuer: issuer, profileAuth: auth, expectConfig: false
                )
                Issue.record("Accepted a substituted profile")
            } catch IndieAuthError.issuerMismatch {}
            #expect(try tokens.loadToken(forAccountID: original.id) == "original")
        }
    }

    @Test("multi-site/ISC-2,5: new consent changes access without remapping the old Site")
    func changedConsent() async throws {
        let tokens = InMemoryTokenStore()
        let original = try await connect(
            .address(root), tokens: tokens, address: root, me: profile, grant: "original",
            config: #"{"destination":[{"uid":"https://notes.example.com/","name":"Notes"}]}"#
        )
        #expect(original.siteURL?.host == "notes.example.com")
        do {
            _ = try await connect(.reauthorize(original), tokens: tokens, address: root, me: profile, config: "{}")
            Issue.record("Accepted a missing destination list")
        } catch IndieAuthError.authorizationDenied {}
        #expect(try tokens.loadToken(forAccountID: original.id) == "original")
        let updated = try await connect(
            .reauthorize(original), tokens: tokens, address: root, me: profile,
            config: #"{"destination":[{"uid":"garden","name":"Garden"}]}"#
        )
        #expect(updated.id == original.id)
        #expect(updated.scoped(to: original.sites[0].id) == nil)
        #expect(updated.sites.map(\.id.uid) == ["garden"])
    }

    @Test("multi-site/ISC-13: direct Micro.blog and legacy providers publish without a destination")
    func legacyProviders() async throws {
        let tokens = InMemoryTokenStore()
        let single = try await connect(.address(garden), tokens: tokens, address: garden, me: garden)
        let blog = try await connect(.microBlog, tokens: tokens, address: nil, me: "https://writer.example.com/")
        #expect(blog.isMicroBlog)
        #expect(blog.siteURL?.host == "writer.example.com")
        for account in [single, blog] {
            #expect(account.destinations.isEmpty)
            try await publish(account, destination: nil)
        }
        var old = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(single)) as? [String: Any])
        old.removeValue(forKey: "signInURL")
        let restored = try JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(restored.signInURL == single.meURL)
    }

    private func publish(_ account: Account, destination: String?) async throws {
        let session = MockURLProtocol.makeSession { req, body in
            #expect(req.url == account.micropubEndpoint)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["mp-destination"] as? String == destination)
            let response = makeHTTPResponse(url: account.micropubEndpoint, statusCode: 201, headers: ["Location": "/notes/test/"])
            return (response, Data())
        }
        _ = try await MicropubClient(session: session).createPost(
            account: account, token: "fixture", draft: PostDraftInput(content: "Testing a note")
        )
    }
}
