import Foundation
import SwiftData
import Testing
@testable import MPCMSKit

// Build 13 stored the connection alone. Keep the original entity name for SwiftData migration.
private enum BeforeSitePicker {
    @Model
    final class LocalDraft {
        @Attribute(.unique) var id: UUID
        var accountID: UUID
        var remoteURL: String?
        var postTypeRaw: String
        var title: String
        var summary: String
        var content: String
        var contentFormatRaw: String
        var slug: String
        var bookmarkOf: String
        var inReplyTo: String
        var tagsData: Data
        var targetStatusRaw: String
        var targetVisibilityRaw: String?
        var publishedAt: Date?
        var attachmentsData: Data
        var syncStateRaw: String
        var lastError: String?
        var originalPostData: Data?
        var createdAt: Date
        var updatedAt: Date

        init(id: UUID, accountID: UUID, original: MicropubPost, photo: DraftAttachment) throws {
            self.id = id
            self.accountID = accountID
            remoteURL = original.url.absoluteString
            postTypeRaw = "photo"
            title = "Offline edit"
            summary = ""
            content = "Unsent text"
            contentFormatRaw = "markdown"
            slug = ""
            bookmarkOf = ""
            inReplyTo = ""
            tagsData = Data("[]".utf8)
            targetStatusRaw = "published"
            targetVisibilityRaw = "private"
            attachmentsData = try JSONEncoder().encode([photo])
            syncStateRaw = "queued"
            originalPostData = try JSONEncoder().encode(original)
            createdAt = .now
            updatedAt = .now
        }
    }
}

@MainActor
@Test("ISC-11: migrating an edit without a Site UID keeps its original data and never guesses a Site")
func migrateUnscopedDraft() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = AppGroupStorage(baseDirectoryURL: root)
    let base = URL(string: "https://cms.example.org/")!
    let account = Account(siteName: "Notes", meURL: base, siteURL: nil,
                          micropubEndpoint: base.appending(path: "micropub"), mediaEndpoint: base.appending(path: "media"),
                          tokenEndpoint: base.appending(path: "token"), scopes: ["update", "media"],
                          destinations: [.init(uid: "only", name: "Only Site")], supportedVisibilities: [.private])
    let id = UUID()
    let path = try storage.stageData(Data([42]), draftID: id, attachmentID: UUID(), fileExtension: "png")
    let photo = DraftAttachment(kind: .photo, filename: "photo.png", contentType: "image/png",
                                localRelativePath: path, remoteURL: base.appending(path: "photo.png"))
    let original = MicropubPost(uid: "1", url: base.appending(path: "1"), published: Date(timeIntervalSince1970: 1_800_000_000),
                                status: .published, visibility: .private, content: "Original")
    do {
        let schema = Schema([BeforeSitePicker.LocalDraft.self])
        let config = ModelConfiguration(schema: schema, url: storage.swiftDataStoreURL)
        let context = ModelContext(try ModelContainer(for: schema, configurations: [config]))
        context.insert(try BeforeSitePicker.LocalDraft(id: id, accountID: account.id, original: original, photo: photo))
        try context.save()
    }
    let context = ModelContext(try storage.makeModelContainer())
    let session = MockURLProtocol.makeSession { _, _ in
        Issue.record("A connection without a known Site must not deliver this edit")
        throw URLError(.badURL)
    }
    let engine = DraftSyncEngine(micropubClient: MicropubClient(session: session),
                                 mediaClient: MediaClient(session: session), storage: storage, startMonitoringNetwork: false)
    let results = await engine.syncAllQueued(modelContext: context, accounts: [account],
                                             tokenStore: InMemoryTokenStore(initial: [account.id: "fixture"]))
    #expect(throws: DraftSyncError.siteUnavailable) { try results[id]?.get() }
    let draft = try #require(context.fetch(FetchDescriptor<LocalDraft>()).first)
    #expect(draft.syncState == .failed && draft.destinationUID == nil)
    #expect(draft.content == "Unsent text" && draft.targetVisibility == .private)
    #expect(draft.originalPost == original)
    #expect(draft.attachments == [photo])
    #expect(try Data(contentsOf: storage.safeFileURL(forRelativePath: path)) == Data([42]))
}
