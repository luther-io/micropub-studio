import Foundation
import os
import SwiftData
import Testing
@testable import MPCMSKit

@Suite("Draft Sync Engine")
@MainActor
struct DraftSyncEngineTests {
    @Test("A legacy Read Later conversion cannot delete the bookmark URL on retry", arguments: [PostType.article, .photo])
    func convertedBookmarkRetry(type: PostType) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AppGroupStorage(baseDirectoryURL: root)
        let context = ModelContext(try storage.makeModelContainer(inMemory: true))
        let base = URL(string: "https://cms.example.org/")!
        let account = Account(siteName: "Notes", meURL: base, siteURL: nil,
                              micropubEndpoint: base.appending(path: "micropub"),
                              tokenEndpoint: base.appending(path: "token"), scopes: ["update"],
                              supportedVisibilities: [.private])
        let original = MicropubPost(uid: "1", url: base.appending(path: "1"), published: .now,
                                    visibility: .private, bookmarkOf: base.appending(path: "page"))
        let snapshot = DraftSnapshot(accountID: account.id, remoteURL: original.url.absoluteString,
                                     postType: type, title: "My edits", targetVisibility: .private,
                                     syncState: .queued, originalPost: original)
        try LocalDraft.save(snapshot, in: context)
        let session = MockURLProtocol.makeSession { _, _ in
            Issue.record("Attempted to send a converted bookmark")
            throw URLError(.badURL)
        }
        let engine = DraftSyncEngine(micropubClient: MicropubClient(session: session),
                                     storage: storage, startMonitoringNetwork: false)
        await engine.syncAllQueued(modelContext: context, accounts: [account],
                                   tokenStore: InMemoryTokenStore(initial: [account.id: "fixture"]))
        let saved = try #require(context.fetch(FetchDescriptor<LocalDraft>()).first?.toSnapshot())
        #expect(saved.syncState == .failed)
        #expect(saved.lastError?.contains("Open in Composer") == true)
        #expect(saved.title == snapshot.title)
        #expect(saved.originalPost?.bookmarkOf == original.bookmarkOf)

