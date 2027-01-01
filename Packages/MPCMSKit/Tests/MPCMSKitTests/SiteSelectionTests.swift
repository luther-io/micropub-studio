import Foundation
import os
import SwiftData
import Testing
@testable import MPCMSKit

@Suite("Multi-Site selection and isolation")
struct SiteSelectionTests {
    private let garden = MicropubDestination(uid: "garden", name: "Garden")
    private let notes = MicropubDestination(
        uid: "Site:+A/1&x=2", name: "Personal Blog", url: URL(string: "https://notes.example.com/")
    )

    private func server(_ host: String = "cms.example.com") -> Account {
        let base = URL(string: "https://\(host)/")!
        return Account(
            siteName: host, signInURL: base.appending(path: "sites/garden"),
            meURL: base.appending(path: "profiles/writer"), siteURL: nil,
            micropubEndpoint: base.appending(path: "micropub"), mediaEndpoint: base.appending(path: "media"),
            tokenEndpoint: base.appending(path: "token"), scopes: ["create", "read", "media"],
            destinations: [garden, notes], supportedVisibilities: [.private]
        )
    }

    @Test("ISC-4,14,16,17: two devices restore independent Sites and aliases after a rename and reorder")
    func restoreSelection() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = AppGroupStorage(baseDirectoryURL: root.appending(path: "mac"))
        let phone = AppGroupStorage(baseDirectoryURL: root.appending(path: "phone"))
        var first = server()
        var second = server("preview.example.com")
        let target = SiteID(accountID: first.id, uid: notes.uid)
        let other = SiteID(accountID: second.id, uid: notes.uid)
        #expect(first.sites.map(\.id.uid) == [garden.uid, notes.uid])
        #expect([first, second].selection(restoring: nil) == nil)
        try phone.saveSettings(StoredAppSettings(
            accounts: [first, second], selectedAccountID: second.id, selectedDestinationUID: notes.uid
        ))
        first.serverAlias = "Production"
        first.siteAliases[target] = "Journal"
        second.serverAlias = "Staging"
        #expect(second.scoped(to: other)?.siteLabel == "Personal Blog · Staging")
        try mac.saveSettings(StoredAppSettings(
            accounts: [first, second], selectedAccountID: first.id, selectedDestinationUID: notes.uid
        ))
        let renamed = MicropubDestination(
            uid: notes.uid, name: "Field Notes", url: URL(string: "https://renamed.example.org/new-handle/")
        )
        for store in [mac, phone] {
            var saved = store.loadSettings()
            saved.accounts[0].applyConfig(MicropubConfig(destinations: [renamed, garden]))
            saved.accounts.reverse()
            try store.saveSettings(saved)
        }
        let restored = mac.loadSettings()
        #expect(restored.selectedSiteID == target)
        #expect(phone.loadSettings().selectedSiteID == other)
        #expect(phone.loadSettings().accounts.account(for: target)?.siteLabel == "Field Notes · cms.example.com")
        var scoped = try #require(restored.accounts.account(for: target))
        #expect(scoped.siteLabel == "Journal · Production")
        #expect(scoped.siteURL == renamed.url)
        scoped.serverAlias = nil
        scoped.siteAliases[target] = nil
        #expect(scoped.siteLabel == "Field Notes · cms.example.com")
        #expect(scoped.sites.first?.id == target)
        #expect(scoped.micropubEndpoint == first.micropubEndpoint)
        #expect(scoped.meURL == first.meURL)
    }

    @Test("Equivalent display strings with different UID bytes cannot substitute for one another")
    func opaqueUIDs() {
        var connection = server()
        connection.applyConfig(MicropubConfig(destinations: [.init(uid: "caf\u{e9}", name: "Notes")]))
        let saved = connection.sites[0].id
        connection.siteAliases[saved] = "Private"
        connection.applyConfig(MicropubConfig(destinations: [.init(uid: "cafe\u{301}", name: "Notes")]))
        #expect(connection.scoped(to: saved) == nil)
        #expect(connection.sites[0].label == "Notes · cms.example.com")
    }

    @Test("ISC-5: only new work can use a sole Site; a missing or empty grant never becomes implicit")
    func changingAccess() throws {
        var account = server()
        let original = account.sites[1].id
        #expect(throws: DraftSyncError.siteUnavailable) { try account.requestDestination(nil) }
        account.applyConfig(MicropubConfig(destinations: [garden, notes, .init(uid: "new", name: "Added")]))
        #expect([account].selection(restoring: original) == original)
        account.applyConfig(MicropubConfig(destinations: [garden]))
        #expect([account].selection(restoring: original)?.uid == garden.uid)
        #expect([account].account(for: original) == nil)
        account.applyConfig(try JSONDecoder().decode(MicropubConfig.self, from: Data(#"{"destination":[]}"#.utf8)))
        #expect(account.sites.isEmpty)
        #expect([account].selection(restoring: original) == nil)
        account.applyConfig(MicropubConfig())
        #expect(throws: DraftSyncError.siteUnavailable) { try account.requestDestination(nil) }
        account.applyConfig(MicropubConfig(destinations: [notes]))
        account.needsReauthorization = true
        #expect(account.scoped(to: original) == nil)
    }

    @Test("ISC-6: a later refresh, switch or return invalidates pending responses and pagination")
    func staleResponses() {
        let sites = server().sites
        var session = SiteSession(sites[0].id)
        let lists: [SiteSession.List] = [.posts, .media, .readLater, .categories]
        let old = lists.map { session.begin($0) }
        for (list, request) in zip(lists, old) { #expect(session.accepts(request, for: list)) }
        let pagination = session.begin(.posts)
        #expect(!session.accepts(old[0], for: .posts))
        _ = session.begin(.posts)
        #expect(!session.accepts(pagination, for: .posts))
        for site in sites.reversed() {
            session = SiteSession(site.id)
            for (list, request) in zip(lists, old) {
                _ = session.begin(list)
                #expect(!session.accepts(request, for: list))
            }
        }
    }

    @Test("ISC-6: non-first Site uses its exact UID for lists, pagination, categories and private bookmarks")
    func nonFirstRequests() async throws {
        let connection = server()
        let account = try #require(connection.scoped(to: connection.sites[1].id))
        let uid = notes.uid
        let session = MockURLProtocol.makeSession { request, _ in
            let url = try #require(request.url)
            let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            #expect(url.host == "cms.example.com")
            #expect(query.filter { $0.name == "mp-destination" }.map(\.value) == [uid])
            #expect(url.absoluteString.contains("%2B"))
            if query.contains(URLQueryItem(name: "q", value: "category")) {
                return (makeHTTPResponse(url: url), Data(#"{"categories":["Field notes"]}"#.utf8))
            }
            if query.contains(URLQueryItem(name: "visibility", value: "private")) {
                #expect(!query.contains { $0.name == "post-status" })
            } else {
                #expect(query.contains(URLQueryItem(name: "offset", value: "20")))
            }
            return (makeHTTPResponse(url: url), Data(#"{"items":[]}"#.utf8))
        }
        let client = MicropubClient(session: session)
        _ = try await client.listPosts(account: account, token: "fixture", offset: 20)
        _ = try await MediaClient(session: session).listMedia(account: account, token: "fixture", offset: 20)
        _ = try await ReadLaterClient(micropubClient: client).listAllBookmarks(account: account, token: "fixture")
        #expect(try await client.fetchCategories(account: account, token: "fixture") == ["Field notes"])
    }

    @Test("A same-server redirect cannot silently drop or change the Site")
    func redirectedSelection() {
        let url = URL(string: "https://cms.example.com/micropub?q=source&mp-destination=notes")!
        var original = URLRequest(url: url)
        original.setValue("Bearer fixture", forHTTPHeaderField: "Authorization")
        for query in ["q=source", "q=source&mp-destination=garden"] {
            let next = URLRequest(url: URL(string: "https://cms.example.com/micropub/?\(query)")!)
            #expect(SecureRedirectPolicy.sanitizedRedirectRequest(
                originalURL: url, originalRequest: original, newRequest: next
            ) == nil)
        }
    }

    @MainActor
    @Test("ISC-12: Share actions stay on the displayed Site through immediate delivery and handoff",
          arguments: ShareAction.allCases)
    func shareActions(_ action: ShareAction) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AppGroupStorage(baseDirectoryURL: root)
        let account = server()
        let target = account.sites[1].id
        let page = "https://example.org/story"
        let snapshot = try action.snapshot(
            id: UUID(), siteID: target, postType: .bookmark, title: "Story", targetURL: page,
            commentary: "Comment", tags: ["tag"], attachments: []
        )
        let tokens = InMemoryTokenStore(initial: [account.id: "fixture"])
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let session = MockURLProtocol.makeSession { request, body in
            let attempt = attempts.withLock { $0 += 1; return $0 }
            let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(payload["mp-destination"] as? String == target.uid)
            let props = try #require(payload["properties"] as? [String: Any])
            #expect(props["bookmark-of"] as? [String] == [page])
            #expect(props["post-status"] as? [String] == [action == .serverDraft ? "draft" : "published"])
            if action == .readLater {
                #expect(props["visibility"] as? [String] == ["private"])
                #expect(props["content"] == nil && props["category"] == nil && props["photo"] == nil)
            } else {
                #expect(props["visibility"] == nil)
                #expect(props["category"] as? [String] == ["tag"])
            }
            if attempt == 1 && (action == .readLater || action == .serverDraft) {
                throw URLError(.notConnectedToInternet)
            }
            return (makeHTTPResponse(url: request.url!, statusCode: 201, headers: ["Location": page]), Data())
        }
        let engine = DraftSyncEngine(micropubClient: MicropubClient(session: session), storage: storage,
                                     startMonitoringNetwork: false)
        do {
            let share = ModelContext(try storage.makeModelContainer())
            try LocalDraft.save(snapshot, in: share)
            if action != .offlineQueue {
                #expect(snapshot.syncState == .localDraft)
                do {
                    try await engine.syncDraft(id: snapshot.id, modelContext: share, accounts: [account], tokenStore: tokens)
                } catch let error as URLError {
                    #expect(error.code == .notConnectedToInternet)
                }
            }
        }
        let app = ModelContext(try storage.makeModelContainer())
        if action != .publishNow {
            let draft = try #require(app.fetch(FetchDescriptor<LocalDraft>()).first)
            #expect(draft.syncState == .queued && draft.siteID == target)
            let results = await engine.syncAllQueued(modelContext: app, accounts: [account], tokenStore: tokens)
            #expect(try results[snapshot.id]?.get().absoluteString == page)
        }
        #expect(try app.fetchCount(FetchDescriptor<LocalDraft>()) == 0)
        #expect(attempts.withLock { $0 } == (action == .serverDraft || action == .readLater ? 2 : 1))
    }

    @MainActor
    @Test("ISC-10: after restart a partial upload resumes only on the original Site")
    func interruptedShare() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AppGroupStorage(baseDirectoryURL: root)
        let account = server()
        let target = account.sites[1].id
        let tokens = InMemoryTokenStore(initial: [account.id: "fixture"])
        let id = UUID()
        let files = try ["first.png", "second.png"].map { name in
            let path = try storage.stageData(Data([0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10, 0, 0, 0, 13]),
                                             draftID: id, attachmentID: UUID(), fileExtension: "png")
            return DraftAttachment(kind: .photo, filename: name, contentType: "image/png", localRelativePath: path)
        }
        let snapshot = try ShareAction.offlineQueue.snapshot(
            id: id, siteID: target, postType: .photo, title: "Offline", targetURL: "",
            commentary: "Field notes", tags: [], attachments: files
        )
        let uploads = OSAllocatedUnfairLock(initialState: [String]())
        let session = MockURLProtocol.makeSession { request, body in
            let url = try #require(request.url)
            if url.path == "/media" {
                let form = String(decoding: body, as: UTF8.self)
                #expect(form.contains("name=\"mp-destination\"\r\n\r\n\(target.uid!)\r\n"))
                let name = form.contains("first.png") ? "first" : "second"
                let count = uploads.withLock { $0.append(name); return $0.count }
                if count == 2 { throw URLError(.networkConnectionLost) }
                return (makeHTTPResponse(url: url, statusCode: 201,
                                         headers: ["Location": "https://example.org/\(name).png"]), Data())
            }
            let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(payload["mp-destination"] as? String == target.uid)
            let props = try #require(payload["properties"] as? [String: Any])
            #expect(props["photo"] as? [String] == ["https://example.org/first.png", "https://example.org/second.png"])
            return (makeHTTPResponse(url: url, statusCode: 201, headers: ["Location": "https://example.org/photo"]), Data())
        }
        func engine() -> DraftSyncEngine {
            DraftSyncEngine(micropubClient: MicropubClient(session: session), mediaClient: MediaClient(session: session),
                            storage: storage, startMonitoringNetwork: false)
        }
        do {
            let share = ModelContext(try storage.makeModelContainer())
            try LocalDraft.save(snapshot, in: share)
            await engine().syncAllQueued(modelContext: share, accounts: [account], tokenStore: tokens)
            let draft = try #require(share.fetch(FetchDescriptor<LocalDraft>()).first)
            #expect(draft.syncState == .queued && draft.attachments[0].remoteURL != nil)
            try LocalDraft.save(snapshot, in: share)
            try storage.saveSettings(StoredAppSettings(accounts: [account], selectedAccountID: account.id,
                                                       selectedDestinationUID: garden.uid))
        }
        let app = ModelContext(try storage.makeModelContainer())
        let settings = storage.loadSettings()
        #expect(settings.selectedSiteID != target)
        let results = await engine().syncAllQueued(modelContext: app, accounts: settings.accounts, tokenStore: tokens)
        #expect(try results[id]?.get().absoluteString == "https://example.org/photo")
        #expect(uploads.withLock { $0 } == ["first", "second", "second"])
        #expect(try app.fetchCount(FetchDescriptor<LocalDraft>()) == 0)
    }

    @MainActor
    @Test("ISC-11: revoked access or a new login cannot claim an existing draft")
    func changedLogin() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AppGroupStorage(baseDirectoryURL: root)
        let context = ModelContext(try storage.makeModelContainer())
        let original = server()
        var revoked = original
        revoked.needsReauthorization = true
        var replacement = server()
        replacement.meURL = URL(string: "https://cms.example.com/profiles/other")!
        let tokens = InMemoryTokenStore(initial: [original.id: "old", replacement.id: "new"])
        let session = MockURLProtocol.makeSession { _, _ in
            Issue.record("A lost grant cannot be replaced by a different login")
            throw URLError(.badURL)
        }
        let engine = DraftSyncEngine(micropubClient: MicropubClient(session: session),
                                     storage: storage, startMonitoringNetwork: false)
        for current in [revoked, replacement] {
            let snapshot = DraftSnapshot(accountID: original.id, destinationUID: notes.uid,
                                         content: "Do not redirect", syncState: .queued)
            try LocalDraft.save(snapshot, in: context)
            engine.currentAccounts = { [current] in [current] }
            let results = await engine.syncAllQueued(modelContext: context, accounts: [original], tokenStore: tokens)
            let expected: DraftSyncError = current.id == original.id ? .siteUnavailable : .accountNotFound
            #expect(throws: expected) { try results[snapshot.id]?.get() }
        }
        let drafts = try context.fetch(FetchDescriptor<LocalDraft>())
        #expect(drafts.count == 2 && drafts.allSatisfy { $0.syncState == .failed && $0.siteID == original.sites[1].id })
    }

    @MainActor
    @Test("ISC-10: an explicit change of Site discards cached upload URLs")
    func changeSiteAfterUpload() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let context = ModelContext(try AppGroupStorage(baseDirectoryURL: root).makeModelContainer(inMemory: true))
        let file = DraftAttachment(kind: .photo, filename: "photo.png", contentType: "image/png",
                                   localRelativePath: "photo.png", remoteURL: URL(string: "https://example.org/upload.png"))
        var snapshot = DraftSnapshot(accountID: server().id, destinationUID: notes.uid, attachments: [file], syncState: .failed)
        try LocalDraft.save(snapshot, in: context)
        snapshot.destinationUID = garden.uid
        try LocalDraft.save(snapshot, in: context)
        let draft = try #require(context.fetch(FetchDescriptor<LocalDraft>()).first)
        #expect(draft.attachments.first?.remoteURL == nil)
        #expect(draft.attachments.first?.localRelativePath == file.localRelativePath)
    }

    @MainActor
    @Test("ISC-11: retained draft targets survive restart and cannot redirect to a remaining Site")
    func draftTargets() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AppGroupStorage(baseDirectoryURL: root)
        var connection = server()
        let original = connection.sites[1].id
        do {
            let context = ModelContext(try storage.makeModelContainer())
            for uid in [original.uid, notes.url?.absoluteString, nil] {
                context.insert(LocalDraft(snapshot: DraftSnapshot(
                    accountID: connection.id, destinationUID: uid, title: "Field notes awaiting Site access",
                    content: "Preserve this text", syncState: .queued
                )))
            }
            try context.save()
        }
        let context = ModelContext(try storage.makeModelContainer())
        let drafts = try context.fetch(FetchDescriptor<LocalDraft>())
        #expect(drafts.filter { $0.siteID == original }.count == 1)
        connection.applyConfig(MicropubConfig(destinations: [garden]))
        let session = MockURLProtocol.makeSession { _, _ in
            Issue.record("A draft was sent without a matching Site")
            throw URLError(.badURL)
        }
        let engine = DraftSyncEngine(
            micropubClient: MicropubClient(session: session), storage: storage, startMonitoringNetwork: false
        )
        let results = await engine.syncAllQueued(
            modelContext: context, accounts: [connection], tokenStore: InMemoryTokenStore(initial: [connection.id: "fixture"])
        )
        #expect(results.count == 3)
        #expect(drafts.allSatisfy { $0.syncState == .failed && $0.content == "Preserve this text" })
    }
}
