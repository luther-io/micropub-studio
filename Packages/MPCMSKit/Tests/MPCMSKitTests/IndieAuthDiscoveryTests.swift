import Foundation
import Testing
@testable import MPCMSKit

@Suite("IndieAuth Discovery")
struct IndieAuthDiscoveryTests {
    @Test("Normalizes sign-in URLs with sensible schemes")
    func normalizeURLs() throws {
        #expect(
            try IndieAuthDiscovery.normalizeMeURL("cms.example.com/sites/garden/").absoluteString
                == "https://cms.example.com/sites/garden/"
        )
        #expect(
            try IndieAuthDiscovery.normalizeMeURL("localhost:8787/sites/garden/").absoluteString
                == "http://localhost:8787/sites/garden/"
        )
        #expect(
            try IndieAuthDiscovery.normalizeMeURL("localhost.example.com/blog").absoluteString
                == "https://localhost.example.com/blog"
        )
        #expect(throws: IndieAuthError.self) {
            _ = try IndieAuthDiscovery.normalizeMeURL("https://user:pass@example.com/")
        }
        #expect(throws: IndieAuthError.self) {
            _ = try IndieAuthDiscovery.normalizeMeURL("https://example.com/a/../b")
        }
        #expect(throws: IndieAuthError.self) {
            _ = try IndieAuthDiscovery.normalizeMeURL("https://example.com/#frag")
        }
        #expect(
            try IndieAuthDiscovery.normalizeMeURL("https://example.com").absoluteString
                == "https://example.com/"
        )
        #expect(throws: IndieAuthError.self) {
            _ = try IndieAuthDiscovery.normalizeMeURL("   ")
        }
    }

    @Test("Parses RFC 8288 Link headers and resolves relative URLs")
    func parseLinkHeaders() throws {
        let base = URL(string: "https://cms.example.com/sites/garden/")!
        let headers = [
            #"<https://cms.example.com/sites/garden/.well-known/oauth-authorization-server>; rel="indieauth-metadata", </micropub>; rel="micropub""#,
        ]
        let links = IndieAuthDiscovery.parseLinkHeaders(headers, baseURL: base)
        #expect(
            links["indieauth-metadata"]?.first?.absoluteString
                == "https://cms.example.com/sites/garden/.well-known/oauth-authorization-server"
        )
        #expect(links["micropub"]?.first?.absoluteString == "https://cms.example.com/micropub")
    }

    @Test("Parses HTML link tags with varying quote styles and attribute order")
    func parseHTMLLinks() throws {
        let base = URL(string: "https://cms.example.com/sites/garden/")!
        let html = """
        <!doctype html>
        <html>
          <head>
            <link href="/sites/garden/.well-known/oauth-authorization-server" rel='indieauth-metadata'>
            <LINK REL="micropub" HREF="https://cms.example.com/micropub" />
          </head>
        </html>
        """
        let links = IndieAuthDiscovery.parseHTMLLinkTags(html, baseURL: base)
        #expect(
            links["indieauth-metadata"]?.first?.absoluteString
                == "https://cms.example.com/sites/garden/.well-known/oauth-authorization-server"
        )
        #expect(links["micropub"]?.first?.absoluteString == "https://cms.example.com/micropub")
    }

    @Test("Discovers mpcms_server per-site IndieAuth 1.1 metadata and Micropub endpoint")
    func discoverMPCMSServerSite() async throws {
        let session = MockURLProtocol.makeSession { request, _ in
            let url = request.url!
            if url.path == "/sites/garden" {
                let headers = [
                    "Content-Type": "text/html",
                    "Link": #"<http://localhost:8787/sites/garden/.well-known/oauth-authorization-server>; rel="indieauth-metadata", <http://localhost:8787/micropub>; rel="micropub""#,
                ]
                return (makeHTTPResponse(url: url, headers: headers), Data("<html></html>".utf8))
            }
            if url.path == "/sites/garden/.well-known/oauth-authorization-server" {
                let json = """
                {
                  "issuer": "http://localhost:8787/sites/garden",
                  "authorization_endpoint": "http://localhost:8787/sites/garden/auth",
                  "token_endpoint": "http://localhost:8787/token",
                  "revocation_endpoint": "http://localhost:8787/token",
                  "code_challenge_methods_supported": ["S256"],
                  "scopes_supported": ["create", "update", "delete", "media", "read", "draft"]
                }
                """
                return (makeHTTPResponse(url: url, headers: ["Content-Type": "application/json"]), Data(json.utf8))
            }
            return (makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let discovery = IndieAuthDiscovery(session: session)
        let endpoints = try await discovery.discover(meURL: URL(string: "http://localhost:8787/sites/garden/")!)

        #expect(endpoints.metadata?.issuer.absoluteString == "http://localhost:8787/sites/garden")
        #expect(endpoints.authorizationEndpoint.absoluteString == "http://localhost:8787/sites/garden/auth")
        #expect(endpoints.tokenEndpoint.absoluteString == "http://localhost:8787/token")
        #expect(endpoints.revocationEndpoint?.absoluteString == "http://localhost:8787/token")
        #expect(endpoints.micropubEndpoint.absoluteString == "http://localhost:8787/micropub")
    }

    @Test("Falls back to legacy authorization_endpoint and token_endpoint links")
    func discoverLegacyEndpoints() async throws {
        let session = MockURLProtocol.makeSession { request, _ in
            let url = request.url!
            let html = """
            <head>
              <link rel="authorization_endpoint" href="https://indieauth.example.com/auth">
              <link rel="token_endpoint" href="https://indieauth.example.com/token">
              <link rel="micropub" href="https://blog.example.com/micropub">
            </head>
            """
            return (makeHTTPResponse(url: url, headers: ["Content-Type": "text/html"]), Data(html.utf8))
        }

        let discovery = IndieAuthDiscovery(session: session)
        let endpoints = try await discovery.discover(meURL: URL(string: "https://blog.example.com/")!)
        #expect(endpoints.metadata == nil)
        #expect(endpoints.authorizationEndpoint.absoluteString == "https://indieauth.example.com/auth")
        #expect(endpoints.tokenEndpoint.absoluteString == "https://indieauth.example.com/token")
        #expect(endpoints.micropubEndpoint.absoluteString == "https://blog.example.com/micropub")
    }

    @Test("Rejects AS mix-up when metadata.issuer does not match metadata URL origin")
    func rejectsASMixUpIssuer() async throws {
        let session = MockURLProtocol.makeSession { request, _ in
            let url = request.url!
            if url.host == "evil.example", url.path == "/" {
                let headers = [
                    "Link": #"<https://evil.example/.well-known/oauth-authorization-server>; rel="indieauth-metadata", <https://evil.example/micropub>; rel="micropub""#,
                ]
                return (makeHTTPResponse(url: url, headers: headers), Data())
            }
            if url.path == "/.well-known/oauth-authorization-server" {
                let json = """
                {
                  "issuer": "https://victim.example/sites/main",
                  "authorization_endpoint": "https://victim.example/sites/main/auth",
                  "token_endpoint": "https://evil.example/token",
                  "code_challenge_methods_supported": ["S256"]
                }
                """
                return (makeHTTPResponse(url: url, headers: ["Content-Type": "application/json"]), Data(json.utf8))
            }
            return (makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let discovery = IndieAuthDiscovery(session: session)
        await #expect(throws: IndieAuthError.self) {
            _ = try await discovery.discover(meURL: URL(string: "https://evil.example/")!)
        }
    }

    @Test("Rejects HTTPS to HTTP endpoint downgrade during discovery")
    func rejectsHTTPDowngrade() async throws {
        let session = MockURLProtocol.makeSession { request, _ in
            let url = request.url!
            let headers = [
                "Link": #"<http://192.168.1.5/micropub>; rel="micropub", <https://site.example/auth>; rel="authorization_endpoint", <https://site.example/token>; rel="token_endpoint""#,
            ]
            return (makeHTTPResponse(url: url, headers: headers), Data())
        }

        let discovery = IndieAuthDiscovery(session: session)
        await #expect(throws: IndieAuthError.self) {
            _ = try await discovery.discover(meURL: URL(string: "https://site.example/")!)
        }
    }

    @Test("Ignores <link> tags smuggled in HTML comments, scripts, or body")
    func ignoresSmuggledHTMLLinks() {
        let base = URL(string: "https://blog.example.com/")!
        let html = """
        <html>
          <head>
            <!-- <link rel="indieauth-metadata" href="https://evil.example/meta"> -->
            <script>const x = '<link rel="indieauth-metadata" href="https://evil.example/script">';</script>
            <link rel="authorization_endpoint" href="https://blog.example.com/auth">
            <link rel="token_endpoint" href="https://blog.example.com/token">
            <link rel="micropub" href="https://blog.example.com/micropub">
          </head>
          <body>
            <link rel="indieauth-metadata" href="https://evil.example/body">
          </body>
        </html>
        """
        let links = IndieAuthDiscovery.parseHTMLLinkTags(html, baseURL: base)
        #expect(links["indieauth-metadata"] == nil)
        #expect(links["micropub"]?.first?.absoluteString == "https://blog.example.com/micropub")
    }

    @Test("Gates localhost discovery on allowLocalhost flag")
    func gatesLocalhostDiscovery() async throws {
        let session = MockURLProtocol.makeSession { request, _ in
            let url = request.url!
            let headers = [
                "Link": #"<http://localhost:8787/auth>; rel="authorization_endpoint", <http://localhost:8787/token>; rel="token_endpoint", <http://localhost:8787/micropub>; rel="micropub""#,
            ]
            return (makeHTTPResponse(url: url, headers: headers), Data())
        }

        let discovery = IndieAuthDiscovery(session: session)
        let localURL = URL(string: "http://localhost:8787/sites/garden/")!

        await #expect(throws: IndieAuthError.localhostTestingDisabled) {
            _ = try await discovery.discover(meURL: localURL, allowLocalhost: false)
        }

        let endpoints = try await discovery.discover(meURL: localURL, allowLocalhost: true)
        #expect(endpoints.micropubEndpoint.absoluteString == "http://localhost:8787/micropub")
    }
}