        let restored = saved.forEditing
        #expect(restored.postType == .bookmark)
        #expect(restored.bookmarkOf == original.bookmarkOf?.absoluteString)
        #expect(restored.targetVisibility == .private)
        #expect(restored.title == snapshot.title)
        #expect(restored.siteID == snapshot.siteID)
        #expect(restored.editRecoveryMessage == nil)
        let payload = try restored.toPostDraftInput().buildUpdatePayload(url: original.url, original: original)
        let update = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        #expect(update["delete"] == nil)
        #expect((update["replace"] as? [String: [String]]) == ["name": ["My edits"]])
    }

    @Test("Opening a local draft defaults to saving locally without changing explicit queue requests")
    func localDraftAction() {
        var draft = DraftSnapshot(accountID: UUID(), postType: .article, content: "I am a draft.")
        #expect(draft.primaryAction == .saveLocal)
        #expect(draft.primaryAction.targetStatus == .draft)
        draft.syncState = .queued
        #expect(draft.primaryAction == .submit(.published))
        draft.targetStatus = .draft
        #expect(draft.primaryAction == .submit(.draft))
        draft.syncState = .failed
        #expect(draft.primaryAction == .submit(.draft))
    }

    @Test("Reopening an autosaved server edit preserves draft status and warns before implicit type changes")
    func serverDraftEdit() {
        let url = URL(string: "https://example.org/post")!
        let original = MicropubPost(uid: "1", url: url, published: .now, status: .draft, title: "Title")
        var edit = DraftSnapshot(accountID: UUID(), remoteURL: url.absoluteString, postType: .article,
                                 title: "Edited", content: "Body", originalPost: original)
        #expect(edit.primaryAction == .submit(.draft))
        #expect(edit.editRecoveryMessage == nil)
        edit.title = ""
        #expect(edit.editRecoveryMessage != nil)
        edit.title = "Edited"
        edit.attachments = [.init(kind: .photo, filename: "photo.png", contentType: "image/png")]
        #expect(edit.editRecoveryMessage != nil)
        edit.remoteURL = nil
        edit.originalPost = nil
        #expect(edit.editRecoveryMessage == nil)
    }

    @Test("Recovering a queued or failed type conversion preserves the requested status",
          arguments: [DraftSyncState.queued, .failed], [PostStatus.published, .draft])
    func recoverDeliveryIntent(state: DraftSyncState, requested: PostStatus) {
        let url = URL(string: "https://example.org/post")!
        let original = MicropubPost(uid: "1", url: url, published: .now,
                                    status: requested == .draft ? .published : .draft,
                                    bookmarkOf: url.appending(path: "page"))
        let edit = DraftSnapshot(accountID: UUID(), remoteURL: url.absoluteString, postType: .article,
                                 targetStatus: requested, syncState: state, originalPost: original)
        #expect(edit.forEditing.postType == .bookmark)
        #expect(edit.forEditing.targetStatus == requested)
        #expect(edit.forEditing.primaryAction == .submit(requested))

        // An older autosave could carry the global default without an explicit delivery request.
        var autosave = edit
        autosave.syncState = .localDraft
        #expect(autosave.forEditing.primaryAction == .submit(original.status))
    }

    @Test("Private bookmark edits keep their visibility and URL, including a deliberately edited URL")
    func privateBookmarkEdit() {
        let base = URL(string: "https://example.org/")!
        let original = MicropubPost(uid: "1", url: base.appending(path: "1"), published: .now,
                                    visibility: .private, bookmarkOf: base.appending(path: "page"))
        var edit = DraftSnapshot(accountID: UUID(), remoteURL: original.url.absoluteString,
                                 postType: .bookmark, bookmarkOf: "https://example.org/new",
                                 targetVisibility: .public, originalPost: original)
        #expect(edit.editRecoveryMessage != nil)
        #expect(edit.forEditing.targetVisibility == .private)
        #expect(edit.forEditing.bookmarkOf == edit.bookmarkOf)
        edit.targetVisibility = .private
        #expect(edit.editRecoveryMessage == nil)
        #expect(edit.primaryAction == .submit(.published))
        edit.bookmarkOf = ""
        #expect(edit.editRecoveryMessage != nil)
    }

    @Test("An active share stays locked; interruption leaves a local draft for manual review")
    func interruptedSync() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AppGroupStorage(baseDirectoryURL: root)
        let context = ModelContext(try storage.makeModelContainer())
        let snapshot = DraftSnapshot(accountID: UUID(), destinationUID: "notes", content: "Recover me", syncState: .syncing)
        let draft = LocalDraft(snapshot: snapshot)
        context.insert(draft)
        try context.save()
        let engine = DraftSyncEngine(storage: storage, startMonitoringNetwork: false)
        let activeShare = try storage.lockDraft(snapshot.id)
        try engine.recoverInterruptedDrafts(in: context)
        #expect(draft.syncState == .syncing)
        try activeShare.close()
        try engine.recoverInterruptedDrafts(in: context)
        #expect(draft.syncState == .localDraft)
        #expect(draft.lastError != nil)
        #expect(draft.content == snapshot.content && draft.siteID == snapshot.siteID)
    }

    @Test("Starting Studio during a share preserves staged media until the extension saves its draft")
    func pendingShare() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AppGroupStorage(baseDirectoryURL: root)
        let path = try storage.stageData(Data([42]), draftID: UUID(), attachmentID: UUID(), fileExtension: "png")
        let file = try storage.safeFileURL(forRelativePath: path)
        storage.garbageCollectOrphanedMedia(activeDraftIDs: [])
        #expect(FileManager.default.fileExists(atPath: file.path))
        try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: file.deletingLastPathComponent().path)
        storage.garbageCollectOrphanedMedia(activeDraftIDs: [])
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("ISC-11: lost write access stops before uploading, keeping the original edit and media")
    func unavailableEdit() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AppGroupStorage(baseDirectoryURL: root)
        let base = URL(string: "https://cms.example.org/")!
        let account = Account(siteName: "Notes", meURL: base, siteURL: nil,
                              micropubEndpoint: base.appending(path: "micropub"), mediaEndpoint: base.appending(path: "media"),
                              tokenEndpoint: base.appending(path: "token"), scopes: ["create", "media"],
                              destinations: [.init(uid: "notes", name: "Notes")])
        let original = MicropubPost(uid: "1", url: base.appending(path: "1"), published: Date(timeIntervalSince1970: 1_800_000_000),
                                    status: .published, content: "Original")
        let id = UUID()
        let path = try storage.stageData(Data([0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10, 0, 0, 0, 13]),
                                         draftID: id, attachmentID: UUID(), fileExtension: "png")
        let snapshot = DraftSnapshot(id: id, accountID: account.id, destinationUID: "notes", remoteURL: original.url.absoluteString,
                                     content: "Edited", attachments: [.init(kind: .photo, filename: "notes.png",
                                     contentType: "image/png", localRelativePath: path)], syncState: .queued, originalPost: original)
        let context = ModelContext(try storage.makeModelContainer())
        context.insert(LocalDraft(snapshot: snapshot))
        try context.save()
        let session = MockURLProtocol.makeSession { _, _ in
            Issue.record("Sent a request after update access was revoked")
            throw URLError(.badURL)
        }
        let engine = DraftSyncEngine(micropubClient: MicropubClient(session: session), mediaClient: MediaClient(session: session),
                                     storage: storage, startMonitoringNetwork: false)
        await engine.syncAllQueued(modelContext: context, accounts: [account],
                                   tokenStore: InMemoryTokenStore(initial: [account.id: "fixture"]))
        let saved = try #require(context.fetch(FetchDescriptor<LocalDraft>()).first)
        #expect(saved.syncState == .failed)
        #expect(saved.content == snapshot.content)
        #expect(saved.originalPost == original)
        #expect(saved.attachments == snapshot.attachments)
        #expect(try storage.safeFileURL(forRelativePath: path).checkResourceIsReachable())
    }

    @Test("Persists uploaded attachment URL across mid-sync failure so retries never duplicate uploads")
    func idempotentRetryAfterFailure() async throws {
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("mpcms-sync-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let storage = AppGroupStorage(baseDirectoryURL: tempBase)
        let container = try storage.makeModelContainer(inMemory: true)
        let context = ModelContext(container)

        let account = Account(
            siteName: "Garden",
            meURL: URL(string: "https://cms.example.com/sites/garden/")!,
            siteURL: URL(string: "https://garden.example.com")!,
            micropubEndpoint: URL(string: "https://cms.example.com/micropub")!,
            mediaEndpoint: URL(string: "https://cms.example.com/media")!,
            tokenEndpoint: URL(string: "https://cms.example.com/token")!,
            scopes: ["create", "update", "media", "read", "draft"]
        )
        let tokenStore = InMemoryTokenStore(initial: [account.id: "mp_tok"])

        let draftID = UUID()
        let attID = UUID()
        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        let relPath = try storage.stageData(pngHeader, draftID: draftID, attachmentID: attID, fileExtension: "png")

        let snapshot = DraftSnapshot(
            id: draftID,
            accountID: account.id,
            postType: .photo,
            content: "Offline sunset photo",
            targetStatus: .published,
            attachments: [
                DraftAttachment(
                    id: attID,
                    kind: .photo,
                    filename: "sunset.png",
                    contentType: "image/png",
                    localRelativePath: relPath,
                    remoteURL: nil,
                    altText: "Golden sky"
                ),
            ],
            syncState: .queued
        )
        context.insert(LocalDraft(snapshot: snapshot))
        try context.save()

        let counters = OSAllocatedUnfairLock(initialState: (mediaUploads: 0, micropubCreates: 0))

        let session = MockURLProtocol.makeSession { request, body in
            let url = request.url!
            if url.path == "/media" {
                counters.withLock { $0.mediaUploads += 1 }
                return (
                    makeHTTPResponse(
                        url: url,
                        statusCode: 201,
                        headers: ["Location": "https://media.example.com/uploaded-1.webp"]
                    ),
                    Data(#"{"url":"https://media.example.com/uploaded-1.webp"}"#.utf8)
                )
            }
            if url.path == "/micropub" {
                let attempt = counters.withLock { c -> Int in
                    c.micropubCreates += 1
                    return c.micropubCreates
                }
                if attempt == 1 {
                    // Simulate server failure after media already uploaded.
                    return (makeHTTPResponse(url: url, statusCode: 500), Data(#"{"error":"server_error"}"#.utf8))
                }
                let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
                let props = json["properties"] as? [String: Any]
                let photos = props?["photo"] as? [[String: String]]
                #expect(photos?.first?["value"] == "https://media.example.com/uploaded-1.webp")
                #expect(photos?.first?["alt"] == "Golden sky")
                return (
                    makeHTTPResponse(
                        url: url,
                        statusCode: 201,
                        headers: ["Location": "https://garden.example.com/photos/offline-sunset/"]
                    ),
                    Data(#"{"url":"https://garden.example.com/photos/offline-sunset/"}"#.utf8)
                )
            }
            return (makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let engine = DraftSyncEngine(
            micropubClient: MicropubClient(session: session),
            mediaClient: MediaClient(session: session),
            storage: storage,
            startMonitoringNetwork: false
        )

        // First attempt: media uploads, micropub returns 500 -> draft marked .failed with remoteURL saved!
        await #expect(throws: MicropubError.self) {
            _ = try await engine.syncDraft(
                id: draftID,
                modelContext: context,
                accounts: [account],
                tokenStore: tokenStore
            )
        }

        let afterFirst = try context.fetch(FetchDescriptor<LocalDraft>())
        #expect(afterFirst.count == 1)
        #expect(afterFirst.first?.syncState == .failed)
        #expect(afterFirst.first?.attachments.first?.remoteURL?.absoluteString == "https://media.example.com/uploaded-1.webp")

        // Second attempt: media MUST NOT upload again; micropub succeeds and removes draft + cleans up staged file.
        let publishedURL = try await engine.syncDraft(
            id: draftID,
            modelContext: context,
            accounts: [account],
            tokenStore: tokenStore
        )
        #expect(publishedURL.absoluteString == "https://garden.example.com/photos/offline-sunset/")

        let finalCounts = counters.withLock { $0 }
        #expect(finalCounts.mediaUploads == 1)
        #expect(finalCounts.micropubCreates == 2)

        let remaining = try context.fetch(FetchDescriptor<LocalDraft>())
        #expect(remaining.isEmpty)
        let stagedURL = try storage.safeFileURL(forRelativePath: relPath)
        #expect(!FileManager.default.fileExists(atPath: stagedURL.path))
    }

    @Test("Rejects path traversal in AppGroupStorage.safeFileURL")
    func rejectsPathTraversal() throws {
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("mpcms-traversal-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let storage = AppGroupStorage(baseDirectoryURL: tempBase)
        #expect(throws: DraftSyncError.self) {
            _ = try storage.safeFileURL(forRelativePath: "../settings.json")
        }
        #expect(throws: DraftSyncError.self) {
            _ = try storage.safeFileURL(forRelativePath: "/etc/passwd")
        }
    }

    @Test("Uses persisted originalPost baseline to emit delete keys during offline update without fetchPost")
    func offlineUpdateUsesPersistedBaseline() async throws {
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("mpcms-baseline-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let storage = AppGroupStorage(baseDirectoryURL: tempBase)
        let container = try storage.makeModelContainer(inMemory: true)
        let context = ModelContext(container)

        let account = Account(
            siteName: "Garden",
            meURL: URL(string: "https://cms.example.com/sites/garden/")!,
            siteURL: URL(string: "https://garden.example.com")!,
            micropubEndpoint: URL(string: "https://cms.example.com/micropub")!,
            tokenEndpoint: URL(string: "https://cms.example.com/token")!,
            scopes: ["update"]
        )
        let tokenStore = InMemoryTokenStore(initial: [account.id: "mp_update_only"])
        let postURL = URL(string: "https://garden.example.com/articles/hello/")!
        let original = MicropubPost(
            uid: "1",
            url: postURL,
            published: Date(),
            status: .published,
            slug: "hello",
            title: "Original",
            summary: "Old summary to clear",
            content: "Original body"
        )

        let draftID = UUID()
        let snapshot = DraftSnapshot(
            id: draftID,
            accountID: account.id,
            remoteURL: postURL.absoluteString,
            postType: .article,
            title: "Edited Title",
            summary: "",
            content: "Original body",
            targetStatus: .published,
            syncState: .queued,
            originalPost: original
        )
        context.insert(LocalDraft(snapshot: snapshot))
        try context.save()

        let session = MockURLProtocol.makeSession { request, body in
            // If GET q=source were called, fail 403 because token is update-only.
            if request.httpMethod == "GET" {
                return (makeHTTPResponse(url: request.url!, statusCode: 403), Data())
            }
            let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            #expect((json["action"] as? String) == "update")
            let deleted = json["delete"] as? [String]
            #expect(deleted?.contains("summary") == true)
            let replace = json["replace"] as? [String: Any]
            #expect((replace?["name"] as? [String]) == ["Edited Title"])
            return (makeHTTPResponse(url: request.url!, statusCode: 200), Data(#"{"url":"https://garden.example.com/articles/hello/"}"#.utf8))
        }

        let engine = DraftSyncEngine(
            micropubClient: MicropubClient(session: session),
            mediaClient: MediaClient(session: session),
            storage: storage,
            startMonitoringNetwork: false
        )
        let resultURL = try await engine.syncDraft(
            id: draftID,
            modelContext: context,
            accounts: [account],
            tokenStore: tokenStore
        )
        #expect(resultURL == postURL)
    }

    @Test("AppGroupStorage.isDirectoryWritable detects writable vs read-only directories")
    func directoryWritableProbe() throws {
        let fm = FileManager.default
        let tempBase = fm.temporaryDirectory
            .appendingPathComponent("mpcms-writable-test-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempBase.path)
            try? fm.removeItem(at: tempBase)
        }

        #expect(AppGroupStorage.isDirectoryWritable(tempBase))

        let readOnlyDir = tempBase.appendingPathComponent("readonly", isDirectory: true)
        try fm.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnlyDir.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnlyDir.path)
        }

        #expect(!AppGroupStorage.isDirectoryWritable(readOnlyDir))
    }

    @Test("StoredAppSettings decodes legacy JSON with sensible defaults and round-trips new preferences")
    func storedSettingsBackwardCompatibility() throws {
        let legacyJSON = """
        {
          "accounts": [],
          "defaultPostStatus": "published",
          "autoSyncEnabled": true
        }
        """
        let decodedLegacy = try JSONDecoder().decode(StoredAppSettings.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.defaultPostType == .note)
        #expect(decodedLegacy.defaultEditorLayout == .split)
        #expect(decodedLegacy.includeGPSLocation == true)
        #expect(decodedLegacy.allowLocalhostTesting == false)

        var custom = StoredAppSettings()
        custom.defaultPostType = .article
        custom.defaultEditorLayout = .full
        custom.allowLocalhostTesting = true
        let encoded = try JSONEncoder().encode(custom)
        let roundTripped = try JSONDecoder().decode(StoredAppSettings.self, from: encoded)
        #expect(roundTripped.defaultPostType == .article)
        #expect(roundTripped.defaultEditorLayout == .full)
        #expect(roundTripped.allowLocalhostTesting == true)

        // Legacy layout preference strings map cleanly to .split / .full
        let writeLayout = try JSONDecoder().decode(EditorLayoutPreference.self, from: Data(#""write""#.utf8))
        let previewLayout = try JSONDecoder().decode(EditorLayoutPreference.self, from: Data(#""preview""#.utf8))
        let splitLayout = try JSONDecoder().decode(EditorLayoutPreference.self, from: Data(#""split""#.utf8))
        #expect(writeLayout == .full)
        #expect(previewLayout == .split)
        #expect(splitLayout == .split)
    }

    @Test("KeychainTokenStore.validatedAccessGroup ignores empty, unexpanded, or teamless values")
    func validatesSharedKeychainAccessGroup() {
        #expect(KeychainTokenStore.validatedAccessGroup("") == nil)
        #expect(KeychainTokenStore.validatedAccessGroup("   ") == nil)
        #expect(KeychainTokenStore.validatedAccessGroup("$(DEVELOPMENT_TEAM).io.luther.mpcms-studio.shared") == nil)
        #expect(KeychainTokenStore.validatedAccessGroup(".io.luther.mpcms-studio.shared") == nil)
        #expect(KeychainTokenStore.validatedAccessGroup("nodotprefix") == nil)
        #expect(
            KeychainTokenStore.validatedAccessGroup("A1B2C3D4E5.io.luther.mpcms-studio.shared")
                == "A1B2C3D4E5.io.luther.mpcms-studio.shared"
        )
    }
}
