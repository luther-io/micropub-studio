import Foundation
import os
import Testing
@testable import MPCMSKit

@Suite("Post syndication")
struct SyndicationTests {
    private let postURL = URL(string: "https://journal.example.org/post/a+b/?ref=x&n=1")!
    private let uid = "https://cms.example.org/destinations/a+b"
    private let retryID = "0123456789abcdef0123456789abcdef"
    private let link = URL(string: "https://social.example.org/post/123")!

    private func server() -> Account {
        Account(
            siteName: "Journal", meURL: URL(string: "https://cms.example.org/profile")!, siteURL: nil,
            micropubEndpoint: URL(string: "https://cms.example.org/micropub")!,
            tokenEndpoint: URL(string: "https://cms.example.org/token")!, scopes: ["read", "update"],
            destinations: [.init(uid: uid, name: "Journal"), .init(uid: "notes", name: "Notes")]
        )
    }

    private func fixture(
        status: String = "failed", website: String = "ready", dryRun: Bool = true,
        retry: String? = nil, url: URL? = nil
    ) throws -> Data {
        let network: [String: Any] = [
            "network": "THREADS", "status": status, "retryId": retry as Any,
            "url": link.absoluteString, "error": status == "failed" ? "Rate limit reached." : NSNull(),
        ]
        return try JSONSerialization.data(withJSONObject: [
            "url": (url ?? postURL).absoluteString,
            "sharing": ["website": website, "dryRun": dryRun, "networks": [network]] as [String: Any],
        ])
    }

