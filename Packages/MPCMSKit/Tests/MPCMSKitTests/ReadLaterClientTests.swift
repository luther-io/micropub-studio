import Foundation
import os
import SwiftData
import Testing
@testable import MPCMSKit

@Suite("Read Later Client")
struct ReadLaterClientTests {
    private func makeAccount(
        scopes: [String] = ["create", "update", "delete", "media", "read", "draft"],
        supportedVisibilities: [PostVisibility] = [.public, .unlisted, .private],
        destinationUID: String? = "https://blog.example.com"
    ) -> Account {
        Account(
            siteName: "Example Blog",
            meURL: URL(string: "https://cms.example.com/sites/main/")!,
            siteURL: URL(string: "https://blog.example.com")!,
            micropubEndpoint: URL(string: "https://cms.example.com/micropub")!,
            tokenEndpoint: URL(string: "https://cms.example.com/token")!,
            scopes: scopes,
            destinations: destinationUID.map { [MicropubDestination(uid: $0, name: "Example Blog")] } ?? [],
            supportedVisibilities: supportedVisibilities
        )
    }

    @Test("read-later/ISC-1: Saves private bookmark and refuses without network call when q=config omits private")
    func isc1SavePrivateBookmarkAndConfigGating() async throws {
        // 1. MicropubConfig decodes visibility list when present, defaults to empty when absent.
        let withVisibility = try JSONDecoder().decode(
            MicropubConfig.self,
            from: Data(#"{"visibility":["public","unlisted","private"]}"#.utf8)
        )
        #expect(withVisibility.visibility == [.public, .unlisted, .private])

        let withoutVisibility = try JSONDecoder().decode(
            MicropubConfig.self,
            from: Data(#"{"media-endpoint":"https://cms.example.com/media"}"#.utf8)
        )
        #expect(withoutVisibility.visibility.isEmpty)

        // Legacy Account JSON without supportedVisibilities decodes safely as unsupported.
        let legacyAccountJSON = """
        {
          "id": "\(UUID().uuidString)",
          "siteName": "Legacy",
          "meURL": "https://legacy.example.com/",
          "siteURL": "https://legacy.example.com/",
          "micropubEndpoint": "https://legacy.example.com/micropub",
          "tokenEndpoint": "https://legacy.example.com/token",
          "scopes": ["create", "update", "delete"]
        }
        """
        let legacyAccount = try JSONDecoder().decode(Account.self, from: Data(legacyAccountJSON.utf8))
        #expect(!legacyAccount.supportsPrivateVisibility)

        // 2. When server does not list `private`, saveBookmark throws and sends ZERO requests.
        let requestCount = OSAllocatedUnfairLock(initialState: 0)
        let unsupportedSession = MockURLProtocol.makeSession { request, _ in
            requestCount.withLock { $0 += 1 }
            return (makeHTTPResponse(url: request.url!, statusCode: 201), Data())
        }
        let unsupportedClient = ReadLaterClient(micropubClient: MicropubClient(session: unsupportedSession))
        let olderAccount = makeAccount(supportedVisibilities: [.public, .unlisted])

        await #expect(throws: ReadLaterError.privateVisibilityUnsupported) {
            _ = try await unsupportedClient.saveBookmark(
                account: olderAccount,
                token: "mp_tok",
                url: URL(string: "https://example.org/essay")!,
                title: "Essay"
            )
        }
        #expect(requestCount.withLock { $0 } == 0)

        // 3. When server supports `private`, saveBookmark sends exact private bookmark payload.
        let supportedSession = MockURLProtocol.makeSession { request, body in
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer mp_tok")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            #expect((json["type"] as? [String]) == ["h-entry"])
            let props = json["properties"] as? [String: Any]
            #expect((props?["name"] as? [String]) == ["Page title"])
            #expect((props?["bookmark-of"] as? [String]) == ["https://example.org/essay"])
            #expect((props?["visibility"] as? [String]) == ["private"])
            #expect(props?["post-status"] == nil)
            return (
                makeHTTPResponse(
                    url: request.url!,
                    statusCode: 201,
                    headers: ["Location": "https://blog.example.com/bookmarks/page-title/"]
                ),
                Data()
            )
        }
        let supportedClient = ReadLaterClient(micropubClient: MicropubClient(session: supportedSession))
        let savedURL = try await supportedClient.saveBookmark(
            account: makeAccount(),
            token: "mp_tok",
            url: URL(string: "https://example.org/essay")!,
            title: "Page title"
        )
        #expect(savedURL.absoluteString == "https://blog.example.com/bookmarks/page-title/")
    }

    @Test("read-later/ISC-2: Lists all private bookmarks across pages and excludes drafts, public posts, and non-bookmarks")
    func isc2PaginatedPrivateBookmarkFiltering() async throws {
        let offsetsSeen = OSAllocatedUnfairLock(initialState: [String]())

        let session = MockURLProtocol.makeSession { request, _ in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let query = Dictionary(
                (components.queryItems ?? []).map { ($0.name, $0.value ?? "") },
                uniquingKeysWith: { $1 }
            )
            #expect(query["q"] == "source")
            #expect(query["visibility"] == "private")
            #expect(query["post-status"] == nil)

            let offset = query["offset"] ?? "0"
            offsetsSeen.withLock { $0.append(offset) }

            if offset == "0" {
                let page1 = """
                {
                  "items": [
                    {
                      "type": ["h-entry"],
                      "properties": {
                        "url": ["https://blog.example.com/bookmarks/first/"],
                        "name": ["First Essay"],
                        "bookmark-of": ["https://example.org/first"],
                        "post-status": ["published"],
                        "visibility": ["private"],
                        "published": ["2026-12-30T10:00:00.000Z"]
                      }
                    },
                    {
                      "type": ["h-entry"],
                      "properties": {
                        "url": ["https://blog.example.com/notes/private-note/"],
                        "content": ["A private note, not a bookmark"],
                        "post-status": ["published"],
                        "visibility": ["private"],
                        "published": ["2026-12-30T09:00:00.000Z"]
                      }
                    },
                    {
                      "type": ["h-entry"],
                      "properties": {
                        "url": ["https://blog.example.com/bookmarks/draft-bookmark/"],
                        "name": ["Draft Bookmark"],
                        "bookmark-of": ["https://example.org/draft"],
                        "post-status": ["draft"],
                        "visibility": ["private"],
                        "published": ["2026-12-30T08:00:00.000Z"]
                      }
                    }
                  ],
                  "paging": { "limit": 3, "offset": 0, "total": 5, "hasMore": true }
                }
                """
                return (makeHTTPResponse(url: request.url!), Data(page1.utf8))
            } else {
                let page2 = """
                {
                  "items": [
                    {
                      "type": ["h-entry"],
                      "properties": {
                        "url": ["https://blog.example.com/bookmarks/public-leak/"],
                        "name": ["Public Bookmark"],
                        "bookmark-of": ["https://example.org/public"],
                        "post-status": ["published"],
                        "visibility": ["public"],
                        "published": ["2026-12-29T12:00:00.000Z"]
                      }
                    },
                    {
                      "type": ["h-entry"],
                      "properties": {
                        "url": ["https://blog.example.com/bookmarks/second/"],
                        "name": ["Second Essay"],
                        "bookmark-of": ["https://example.org/second"],
                        "post-status": ["published"],
                        "visibility": ["private"],
                        "published": ["2026-12-30T11:00:00.000Z"]
                      }
                    }
                  ],
                  "paging": { "limit": 3, "offset": 3, "total": 5, "hasMore": false }
                }
                """
                return (makeHTTPResponse(url: request.url!), Data(page2.utf8))
            }
        }

        let client = ReadLaterClient(micropubClient: MicropubClient(session: session))
        let bookmarks = try await client.listAllBookmarks(
            account: makeAccount(),
            token: "mp_tok",
            pageSize: 3
        )

        #expect(offsetsSeen.withLock { $0 } == ["0", "3"])
        #expect(bookmarks.map(\.url.absoluteString) == [
            "https://blog.example.com/bookmarks/second/",
            "https://blog.example.com/bookmarks/first/",
        ])
        #expect(bookmarks.allSatisfy { $0.visibility == .private && $0.status == .published && $0.bookmarkOf != nil })
    }

    @Test("read-later/ISC-3: Share updates visibility to public with current time and optional note")
    func isc3ShareBookmarkWithAndWithoutNote() async throws {
        let bookmark = MicropubPost(
            uid: "b1",
            url: URL(string: "https://blog.example.com/bookmarks/page-title/")!,
            published: Date(timeIntervalSince1970: 1_700_000_000),
            status: .published,
            visibility: .private,
            title: "Page title",
            bookmarkOf: URL(string: "https://example.org/essay")!
        )
        let shareDate = ISO8601DateParser.parse("2026-12-31T09:30:00.000Z")!

        let capturedBodies = OSAllocatedUnfairLock(initialState: [Data]())
        let session = MockURLProtocol.makeSession { request, body in
            capturedBodies.withLock { $0.append(body) }
            return (makeHTTPResponse(url: request.url!, statusCode: 200), Data(#"{"url":"https://blog.example.com/bookmarks/page-title/"}"#.utf8))
        }

        let client = ReadLaterClient(micropubClient: MicropubClient(session: session))

        // With note
        _ = try await client.shareBookmark(
            account: makeAccount(),
            token: "mp_tok",
            bookmark: bookmark,
            note: "Why this is worth reading.",
            publishedAt: shareDate
        )

        // Without note (whitespace-only must omit `content`)
        _ = try await client.shareBookmark(
            account: makeAccount(),
            token: "mp_tok",
            bookmark: bookmark,
            note: "   \n  ",
            publishedAt: shareDate
        )

        let rawBodies = capturedBodies.withLock { $0 }
        #expect(rawBodies.count == 2)
        let bodies = try rawBodies.map { try JSONSerialization.jsonObject(with: $0) as! [String: Any] }

        let withNoteReplace = bodies[0]["replace"] as? [String: Any]
        #expect((bodies[0]["action"] as? String) == "update")
        #expect((bodies[0]["url"] as? String) == "https://blog.example.com/bookmarks/page-title/")
        #expect((withNoteReplace?["visibility"] as? [String]) == ["public"])
        #expect((withNoteReplace?["published"] as? [String]) == ["2026-12-31T09:30:00.000Z"])
        #expect((withNoteReplace?["content"] as? [String]) == ["Why this is worth reading."])

        let withoutNoteReplace = bodies[1]["replace"] as? [String: Any]
        #expect((withoutNoteReplace?["visibility"] as? [String]) == ["public"])
        #expect((withoutNoteReplace?["published"] as? [String]) == ["2026-12-31T09:30:00.000Z"])
        #expect(withoutNoteReplace?["content"] == nil)
    }

    @Test("read-later/ISC-4: Reply creates public reply first then deletes bookmark, and keeps bookmark when reply fails")
    func isc4ReplyThenDeleteAndFailurePreservation() async throws {
        let bookmark = MicropubPost(
            uid: "b1",
            url: URL(string: "https://blog.example.com/bookmarks/page-title/")!,
            published: Date(),
            status: .published,
            visibility: .private,
            title: "Page title",
            bookmarkOf: URL(string: "https://example.org/essay")!
        )

        // 1. Happy path: create public reply (201) -> delete bookmark (200)
        let steps = OSAllocatedUnfairLock(initialState: [String]())
        let happySession = MockURLProtocol.makeSession { request, body in
            let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            if let action = json["action"] as? String {
                steps.withLock { $0.append(action) }
                #expect(action == "delete")
                #expect((json["url"] as? String) == bookmark.url.absoluteString)
                return (makeHTTPResponse(url: request.url!, statusCode: 200), Data())
            } else {
                steps.withLock { $0.append("create-reply") }
                let props = json["properties"] as? [String: Any]
                #expect((props?["in-reply-to"] as? [String]) == ["https://example.org/essay"])
                #expect((props?["content"] as? [String]) == ["My reply."])
                #expect(props?["visibility"] == nil)
                return (
                    makeHTTPResponse(
                        url: request.url!,
                        statusCode: 201,
                        headers: ["Location": "https://blog.example.com/replies/1/"]
                    ),
                    Data()
                )
            }
        }
        let happyClient = ReadLaterClient(micropubClient: MicropubClient(session: happySession))
        let replyURL = try await happyClient.replyToBookmark(
            account: makeAccount(),
            token: "mp_tok",
            bookmark: bookmark,
            replyText: "My reply."
        )
        #expect(replyURL.absoluteString == "https://blog.example.com/replies/1/")
        #expect(steps.withLock { $0 } == ["create-reply", "delete"])

        // 2. Reply creation fails -> delete MUST NOT be called.
        let failCount = OSAllocatedUnfairLock(initialState: 0)
        let failingReplySession = MockURLProtocol.makeSession { request, _ in
            failCount.withLock { $0 += 1 }
            return (
                makeHTTPResponse(url: request.url!, statusCode: 500),
                Data(#"{"error":"server_error","error_description":"Database write failed"}"#.utf8)
            )
        }
        let failingReplyClient = ReadLaterClient(micropubClient: MicropubClient(session: failingReplySession))
        await #expect(throws: MicropubError.self) {
            _ = try await failingReplyClient.replyToBookmark(
                account: makeAccount(),
                token: "mp_tok",
                bookmark: bookmark,
                replyText: "My reply."
            )
        }
        #expect(failCount.withLock { $0 } == 1)

        // 3. Reply succeeds (201) but delete fails (409) -> surfaces server error_description.
        let partialSession = MockURLProtocol.makeSession { request, body in
            let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            if (json["action"] as? String) == "delete" {
                return (
                    makeHTTPResponse(url: request.url!, statusCode: 409),
                    Data(#"{"error":"conflict","error_description":"Post modified concurrently"}"#.utf8)
                )
            }
            return (
                makeHTTPResponse(
                    url: request.url!,
                    statusCode: 201,
                    headers: ["Location": "https://blog.example.com/replies/2/"]
                ),
                Data()
            )
        }
        let partialClient = ReadLaterClient(micropubClient: MicropubClient(session: partialSession))
        do {
            _ = try await partialClient.replyToBookmark(
                account: makeAccount(),
                token: "mp_tok",
                bookmark: bookmark,
                replyText: "My reply."
            )
            Issue.record("Expected replyPublishedButBookmarkDeleteFailed")
        } catch let err as ReadLaterError {
            if case .replyPublishedButBookmarkDeleteFailed(let url, let desc) = err {
                #expect(url.absoluteString == "https://blog.example.com/replies/2/")
                #expect(desc.contains("Post modified concurrently"))
            } else {
                Issue.record("Unexpected ReadLaterError: \(err)")
            }
        }
    }

    @Test("read-later/ISC-5: Delete sends delete action and enforces delete scope")
    func isc5DeleteBookmark() async throws {
        let bookmark = MicropubPost(
            uid: "b1",
            url: URL(string: "https://blog.example.com/bookmarks/page-title/")!,
            published: Date(),
            status: .published,
            visibility: .private,
            bookmarkOf: URL(string: "https://example.org/essay")!
        )

        let noDeleteAccount = makeAccount(scopes: ["create", "update"])
        let clientWithoutScope = ReadLaterClient()
        await #expect(throws: ReadLaterError.missingScope("delete")) {
            try await clientWithoutScope.deleteBookmark(
                account: noDeleteAccount,
                token: "mp_tok",
                bookmark: bookmark
            )
        }

        let deletedURL = OSAllocatedUnfairLock(initialState: Optional<String>.none)
        let session = MockURLProtocol.makeSession { request, body in
            let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            #expect((json["action"] as? String) == "delete")
            #expect((json["mp-destination"] as? String) == "https://blog.example.com")
            let urlValue = json["url"] as? String
            deletedURL.withLock { $0 = urlValue }
            return (makeHTTPResponse(url: request.url!, statusCode: 200), Data())
        }
        let client = ReadLaterClient(micropubClient: MicropubClient(session: session))
        try await client.deleteBookmark(account: makeAccount(), token: "mp_tok", bookmark: bookmark)
        #expect(deletedURL.withLock { $0 } == bookmark.url.absoluteString)
    }

    @Test("read-later/ISC-6: Server error responses surface error_description for 400/401/403/404/409")
    func isc6ErrorDescriptionsPreserved() {
        let cases: [(Int, String, String)] = [
            (400, "invalid_request", "Unknown visibility value"),
            (401, "unauthorized", "Access token has expired"),
            (403, "insufficient_scope", "Token lacks delete scope"),
            (404, "not_found", "Bookmark no longer exists"),
            (409, "conflict", "Post changed at the same time. Try again."),
        ]

        for (status, code, description) in cases {
            let body = Data(#"{"error":"\#(code)","error_description":"\#(description)"}"#.utf8)
            let err = MicropubError.fromHTTPResponse(statusCode: status, data: body)
            #expect(err.localizedDescription.contains(description))
        }
    }

    @Test("read-later/ISC-7: Private bookmarks never become public unless Share is chosen, and offline sync blocks unsupported servers")
    @MainActor
    func isc7PrivateVisibilityGuardInDraftAndSync() async throws {
        // Updating a private bookmark without changing visibility does not send visibility: public.
        let privateBookmark = MicropubPost(
            uid: "b1",
            url: URL(string: "https://blog.example.com/bookmarks/saved/")!,
            published: Date(),
            status: .published,
            visibility: .private,
            title: "Old title",
            bookmarkOf: URL(string: "https://example.org/essay")!
        )
        let titleOnlyEdit = PostDraftInput(
            title: "Updated title",
            status: .published,
            visibility: .private,
            publishedAt: privateBookmark.published,
            bookmarkOf: privateBookmark.bookmarkOf
        )
        let updateData = try titleOnlyEdit.buildUpdatePayload(url: privateBookmark.url, original: privateBookmark)
        let updateJSON = try JSONSerialization.jsonObject(with: updateData) as! [String: Any]
        let replace = updateJSON["replace"] as? [String: Any]
        #expect(replace?["visibility"] == nil)
        #expect((replace?["name"] as? [String]) == ["Updated title"])

        // Offline DraftSyncEngine refuses to publish a queued private bookmark to a server without private visibility.
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("mpcms-rl-sync-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let storage = AppGroupStorage(baseDirectoryURL: tempBase)
        let container = try storage.makeModelContainer(inMemory: true)
        let context = ModelContext(container)

        let olderAccount = makeAccount(supportedVisibilities: [])
        let tokenStore = InMemoryTokenStore(initial: [olderAccount.id: "mp_tok"])
        let draftID = UUID()
        let snapshot = DraftSnapshot(
            id: draftID,
            accountID: olderAccount.id,
            destinationUID: olderAccount.sites[0].id.uid,
            postType: .bookmark,
            title: "Private Link",
            bookmarkOf: "https://example.org/secret",
            targetStatus: .published,
            targetVisibility: .private,
            syncState: .queued
        )
        context.insert(LocalDraft(snapshot: snapshot))
        try context.save()

        let requestsMade = OSAllocatedUnfairLock(initialState: 0)
        let session = MockURLProtocol.makeSession { request, _ in
            requestsMade.withLock { $0 += 1 }
            return (makeHTTPResponse(url: request.url!, statusCode: 201), Data())
        }
        let engine = DraftSyncEngine(
            micropubClient: MicropubClient(session: session),
            mediaClient: MediaClient(session: session),
            storage: storage,
            startMonitoringNetwork: false
        )

        await #expect(throws: ReadLaterError.privateVisibilityUnsupported) {
            _ = try await engine.syncDraft(
                id: draftID,
                modelContext: context,
                accounts: [olderAccount],
                tokenStore: tokenStore
            )
        }
        #expect(requestsMade.withLock { $0 } == 0)
    }

    @Test("PostDraftInput emits visibility on create and update only when set or changed")
    func postDraftInputVisibilityPayloads() throws {
        // Default nil visibility omits `visibility` key on create
        let defaultCreate = try PostDraftInput(
            content: "Public note",
            status: .published,
            visibility: nil
        ).buildCreatePayload()
        let defaultProps = (try JSONSerialization.jsonObject(with: defaultCreate) as! [String: Any])["properties"] as? [String: Any]
        #expect(defaultProps?["visibility"] == nil)

        // Private bookmark create emits `visibility: ["private"]`
        let privateCreate = try PostDraftInput(
            title: "Essay",
            status: .published,
            visibility: .private,
            bookmarkOf: URL(string: "https://example.org/essay")!
        ).buildCreatePayload()
        let privateProps = (try JSONSerialization.jsonObject(with: privateCreate) as! [String: Any])["properties"] as? [String: Any]
        #expect((privateProps?["visibility"] as? [String]) == ["private"])

        // Switching an existing private post to public emits replace.visibility = ["public"]
        let original = MicropubPost(
            uid: "b2",
            url: URL(string: "https://blog.example.com/bookmarks/essay/")!,
            published: Date(),
            status: .published,
            visibility: .private,
            title: "Essay",
            bookmarkOf: URL(string: "https://example.org/essay")!
        )
        let makePublic = try PostDraftInput(
            title: "Essay",
            status: .published,
            visibility: .public,
            publishedAt: original.published,
            bookmarkOf: original.bookmarkOf
        ).buildUpdatePayload(url: original.url, original: original)
        let replace = (try JSONSerialization.jsonObject(with: makePublic) as! [String: Any])["replace"] as? [String: Any]
        #expect((replace?["visibility"] as? [String]) == ["public"])
    }

    @Test("read-later/ISC-8: Pasting a URL fills in page title for save and never replaces an owner-typed title")
    @MainActor
    func isc8PasteURLFillsTitleAndNeverReplacesTypedTitle() async throws {
        let provider = ControlledTitleProvider()
        let controller = PageTitleLookupController(provider: provider, debounceDuration: .zero)

        var title = ""
        let essayURL = URL(string: "https://example.org/essay")!
        controller.urlDidChange(
            essayURL.absoluteString,
            getCurrentTitle: { title },
            setTitle: { title = $0 }
        )

        await provider.waitForRequest(for: essayURL)
        provider.resolve(essayURL, with: .success("The Local-First Essay"))
        await waitUntil { !controller.isLookingUp }

        #expect(title == "The Local-First Essay")

        // Saving sends the auto-filled title as `name`.
        let capturedName = OSAllocatedUnfairLock(initialState: Optional<[String]>.none)
        let session = MockURLProtocol.makeSession { request, body in
            let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            let props = json["properties"] as? [String: Any]
            let name = props?["name"] as? [String]
            capturedName.withLock { $0 = name }
            return (
                makeHTTPResponse(
                    url: request.url!,
                    statusCode: 201,
                    headers: ["Location": "https://blog.example.com/bookmarks/local-first/"]
                ),
                Data()
            )
        }
        let client = ReadLaterClient(micropubClient: MicropubClient(session: session))
        _ = try await client.saveBookmark(
            account: makeAccount(),
            token: "mp_tok",
            url: essayURL,
            title: title
        )
        #expect(capturedName.withLock { $0 } == ["The Local-First Essay"])

        // If the owner types a title during an in-flight lookup, it is never overwritten.
        let secondController = PageTitleLookupController(provider: provider, debounceDuration: .zero)
        var userTitle = ""
        let secondURL = URL(string: "https://example.org/notes")!
        secondController.urlDidChange(
            secondURL.absoluteString,
            getCurrentTitle: { userTitle },
            setTitle: { userTitle = $0 }
        )
        await provider.waitForRequest(for: secondURL)
        userTitle = "My Custom Title"
        secondController.noteTitleChanged(userTitle)
        provider.resolve(secondURL, with: .success("Fetched Page Title"))
        await waitUntil { !secondController.isLookingUp }
        #expect(userTitle == "My Custom Title")
    }

    @Test("read-later/ISC-9: Saving never waits for title lookup and omits name when unfinished, failed, or site-name-only")
    @MainActor
    func isc9SavingNeverWaitsAndDropsSiteNameOnlyTitles() async throws {
        // Site-name-only and interstitial titles are treated as no title.
        #expect(PageTitleFilter.usableTitle("X", for: URL(string: "https://x.com/user/status/123")!) == nil)
        #expect(PageTitleFilter.usableTitle("X (formerly Twitter)", for: URL(string: "https://x.com/user/status/123")!) == nil)
        #expect(PageTitleFilter.usableTitle("example.org", for: URL(string: "https://example.org/essay")!) == nil)
        #expect(PageTitleFilter.usableTitle("Example", for: URL(string: "https://example.org/essay")!) == nil)
        #expect(PageTitleFilter.usableTitle("GitHub", for: URL(string: "https://github.com/org/repo")!) == nil)
        #expect(PageTitleFilter.usableTitle("Just a moment...", for: URL(string: "https://news.example.com/story")!) == nil)
        #expect(PageTitleFilter.usableTitle("   \n  ", for: URL(string: "https://example.org/essay")!) == nil)

        // Real page titles are preserved and whitespace-normalized.
        #expect(
            PageTitleFilter.usableTitle("  X Marks\n  the Spot  ", for: URL(string: "https://x.com/user/status/123")!)
                == "X Marks the Spot"
        )
        #expect(
            PageTitleFilter.usableTitle("Why Local-First Matters — Example", for: URL(string: "https://example.org/essay")!)
                == "Why Local-First Matters — Example"
        )

        // 1. Lookup returns only site name ("X") -> title stays empty.
        let provider = ControlledTitleProvider()
        let xController = PageTitleLookupController(provider: provider, debounceDuration: .zero)
        var xTitle = ""
        let xURL = URL(string: "https://x.com/someone/status/42")!
        xController.urlDidChange(xURL.absoluteString, getCurrentTitle: { xTitle }, setTitle: { xTitle = $0 })
        await provider.waitForRequest(for: xURL)
        provider.resolve(xURL, with: .success("X"))
        await waitUntil { !xController.isLookingUp }
        #expect(xTitle.isEmpty)

        // 2. Lookup fails -> title stays empty.
        let failController = PageTitleLookupController(provider: provider, debounceDuration: .zero)
        var failTitle = ""
        let failURL = URL(string: "https://paywall.example.com/article")!
        failController.urlDidChange(failURL.absoluteString, getCurrentTitle: { failTitle }, setTitle: { failTitle = $0 })
        await provider.waitForRequest(for: failURL)
        provider.resolve(failURL, with: .failure(URLError(.timedOut)))
        await waitUntil { !failController.isLookingUp }
        #expect(failTitle.isEmpty)

        // 3. Unfinished lookup: owner saves immediately without waiting -> `name` omitted from POST.
        let slowController = PageTitleLookupController(provider: provider, debounceDuration: .zero)
        var slowTitle = ""
        let slowURL = URL(string: "https://slow.example.org/long-read")!
        slowController.urlDidChange(slowURL.absoluteString, getCurrentTitle: { slowTitle }, setTitle: { slowTitle = $0 })
        await provider.waitForRequest(for: slowURL)
        #expect(slowController.isLookingUp)

        // Owner hits Save while lookup is still pending.
        slowController.cancel()
        #expect(!slowController.isLookingUp)

        let nameWasPresent = OSAllocatedUnfairLock(initialState: true)
        let session = MockURLProtocol.makeSession { request, body in
            let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            let props = json["properties"] as? [String: Any]
            let hasName = props?["name"] != nil
            nameWasPresent.withLock { $0 = hasName }
            return (
                makeHTTPResponse(
                    url: request.url!,
                    statusCode: 201,
                    headers: ["Location": "https://blog.example.com/bookmarks/slow/"]
                ),
                Data()
            )
        }
        let client = ReadLaterClient(micropubClient: MicropubClient(session: session))
        _ = try await client.saveBookmark(
            account: makeAccount(),
            token: "mp_tok",
            url: slowURL,
            title: slowTitle
        )
        #expect(nameWasPresent.withLock { $0 } == false)

        // Clean up the suspended continuation; late resolution must not fill slowTitle.
        provider.resolve(slowURL, with: .success("Late Slow Title"))
        await Task.yield()
        #expect(slowTitle.isEmpty)
    }

    @Test("read-later/ISC-10: Changing URL during or after lookup never uses the old page's title")
    @MainActor
    func isc10URLChangeIgnoresStaleLookupResult() async {
        let provider = ControlledTitleProvider()
        let controller = PageTitleLookupController(provider: provider, debounceDuration: .zero)

        var title = ""
        let urlA = URL(string: "https://example.org/page-a")!
        let urlB = URL(string: "https://example.org/page-b")!

        // Start lookup for URL A (still pending).
        controller.urlDidChange(urlA.absoluteString, getCurrentTitle: { title }, setTitle: { title = $0 })
        await provider.waitForRequest(for: urlA)

        // Change URL to URL B before URL A completes.
        controller.urlDidChange(urlB.absoluteString, getCurrentTitle: { title }, setTitle: { title = $0 })
        await provider.waitForRequest(for: urlB)

        // URL A resolves late -> MUST be ignored.
        provider.resolve(urlA, with: .success("Old Page A Title"))
        await Task.yield()
        #expect(title.isEmpty)

        // URL B resolves -> fills in URL B's title.
        provider.resolve(urlB, with: .success("New Page B Title"))
        await waitUntil { !controller.isLookingUp }
        #expect(title == "New Page B Title")

        // Changing to URL C (whose lookup fails) clears the untouched auto-filled title from URL B.
        let urlC = URL(string: "https://example.org/page-c")!
        controller.urlDidChange(urlC.absoluteString, getCurrentTitle: { title }, setTitle: { title = $0 })
        #expect(title.isEmpty)
        await provider.waitForRequest(for: urlC)
        provider.resolve(urlC, with: .failure(URLError(.cannotFindHost)))
        await waitUntil { !controller.isLookingUp }
        #expect(title.isEmpty)
    }

    @Test("ReadLaterClient.updateBookmarkTitle updates or clears name without changing visibility")
    func updateBookmarkTitlePreservesPrivateVisibility() async throws {
        let bookmark = MicropubPost(
            uid: "b1",
            url: URL(string: "https://blog.example.com/bookmarks/untitled/")!,
            published: Date(),
            status: .published,
            visibility: .private,
            title: "X",
            bookmarkOf: URL(string: "https://example.org/essay")!
        )

        // Requires update scope
        let noUpdateAccount = makeAccount(scopes: ["create", "delete"])
        await #expect(throws: ReadLaterError.missingScope("update")) {
            _ = try await ReadLaterClient().updateBookmarkTitle(
                account: noUpdateAccount,
                token: "mp_tok",
                bookmark: bookmark,
                title: "Better Title"
            )
        }

        let capturedBodies = OSAllocatedUnfairLock(initialState: [Data]())
        let session = MockURLProtocol.makeSession { request, body in
            capturedBodies.withLock { $0.append(body) }
            return (
                makeHTTPResponse(url: request.url!, statusCode: 200),
                Data(#"{"url":"https://blog.example.com/bookmarks/untitled/"}"#.utf8)
            )
        }
        let client = ReadLaterClient(micropubClient: MicropubClient(session: session))

        // 1. Setting a title sends replace.name only, keeping visibility private.
        _ = try await client.updateBookmarkTitle(
            account: makeAccount(),
            token: "mp_tok",
            bookmark: bookmark,
            title: "  A Real Essay Title  "
        )

        // 2. Clearing a title sends delete: ["name"], keeping visibility private.
        _ = try await client.updateBookmarkTitle(
            account: makeAccount(),
            token: "mp_tok",
            bookmark: bookmark,
            title: "   "
        )

        let rawBodies = capturedBodies.withLock { $0 }
        #expect(rawBodies.count == 2)
        let bodies = try rawBodies.map { try JSONSerialization.jsonObject(with: $0) as! [String: Any] }

        let setReplace = bodies[0]["replace"] as? [String: Any]
        #expect((bodies[0]["action"] as? String) == "update")
        #expect((bodies[0]["url"] as? String) == bookmark.url.absoluteString)
        #expect((setReplace?["name"] as? [String]) == ["A Real Essay Title"])
        #expect(setReplace?["visibility"] == nil)
        #expect(setReplace?["post-status"] == nil)
        #expect(setReplace?["published"] == nil)
        #expect(bodies[0]["delete"] == nil)

        #expect((bodies[1]["action"] as? String) == "update")
        #expect((bodies[1]["delete"] as? [String]) == ["name"])
        #expect(bodies[1]["replace"] == nil)
    }

    @Test("ReadLaterClient.shareBookmark includes optional updated title only when provided")
    func shareBookmarkOptionalTitle() async throws {
        let bookmark = MicropubPost(
            uid: "b2",
            url: URL(string: "https://blog.example.com/bookmarks/page/")!,
            published: Date(timeIntervalSince1970: 1_700_000_000),
            status: .published,
            visibility: .private,
            bookmarkOf: URL(string: "https://example.org/essay")!
        )
        let shareDate = ISO8601DateParser.parse("2026-12-31T10:00:00.000Z")!

        let capturedBodies = OSAllocatedUnfairLock(initialState: [Data]())
        let session = MockURLProtocol.makeSession { request, body in
            capturedBodies.withLock { $0.append(body) }
            return (makeHTTPResponse(url: request.url!, statusCode: 200), Data(#"{"url":"https://blog.example.com/bookmarks/page/"}"#.utf8))
        }
        let client = ReadLaterClient(micropubClient: MicropubClient(session: session))

        _ = try await client.shareBookmark(
            account: makeAccount(),
            token: "mp_tok",
            bookmark: bookmark,
            note: "Great read",
            title: "Fetched Essay Title",
            publishedAt: shareDate
        )
        _ = try await client.shareBookmark(
            account: makeAccount(),
            token: "mp_tok",
            bookmark: bookmark,
            note: "",
            title: nil,
            publishedAt: shareDate
        )

        let bodies = try capturedBodies.withLock { $0 }.map {
            try JSONSerialization.jsonObject(with: $0) as! [String: Any]
        }
        let firstReplace = bodies[0]["replace"] as? [String: Any]
        #expect((firstReplace?["name"] as? [String]) == ["Fetched Essay Title"])
        #expect((firstReplace?["visibility"] as? [String]) == ["public"])
        #expect((firstReplace?["content"] as? [String]) == ["Great read"])

        let secondReplace = bodies[1]["replace"] as? [String: Any]
        #expect(secondReplace?["name"] == nil)
        #expect((secondReplace?["visibility"] as? [String]) == ["public"])
    }

    @Test("PageTitleFilter.classify and PageTitleLookupController.fetchNow/seedInitialURL handle on-demand lookups safely")
    @MainActor
    func classifyAndManualFetchNowBehavior() async {
        // Classification distinguishes real titles, site-name/interstitial walls, and unavailable titles.
        #expect(
            PageTitleFilter.classify("Deep Dive on Swift 6", for: URL(string: "https://example.org/swift")!)
                == .found("Deep Dive on Swift 6")
        )
        #expect(
            PageTitleFilter.classify("X", for: URL(string: "https://x.com/user/status/1")!)
                == .siteNameOnly("X")
        )
        #expect(
            PageTitleFilter.classify("Just a moment...", for: URL(string: "https://news.example.org/story")!)
                == .siteNameOnly("Just a moment...")
        )
        #expect(
            PageTitleFilter.classify("Access to this page has been denied", for: URL(string: "https://www.axios.com/story")!)
                == .siteNameOnly("Access to this page has been denied")
        )
        #expect(
            PageTitleFilter.classify("axios.com", for: URL(string: "https://www.axios.com/story")!)
                == .siteNameOnly("axios.com")
        )
        #expect(
            PageTitleFilter.classify("   ", for: URL(string: "https://example.org/story")!)
                == .unavailable
        )
        #expect(
            PageTitleFilter.classify(nil, for: URL(string: "https://example.org/story")!)
                == .unavailable
        )

        let provider = ControlledTitleProvider()
        let controller = PageTitleLookupController(provider: provider, debounceDuration: .zero)

        // 1. seedInitialURL suppresses auto-fetch on initial open, while a subsequent URL change triggers lookup.
        let initialURL = URL(string: "https://example.org/existing")!
        var title = ""
        controller.seedInitialURL(initialURL.absoluteString)
        controller.urlDidChange(initialURL.absoluteString, getCurrentTitle: { title }, setTitle: { title = $0 })
        #expect(!controller.isLookingUp)

        let changedURL = URL(string: "https://example.org/changed")!
        controller.urlDidChange(changedURL.absoluteString, getCurrentTitle: { title }, setTitle: { title = $0 })
        await provider.waitForRequest(for: changedURL)
        provider.resolve(changedURL, with: .success("Changed URL Title"))
        await waitUntil { !controller.isLookingUp }
        #expect(title == "Changed URL Title")

        // 2. fetchNow fetches immediately even when a title already exists, overwrites on .found,
        // and leaves existing title untouched on .siteNameOnly or .unavailable.
        title = "X"
        controller.seedExistingTitle(title)
        let xURL = URL(string: "https://x.com/user/status/99")!
        let siteOnlyTask = Task { @MainActor in
            await controller.fetchNow(for: xURL.absoluteString) { title = $0 }
        }
        await provider.waitForRequest(for: xURL)
        provider.resolve(xURL, with: .success("X"))
        let siteOnlyResult = await siteOnlyTask.value
        #expect(siteOnlyResult == .siteNameOnly("X"))
        #expect(title == "X")

        let articleURL = URL(string: "https://example.org/real-article")!
        let foundTask = Task { @MainActor in
            await controller.fetchNow(for: articleURL.absoluteString) { title = $0 }
        }
        await provider.waitForRequest(for: articleURL)
        provider.resolve(articleURL, with: .success("Real Article Headline"))
        let foundResult = await foundTask.value
        #expect(foundResult == .found("Real Article Headline"))
        #expect(title == "Real Article Headline")

        // 3. Changing the URL while fetchNow is in-flight drops the stale result (read-later/ISC-10).
        var raceTitle = ""
        let raceController = PageTitleLookupController(provider: provider, debounceDuration: .zero)
        let urlA = URL(string: "https://example.org/race-a")!
        let urlB = URL(string: "https://example.org/race-b")!

        let staleFetchTask = Task { @MainActor in
            await raceController.fetchNow(for: urlA.absoluteString) { raceTitle = $0 }
        }
        await provider.waitForRequest(for: urlA)

        raceController.urlDidChange(urlB.absoluteString, getCurrentTitle: { raceTitle }, setTitle: { raceTitle = $0 })
        await provider.waitForRequest(for: urlB)

        provider.resolve(urlA, with: .success("Stale A Title"))
        let staleResult = await staleFetchTask.value
        #expect(staleResult == .cancelled)
        #expect(raceTitle.isEmpty)

        provider.resolve(urlB, with: .success("Fresh B Title"))
        await waitUntil { !raceController.isLookingUp }
        #expect(raceTitle == "Fresh B Title")
    }

    @Test("ComposerVisibilityPolicy preserves private/unlisted draft visibility when site stops advertising it")
    func composerVisibilityPolicyPreservesPrivateDrafts() {
        // Brand-new public draft on server with no advertised visibilities keeps picker hidden and target nil.
        #expect(
            ComposerVisibilityPolicy.availableVisibilities(
                supportedVisibilities: [],
                currentVisibility: .public,
                originalVisibility: nil
            ).isEmpty
        )
        #expect(
            ComposerVisibilityPolicy.effectiveTargetVisibility(
                currentVisibility: .public,
                originalVisibility: nil,
                isEditingExistingPost: false,
                supportedVisibilities: []
            ) == nil
        )
        #expect(
            ComposerVisibilityPolicy.validationError(
                effectiveVisibility: nil,
                supportedVisibilities: []
            ) == nil
        )

        // Reopened private local draft when account advertises NO visibilities preserves .private and blocks submit.
        let optionsWhenEmpty = ComposerVisibilityPolicy.availableVisibilities(
            supportedVisibilities: [],
            currentVisibility: .private,
            originalVisibility: nil
        )
        #expect(optionsWhenEmpty == [.public, .private])

        let effectiveWhenEmpty = ComposerVisibilityPolicy.effectiveTargetVisibility(
            currentVisibility: .private,
            originalVisibility: nil,
            isEditingExistingPost: false,
            supportedVisibilities: []
        )
        #expect(effectiveWhenEmpty == .private)
        #expect(
            ComposerVisibilityPolicy.validationError(
                effectiveVisibility: effectiveWhenEmpty,
                supportedVisibilities: []
            ) == ReadLaterError.privateVisibilityUnsupported.localizedDescription
        )

        // Reopened private local draft when account advertises only [.public, .unlisted] still preserves .private and blocks submit.
        let optionsWithoutPrivate = ComposerVisibilityPolicy.availableVisibilities(
            supportedVisibilities: [.public, .unlisted],
            currentVisibility: .private,
            originalVisibility: nil
        )
        #expect(optionsWithoutPrivate == [.public, .unlisted, .private])
        #expect(
            ComposerVisibilityPolicy.validationError(
                effectiveVisibility: .private,
                supportedVisibilities: [.public, .unlisted]
            ) == ReadLaterError.privateVisibilityUnsupported.localizedDescription
        )

        // Reopened unlisted local draft when account advertises only [.public] preserves .unlisted and blocks submit.
        let effectiveUnlisted = ComposerVisibilityPolicy.effectiveTargetVisibility(
            currentVisibility: .unlisted,
            originalVisibility: nil,
            isEditingExistingPost: false,
            supportedVisibilities: [.public]
        )
        #expect(effectiveUnlisted == .unlisted)
        #expect(
            ComposerVisibilityPolicy.validationError(
                effectiveVisibility: effectiveUnlisted,
                supportedVisibilities: [.public]
            ) != nil
        )

        // Explicitly changing visibility to .public or restoring server .private support allows submission.
        #expect(
            ComposerVisibilityPolicy.validationError(
                effectiveVisibility: ComposerVisibilityPolicy.effectiveTargetVisibility(
                    currentVisibility: .public,
                    originalVisibility: nil,
                    isEditingExistingPost: false,
                    supportedVisibilities: [.public]
                ),
                supportedVisibilities: [.public]
            ) == nil
        )
        #expect(
            ComposerVisibilityPolicy.validationError(
                effectiveVisibility: .private,
                supportedVisibilities: [.public, .unlisted, .private]
            ) == nil
        )
    }

    @Test("PageTitleLookupController distinguishes SwiftUI async .onChange auto-fills from user edits")
    @MainActor
    func swiftUIAsyncOnChangeDistinguishesAutoFillFromUserEdits() async {
        let provider = ControlledTitleProvider()
        let controller = PageTitleLookupController(provider: provider, debounceDuration: .zero)
        var title = ""

        // 1. Lookup fills URL A's title, then SwiftUI delivers .onChange(of: title) asynchronously AFTER applyAutoFill returned.
        let urlA = URL(string: "https://example.org/essay-a")!
        controller.urlDidChange(urlA.absoluteString, getCurrentTitle: { title }, setTitle: { title = $0 })
        await provider.waitForRequest(for: urlA)
        provider.resolve(urlA, with: .success("Essay A Title"))
        await waitUntil { !controller.isLookingUp }
        #expect(title == "Essay A Title")

        // Simulate SwiftUI's delayed .onChange callback for the auto-filled value.
        controller.noteTitleChanged(title)

        // 2. Changing URL to URL B MUST clear Essay A's untouched auto-filled title and look up URL B.
        let urlB = URL(string: "https://example.org/essay-b")!
        controller.urlDidChange(urlB.absoluteString, getCurrentTitle: { title }, setTitle: { title = $0 })
        #expect(title.isEmpty)

        // Simulate SwiftUI's delayed .onChange callback for the programmatic clear.
        controller.noteTitleChanged(title)

        await provider.waitForRequest(for: urlB)
        provider.resolve(urlB, with: .success("Essay B Title"))
        await waitUntil { !controller.isLookingUp }
        #expect(title == "Essay B Title")
        controller.noteTitleChanged(title)

        // 3. Genuine user edit MUST still be recognized and protected from a third URL change.
        title = "My Custom Headline"
        controller.noteTitleChanged(title)

        let urlC = URL(string: "https://example.org/essay-c")!
        controller.urlDidChange(urlC.absoluteString, getCurrentTitle: { title }, setTitle: { title = $0 })
        #expect(!controller.isLookingUp)
        #expect(title == "My Custom Headline")
    }

    @Test("PageTitleLookupController.fetchNow discards late results if the owner edits the title while in flight")
    @MainActor
    func fetchNowProtectsInFlightUserEdits() async {
        let provider = ControlledTitleProvider()
        let controller = PageTitleLookupController(provider: provider, debounceDuration: .zero)
        var title = ""
        let targetURL = URL(string: "https://example.org/in-flight")!

        let fetchTask = Task { @MainActor in
            await controller.fetchNow(
                for: targetURL.absoluteString,
                getCurrentTitle: { title },
                setTitle: { title = $0 }
            )
        }
        await provider.waitForRequest(for: targetURL)

        // Owner types their own title while the on-demand fetch is still in flight.
        title = "Owner Typed Title"
        controller.noteTitleChanged(title)

        // Late network response completes -> MUST return .cancelled and preserve the owner's text.
        provider.resolve(targetURL, with: .success("Fetched Server Headline"))
        let result = await fetchTask.value
        #expect(result == .cancelled)
        #expect(title == "Owner Typed Title")
        #expect(!controller.isLookingUp)
    }

    @Test("ReadLaterClient.listAllBookmarks paginates past 100 pages and errors on stalled/repeated pagination")
    func listAllBookmarksPaginatesPast100PagesAndDetectsLoops() async throws {
        // 1. 105 pages (1 item per page), mixing private notes (even pages) and private bookmarks (odd pages).
        let totalPages = 105
        let pageRequests = OSAllocatedUnfairLock(initialState: 0)
        let deepSession = MockURLProtocol.makeSession { request, _ in
            pageRequests.withLock { $0 += 1 }
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let offset = Int(components.queryItems?.first(where: { $0.name == "offset" })?.value ?? "0") ?? 0
            let hasMore = (offset + 1) < totalPages
            let isBookmark = (offset % 2 == 1)
            let day = 1 + (offset % 28)
            let month = 1 + (offset / 28)
            let published = String(format: "2026-%02d-%02dT12:00:00.000Z", month, day)

            let itemJSON: String
            if isBookmark {
                itemJSON = """
                {
                  "type": ["h-entry"],
                  "properties": {
                    "url": ["https://blog.example.com/bookmarks/item-\(offset)/"],
                    "name": ["Bookmark \(offset)"],
                    "bookmark-of": ["https://example.org/item-\(offset)"],
                    "post-status": ["published"],
                    "visibility": ["private"],
                    "published": ["\(published)"]
                  }
                }
                """
            } else {
                itemJSON = """
                {
                  "type": ["h-entry"],
                  "properties": {
                    "url": ["https://blog.example.com/notes/private-\(offset)/"],
                    "content": ["Private note \(offset)"],
                    "post-status": ["published"],
                    "visibility": ["private"],
                    "published": ["\(published)"]
                  }
                }
                """
            }

            let body = """
            {
              "items": [\(itemJSON)],
              "paging": { "limit": 1, "offset": \(offset), "total": \(totalPages), "hasMore": \(hasMore ? "true" : "false") }
            }
            """
            return (makeHTTPResponse(url: request.url!), Data(body.utf8))
        }

        let deepClient = ReadLaterClient(micropubClient: MicropubClient(session: deepSession))
        let allBookmarks = try await deepClient.listAllBookmarks(
            account: makeAccount(),
            token: "mp_tok",
            pageSize: 1
        )
        #expect(pageRequests.withLock { $0 } == totalPages)
        #expect(allBookmarks.count == totalPages / 2) // 52 odd-indexed bookmarks (1, 3, ..., 103)
        #expect(allBookmarks.contains(where: { $0.url.absoluteString == "https://blog.example.com/bookmarks/item-103/" }))

        // 2. Server that ignores offset and repeats page 0 with hasMore=true -> stops and throws incompletePagination.
        let loopRequests = OSAllocatedUnfairLock(initialState: 0)
        let loopingSession = MockURLProtocol.makeSession { request, _ in
            loopRequests.withLock { $0 += 1 }
            let body = """
            {
              "items": [
                {
                  "type": ["h-entry"],
                  "properties": {
                    "url": ["https://blog.example.com/bookmarks/same/"],
                    "name": ["Repeated Bookmark"],
                    "bookmark-of": ["https://example.org/same"],
                    "post-status": ["published"],
                    "visibility": ["private"],
                    "published": ["2026-12-30T10:00:00.000Z"]
                  }
                }
              ],
              "paging": { "limit": 1, "offset": 0, "total": 500, "hasMore": true }
            }
            """
            return (makeHTTPResponse(url: request.url!), Data(body.utf8))
        }
        let loopingClient = ReadLaterClient(micropubClient: MicropubClient(session: loopingSession))
        do {
            _ = try await loopingClient.listAllBookmarks(account: makeAccount(), token: "mp_tok", pageSize: 1)
            Issue.record("Expected ReadLaterError.incompletePagination for repeated pages")
        } catch let error as ReadLaterError {
            if case .incompletePagination = error {
                // expected
            } else {
                Issue.record("Unexpected ReadLaterError: \(error)")
            }
        }
        #expect(loopRequests.withLock { $0 } == 2)

        // 3. Server that returns an empty page while still reporting hasMore=true -> throws incompletePagination.
        let emptyMoreSession = MockURLProtocol.makeSession { request, _ in
            let body = """
            {
              "items": [],
              "paging": { "limit": 100, "offset": 0, "total": 50, "hasMore": true }
            }
            """
            return (makeHTTPResponse(url: request.url!), Data(body.utf8))
        }
        let emptyMoreClient = ReadLaterClient(micropubClient: MicropubClient(session: emptyMoreSession))
        do {
            _ = try await emptyMoreClient.listAllBookmarks(account: makeAccount(), token: "mp_tok")
            Issue.record("Expected ReadLaterError.incompletePagination for empty page with hasMore=true")
        } catch let error as ReadLaterError {
            if case .incompletePagination = error {
                // expected
            } else {
                Issue.record("Unexpected ReadLaterError: \(error)")
            }
        }
    }

    @Test("ReadLaterClient.shareBookmark explicitly deletes existing private content when shared with empty note")
    func shareBookmarkDeletesExistingPrivateContentWhenCleared() async throws {
        let bookmarkWithPrivateNote = MicropubPost(
            uid: "b-priv",
            url: URL(string: "https://blog.example.com/bookmarks/private-note/")!,
            published: Date(timeIntervalSince1970: 1_700_000_000),
            status: .published,
            visibility: .private,
            title: "Essay",
            content: "Private reminder: check this before quoting",
            bookmarkOf: URL(string: "https://example.org/essay")!
        )
        let bookmarkWithoutContent = MicropubPost(
            uid: "b-empty",
            url: URL(string: "https://blog.example.com/bookmarks/no-note/")!,
            published: Date(timeIntervalSince1970: 1_700_000_000),
            status: .published,
            visibility: .private,
            title: "Essay",
            content: "",
            bookmarkOf: URL(string: "https://example.org/essay-2")!
        )
        let shareDate = ISO8601DateParser.parse("2026-12-31T10:30:00.000Z")!

        let capturedBodies = OSAllocatedUnfairLock(initialState: [Data]())
        let session = MockURLProtocol.makeSession { request, body in
            capturedBodies.withLock { $0.append(body) }
            return (
                makeHTTPResponse(url: request.url!, statusCode: 200),
                Data(#"{"url":"https://blog.example.com/bookmarks/private-note/"}"#.utf8)
            )
        }
        let client = ReadLaterClient(micropubClient: MicropubClient(session: session))

        // 1. Existing private content + empty/whitespace/nil note -> MUST emit delete: ["content"].
        _ = try await client.shareBookmark(
            account: makeAccount(),
            token: "mp_tok",
            bookmark: bookmarkWithPrivateNote,
            note: "   \n ",
            publishedAt: shareDate
        )
        _ = try await client.shareBookmark(
            account: makeAccount(),
            token: "mp_tok",
            bookmark: bookmarkWithPrivateNote,
            note: nil,
            publishedAt: shareDate
        )

        // 2. Existing private content + explicit public note -> replaces content, no delete.
        _ = try await client.shareBookmark(
            account: makeAccount(),
            token: "mp_tok",
            bookmark: bookmarkWithPrivateNote,
            note: "Public commentary",
            publishedAt: shareDate
        )

        // 3. No existing content + empty note -> neither replace.content nor delete.
        _ = try await client.shareBookmark(
            account: makeAccount(),
            token: "mp_tok",
            bookmark: bookmarkWithoutContent,
            note: "",
            publishedAt: shareDate
        )

        let bodies = try capturedBodies.withLock { $0 }.map {
            try JSONSerialization.jsonObject(with: $0) as! [String: Any]
        }
        #expect(bodies.count == 4)

        let clearedWhitespaceReplace = bodies[0]["replace"] as? [String: Any]
        #expect(clearedWhitespaceReplace?["content"] == nil)
        #expect((bodies[0]["delete"] as? [String]) == ["content"])

        let clearedNilReplace = bodies[1]["replace"] as? [String: Any]
        #expect(clearedNilReplace?["content"] == nil)
        #expect((bodies[1]["delete"] as? [String]) == ["content"])

        let replacedReplace = bodies[2]["replace"] as? [String: Any]
        #expect((replacedReplace?["content"] as? [String]) == ["Public commentary"])
        #expect(bodies[2]["delete"] == nil)

        let emptyReplace = bodies[3]["replace"] as? [String: Any]
        #expect(emptyReplace?["content"] == nil)
        #expect(bodies[3]["delete"] == nil)
    }

    @Test("PageTitleLookupController.seedSharedURL filters site-name-only Share Sheet titles and starts lookup")
    @MainActor
    func seedSharedURLFiltersSiteNameOnlyTitles() async {
        let provider = ControlledTitleProvider()

        // 1. Incoming site-name-only title ("X") is rejected -> clears title and starts lookup.
        let controller1 = PageTitleLookupController(provider: provider, debounceDuration: .zero)
        let xURL = URL(string: "https://x.com/user/status/42")!
        var title1 = ""
        controller1.seedSharedURL(
            xURL,
            incomingTitle: "X",
            getCurrentTitle: { title1 },
            setTitle: { title1 = $0 }
        )
        #expect(title1.isEmpty)
        #expect(controller1.isLookingUp)
        await provider.waitForRequest(for: xURL)
        provider.resolve(xURL, with: .success("X"))
        await waitUntil { !controller1.isLookingUp }
        #expect(title1.isEmpty)

        // 2. Incoming interstitial/domain title ("Just a moment...") is rejected -> lookup fills real headline.
        let controller2 = PageTitleLookupController(provider: provider, debounceDuration: .zero)
        let storyURL = URL(string: "https://www.axios.com/story/123")!
        var title2 = ""
        controller2.seedSharedURL(
            storyURL,
            incomingTitle: "axios.com",
            getCurrentTitle: { title2 },
            setTitle: { title2 = $0 }
        )
        #expect(title2.isEmpty)
        #expect(controller2.isLookingUp)
        await provider.waitForRequest(for: storyURL)
        provider.resolve(storyURL, with: .success("Real Story Headline"))
        await waitUntil { !controller2.isLookingUp }
        #expect(title2 == "Real Story Headline")

        // 3. Incoming usable headline is normalized, seeded as owner-provided, and skips network lookup.
        let controller3 = PageTitleLookupController(provider: provider, debounceDuration: .zero)
        let swiftURL = URL(string: "https://example.org/swift-6")!
        var title3 = ""
        controller3.seedSharedURL(
            swiftURL,
            incomingTitle: "  Deep Dive on Swift 6  ",
            getCurrentTitle: { title3 },
            setTitle: { title3 = $0 }
        )
        #expect(title3 == "Deep Dive on Swift 6")
        #expect(!controller3.isLookingUp)

        // Simulate SwiftUI's async .onChange delivery for the seeded title, then change URL -> must stay protected.
        controller3.noteTitleChanged(title3)
        let otherURL = URL(string: "https://example.org/other")!
        controller3.urlDidChange(otherURL.absoluteString, getCurrentTitle: { title3 }, setTitle: { title3 = $0 })
        #expect(!controller3.isLookingUp)
        #expect(title3 == "Deep Dive on Swift 6")
    }
}

@MainActor
private final class ControlledTitleProvider: PageTitleProvider {
    private var pending: [URL: CheckedContinuation<String?, Error>] = [:]
    private var waiters: [URL: [CheckedContinuation<Void, Never>]] = [:]

    func fetchTitle(for url: URL) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            pending[url] = continuation
            let waiting = waiters.removeValue(forKey: url) ?? []
            for w in waiting { w.resume() }
        }
    }

    func waitForRequest(for url: URL) async {
        if pending[url] != nil { return }
        await withCheckedContinuation { continuation in
            waiters[url, default: []].append(continuation)
        }
    }

    func resolve(_ url: URL, with result: Result<String?, Error>) {
        guard let continuation = pending.removeValue(forKey: url) else { return }
        continuation.resume(with: result)
    }
}

@MainActor
private func waitUntil(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<200 {
        if condition() { return }
        await Task.yield()
    }
}