    @Test("Retry sends only the failed network's ID, then reads back the same Site and canonical URL")
    func retryAndRefresh() async throws {
        let account = server()
        let site = try #require(account.scoped(to: account.sites[0].id))
        let failed = try fixture(retry: retryID)
        let preview = try fixture(status: "preview")
        let methods = OSAllocatedUnfairLock(initialState: [String]())
        let session = MockURLProtocol.makeSession { request, body in
            let url = try #require(request.url)
            #expect(url.host == "cms.example.org")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer stub")
            #expect(url.query?.contains("+") == false)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems
            #expect(query == [
                URLQueryItem(name: "mp-destination", value: uid),
                URLQueryItem(name: "url", value: postURL.absoluteString),
            ])
            let count = methods.withLock { $0.append(request.httpMethod ?? ""); return $0.count }
            if request.httpMethod == "POST" {
                #expect(url.path == "/syndication/retry")
                #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
                #expect(try JSONDecoder().decode([String: String].self, from: body) == ["retryId": retryID])
                return (makeHTTPResponse(url: url, statusCode: 204), Data())
            }
            #expect(url.path == "/syndication")
            return (makeHTTPResponse(url: url), count == 1 ? failed : preview)
        }
        let client = MicropubClient(session: session)
        let initial = try await client.fetchSyndication(account: site, token: "stub", postURL: postURL)
        #expect(initial?.networks.first?.error == "Rate limit reached.")
        let retry = try #require(initial?.networks.first?.retry)
        let result = try await client.retrySyndication(retry, account: site, token: "stub", postURL: postURL)
        #expect(result.accepted)
        #expect(result.sharing?.dryRun == true)
        #expect(result.sharing?.networks.first?.status == .preview)
        #expect(result.sharing?.networks.first?.retry == nil)
        #expect(result.sharing?.networks.first?.url == nil)
        #expect(methods.withLock { $0 } == ["GET", "POST", "GET"])
    }

    @Test("Switching Sites, accounts or posts cannot retarget a retry")
    func isolation() async throws {
        let account = server()
        let journal = try #require(account.scoped(to: account.sites[0].id))
        let notes = try #require(account.scoped(to: account.sites[1].id))
        let other = server()
        let otherJournal = try #require(other.scoped(to: other.sites[0].id))
        let failed = try fixture(retry: retryID)
        let preview = try fixture(status: "preview")
        let client = MicropubClient(session: MockURLProtocol.makeSession { request, _ in
            #expect(request.httpMethod == "GET")
            let url = try #require(request.url)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems
            let destination = items?.first(where: { $0.name == "mp-destination" })?.value
            return (makeHTTPResponse(url: url), destination == "notes" ? preview : failed)
        })
        await #expect(throws: DraftSyncError.siteUnavailable) {
            try await client.fetchSyndication(account: account, token: "stub", postURL: postURL)
        }
        let a = try await client.fetchSyndication(account: journal, token: "stub", postURL: postURL)
        let b = try await client.fetchSyndication(account: notes, token: "stub", postURL: postURL)
        #expect(b?.networks.first?.status == .preview)
        let retry = try #require(a?.networks.first?.retry)
        for (target, url) in [(notes, postURL), (otherJournal, postURL), (journal, postURL.appending(path: "other"))] {
            await #expect(throws: DraftSyncError.siteUnavailable) {
                try await client.retrySyndication(retry, account: target, token: "stub", postURL: url)
            }
        }
        var readOnly = journal
        readOnly.scopes = ["read"]
        let result = try await client.fetchSyndication(account: readOnly, token: "stub", postURL: postURL)
        #expect(result?.networks.first?.status == .failed)
        #expect(result?.networks.first?.retry == nil)
        await #expect(throws: MicropubError.self) {
            try await client.retrySyndication(retry, account: readOnly, token: "stub", postURL: postURL)
        }
    }

    @Test("Only confirmed, eligible failures can be retried")
    func eligibility() async throws {
        let account = server()
        let site = try #require(account.scoped(to: account.sites[0].id))
        let states = ["waiting", "sending", "uncertain", "preview", "published", "cancelled"]
        var fixtures = try states.map { try fixture(status: $0, retry: retryID) }
        fixtures += try ["waiting", "failed", "skipped"].map { try fixture(website: $0, retry: retryID) }
        fixtures += [try fixture(), try fixture(retry: "invalid")]
        for data in fixtures {
            let client = MicropubClient(session: MockURLProtocol.makeSession { request, _ in
                (makeHTTPResponse(url: request.url!), data)
            })
            let result = try await client.fetchSyndication(account: site, token: "stub", postURL: postURL)
            let delivery = try #require(result?.networks.first)
            #expect(delivery.retry == nil)
        }
    }

    @Test("Conflict or lost response refreshes status without replaying the POST", arguments: [409, 0])
    func failedAttempt(code: Int) async throws {
        let account = server()
        let site = try #require(account.scoped(to: account.sites[0].id))
        let failed = try fixture(retry: retryID)
        let uncertain = try fixture(status: "uncertain")
        let requests = OSAllocatedUnfairLock(initialState: [String]())
        let client = MicropubClient(session: MockURLProtocol.makeSession { request, _ in
            let url = try #require(request.url)
            let count = requests.withLock { $0.append(request.httpMethod ?? ""); return $0.count }
            if request.httpMethod == "POST" {
                if code == 0 { throw URLError(.timedOut) }
                return (makeHTTPResponse(url: url, statusCode: code), Data())
            }
            return (makeHTTPResponse(url: url), count == 1 ? failed : uncertain)
        })
        let initial = try await client.fetchSyndication(account: site, token: "stub", postURL: postURL)
        let retry = try #require(initial?.networks.first?.retry)
        let result = try await client.retrySyndication(retry, account: site, token: "stub", postURL: postURL)
        #expect(!result.accepted)
        #expect(result.sharing?.networks.first?.status == .uncertain)
        #expect(result.sharing?.networks.first?.retry == nil)
        #expect(requests.withLock { $0 } == ["GET", "POST", "GET"])
    }

    @Test("Older servers and null sharing preserve safe links; a new publication adds its link once")
    func links() async throws {
        let account = server()
        let site = try #require(account.scoped(to: account.sites[0].id))
        let old = URL(string: "https://example.org/old")!
        let post = MicropubPost(uid: "123", url: postURL, published: .now,
                                syndication: [old, old, URL(string: "file:///local")!])
        let empty = Data(#"{"url":"\#(postURL.absoluteString)","sharing":null}"#.utf8)
        let published = try fixture(status: "published", dryRun: false)
        for (code, data) in [(404, Data()), (200, empty), (200, published)] {
            let client = MicropubClient(session: MockURLProtocol.makeSession { request, _ in
                (makeHTTPResponse(url: request.url!, statusCode: code), data)
            })
            var state = SyndicationState()
            do {
                state.loaded(try await client.fetchSyndication(account: site, token: "stub", postURL: postURL))
            } catch {
                state.failed(error)
            }
            #expect(state.links(for: post) == (data == published ? [old, link] : [old]))
            #expect(state.canRefresh == (code == 200))
            #expect(state.notice == (data == empty ? .noResults : nil))
        }
    }

    @Test("A transient refresh failure keeps confirmed links but drops stale retries")
    func refreshFailure() async throws {
        let account = server()
        let site = try #require(account.scoped(to: account.sites[0].id))
        let post = MicropubPost(uid: "post", url: postURL, published: .now)
        let data = Data("""
        {"url":"\(postURL.absoluteString)","sharing":{"website":"ready","dryRun":false,"networks":[
          {"network":"BLUESKY","status":"published","url":"\(link.absoluteString)","error":null,"retryId":null},
          {"network":"THREADS","status":"failed","url":null,"error":"Try later","retryId":"\(retryID)"}
        ]}}
        """.utf8)
        let client = MicropubClient(session: MockURLProtocol.makeSession { request, _ in
            (makeHTTPResponse(url: request.url!), data)
        })
        var state = SyndicationState()
        state.loaded(try await client.fetchSyndication(account: site, token: "stub", postURL: postURL))
        #expect(state.sharing?.networks.last?.retry != nil)
        state.failed(URLError(.timedOut))
        #expect(state.links(for: post) == [link])
        #expect(state.sharing == nil)
        #expect(state.notice == .refreshFailed)
        #expect(state.canRefresh)
        state.failed(MicropubError.unauthorized("Expired"))
        #expect(state.links(for: post).isEmpty)
        #expect(state.notice == .reauthorize)
        #expect(!state.canRefresh)
    }

    @Test("Missing credentials and rejected retry tokens require reauthorization")
    func authorizationFailure() async throws {
        var state = SyndicationState()
        state.failed(DraftSyncError.missingAccessToken)
        #expect(state.notice == .reauthorize)
        #expect(!state.canRefresh)
        let account = server()
        let site = try #require(account.scoped(to: account.sites[0].id))
        let data = try fixture(retry: retryID)
        let client = MicropubClient(session: MockURLProtocol.makeSession { request, _ in
            let url = try #require(request.url)
            if request.httpMethod == "POST" { return (makeHTTPResponse(url: url, statusCode: 401), Data()) }
            return (makeHTTPResponse(url: url), data)
        })
        state.loaded(try await client.fetchSyndication(account: site, token: "stub", postURL: postURL))
        let retry = try #require(state.sharing?.networks.first?.retry)
        do {
            _ = try await client.retrySyndication(retry, account: site, token: "stub", postURL: postURL)
            Issue.record("Expected a rejected grant")
        } catch {
            state.failed(error)
        }
        #expect(state.notice == .reauthorize)
        #expect(state.sharing == nil)
        #expect(!state.canRefresh)
    }

    @Test("A read-only connection can see all five preview results without retry actions or links")
    func dryRun() async throws {
        let account = server()
        var site = try #require(account.scoped(to: account.sites[0].id))
        site.scopes = ["read"]
        let names = ["BLUESKY", "FACEBOOK", "LINKEDIN", "THREADS", "TWITTER"]
        let networks = names.map {
            #"{"network":"\#($0)","status":"preview","url":null,"error":null,"retryId":null}"#
        }.joined(separator: ",")
        let data = Data("""
        {"url":"\(postURL.absoluteString)","sharing":{"website":"ready","dryRun":true,"networks":[\(networks)]}}
        """.utf8)
        let client = MicropubClient(session: MockURLProtocol.makeSession { request, _ in
            #expect(request.httpMethod == "GET")
            return (makeHTTPResponse(url: request.url!), data)
        })
        let result = try await client.fetchSyndication(account: site, token: "stub", postURL: postURL)
        let sharing = try #require(result)
        #expect(sharing.dryRun)
        #expect(sharing.website == .ready)
        #expect(sharing.networks.map(\.network) == names)
        #expect(sharing.networks.allSatisfy { $0.status == .preview && $0.url == nil && $0.retry == nil })
    }

    @Test("No status requests without read permission, a destination or the CMS endpoint")
    func unsupported() async throws {
        let account = server()
        var site = try #require(account.scoped(to: account.sites[0].id))
        let client = MicropubClient(session: MockURLProtocol.makeSession { _, _ in
            Issue.record("Unexpected request")
            throw URLError(.unsupportedURL)
        })
        site.scopes = ["create"]
        #expect(try await client.fetchSyndication(account: site, token: "stub", postURL: postURL) == nil)
        site.scopes = ["read"]
        site.micropubEndpoint = URL(string: "https://micro.blog/micropub")!
        #expect(try await client.fetchSyndication(account: site, token: "stub", postURL: postURL) == nil)
        site.micropubEndpoint = account.micropubEndpoint
        site.destinations = []
        site.requiresDestination = false
        #expect(try await client.fetchSyndication(account: site, token: "stub", postURL: postURL) == nil)
    }

    @Test("A response for a different post is rejected")
    func wrongPost() async throws {
        let account = server()
        let site = try #require(account.scoped(to: account.sites[0].id))
        let wrong = try fixture(retry: retryID, url: postURL.appending(path: "wrong"))
        let client = MicropubClient(session: MockURLProtocol.makeSession { request, _ in
            (makeHTTPResponse(url: request.url!), wrong)
        })
        await #expect(throws: MicropubError.self) {
            try await client.fetchSyndication(account: site, token: "stub", postURL: postURL)
        }
    }
}
