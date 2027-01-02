import Foundation
import SwiftData

public struct DraftAttachment: Codable, Equatable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case photo
        case video
    }

    public let id: UUID
    public var kind: Kind
    public var filename: String
    public var contentType: String
    /// Relative path inside the shared `DraftMedia` directory (e.g. `<draftID>/<attachmentID>.jpg`).
    public var localRelativePath: String?
    public var remoteURL: URL?
    public var altText: String

    public init(
        id: UUID = UUID(),
        kind: Kind,
        filename: String,
        contentType: String,
        localRelativePath: String? = nil,
        remoteURL: URL? = nil,
        altText: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.filename = filename
        self.contentType = contentType
        self.localRelativePath = localRelativePath
        self.remoteURL = remoteURL
        self.altText = altText
    }
}

public enum DraftSyncState: String, Codable, Sendable, CaseIterable {
    case localDraft
    case queued
    case syncing
    case failed

    public var displayName: String {
        switch self {
        case .localDraft: "Local Draft"
        case .queued: "Queued to Sync"
        case .syncing: "Syncing…"
        case .failed: "Sync Failed"
        }
    }
}

public enum ShareAction: String, CaseIterable, Identifiable, Sendable {
    case readLater = "Read Later (Private)"
    case publishNow = "Publish Now"
    case serverDraft = "Server Draft"
    case offlineQueue = "Queue Offline"

    public var id: String { rawValue }

    public func snapshot(
        id: UUID, siteID: SiteID, postType: PostType, title: String, targetURL: String,
        commentary: String, tags: [String], attachments: [DraftAttachment]
    ) throws -> DraftSnapshot {
        let target = targetURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if postType == .bookmark || postType == .reply || self == .readLater {
            guard let url = URL(string: target), SecureRedirectPolicy.isHTTPOrHTTPS(url) else {
                throw MicropubError.badRequest("Enter a valid http:// or https:// URL.")
            }
        }
        if self == .readLater {
            return DraftSnapshot(id: id, accountID: siteID.accountID, destinationUID: siteID.uid,
                                 postType: .bookmark, title: title, bookmarkOf: target, targetVisibility: .private)
        }
        // Only hand off to auto-sync on an explicit queue or after a transient failure.
        return DraftSnapshot(
            id: id, accountID: siteID.accountID, destinationUID: siteID.uid, postType: postType,
            title: title, content: commentary, bookmarkOf: postType == .bookmark ? target : "",
            inReplyTo: postType == .reply ? target : "", tags: tags,
            targetStatus: self == .serverDraft ? .draft : .published, attachments: attachments,
            syncState: self == .offlineQueue ? .queued : .localDraft
        )
    }
}

public enum ComposerAction: Codable, Hashable, Sendable {
    case saveLocal
    case submit(PostStatus)

    public var targetStatus: PostStatus {
        switch self {
        case .saveLocal: .draft
        case .submit(let status): status
        }
    }
}

public extension MicropubPost {
    var isReadLaterBookmark: Bool {
        type == .bookmark && visibility == .private && status == .published
    }
}

public struct DraftSnapshot: Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var accountID: UUID
    public var destinationUID: String?
    public var siteID: SiteID { SiteID(accountID: accountID, uid: destinationUID) }
    public var remoteURL: String?
    public var postType: PostType
    public var title: String
    public var summary: String
    public var content: String
    public var contentFormat: ContentFormat
    public var slug: String
    public var bookmarkOf: String
    public var inReplyTo: String
    public var tags: [String]
    public var targetStatus: PostStatus
    public var targetVisibility: PostVisibility?
    public var publishedAt: Date?
    public var attachments: [DraftAttachment]
    public var syncState: DraftSyncState
    public var lastError: String?
    public var originalPost: MicropubPost?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        accountID: UUID,
        destinationUID: String? = nil,
        remoteURL: String? = nil,
        postType: PostType = .note,
        title: String = "",
        summary: String = "",
        content: String = "",
        contentFormat: ContentFormat = .markdown,
        slug: String = "",
        bookmarkOf: String = "",
        inReplyTo: String = "",
        tags: [String] = [],
        targetStatus: PostStatus = .published,
        targetVisibility: PostVisibility? = nil,
        publishedAt: Date? = nil,
        attachments: [DraftAttachment] = [],
        syncState: DraftSyncState = .localDraft,
        lastError: String? = nil,
        originalPost: MicropubPost? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.accountID = accountID
        self.destinationUID = destinationUID
        self.remoteURL = remoteURL
        self.postType = postType
        self.title = title
        self.summary = summary
        self.content = content
        self.contentFormat = contentFormat
        self.slug = slug
        self.bookmarkOf = bookmarkOf
        self.inReplyTo = inReplyTo
        self.tags = tags
        self.targetStatus = targetStatus
        self.targetVisibility = targetVisibility
        self.publishedAt = publishedAt
        self.attachments = attachments
        self.syncState = syncState
        self.lastError = lastError
        self.originalPost = originalPost
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var primaryAction: ComposerAction {
        if syncState == .localDraft {
            if remoteURL == nil { return .saveLocal }
            if let originalPost { return .submit(originalPost.status) }
        }
        return .submit(targetStatus)
    }

    public var editRecoveryMessage: String? {
        editValidationMessage.map { "\($0) Choose Open in Composer to review the edit." }
    }

    public var editValidationMessage: String? {
        guard remoteURL != nil, let originalPost else { return nil }
        if postType != originalPost.type {
            return "This edit changed the post type. The original type is \(originalPost.type.displayName)."
        }
        if originalPost.isReadLaterBookmark, targetVisibility != .private || targetStatus != .published {
            return "Read Later bookmarks stay private."
        }
        // The server infers the type from the properties, including pending uploads.
        switch postType {
        case .bookmark where toPostDraftInput().bookmarkOf == nil:
            return "Enter a valid bookmark URL."
        case .reply where toPostDraftInput().inReplyTo == nil:
            return "Enter a valid reply URL."
        case .article where title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            return "Keep a title on this article."
        case .note where !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            return "Remove the title to keep this post a note."
        case .article, .note:
            if !attachments.isEmpty { return "Remove the attachments or create a separate media post." }
        case .photo:
            if attachments.contains(where: { $0.kind == .video }) { return "Remove the video to keep this a photo post." }
            if attachments.isEmpty { return "Keep at least one photo on this post." }
        case .video where !attachments.contains(where: { $0.kind == .video }):
            return "Keep at least one video on this post."
        default:
            break
        }
        return nil
    }

    /// Older composers allowed changing type on an update and dropped the original link.
    public var forEditing: Self {
        guard remoteURL != nil, let originalPost else { return self }
        var edit = self
        if postType != originalPost.type {
            edit.postType = originalPost.type
            edit.targetStatus = originalPost.status
            if edit.bookmarkOf.isEmpty { edit.bookmarkOf = originalPost.bookmarkOf?.absoluteString ?? "" }
            if edit.inReplyTo.isEmpty { edit.inReplyTo = originalPost.inReplyTo?.absoluteString ?? "" }
        }
        if originalPost.isReadLaterBookmark {
            edit.targetVisibility = .private
            edit.targetStatus = .published
        }
        return edit
    }

    public var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        let c = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !c.isEmpty {
            let line = c.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? c
            return line.count > 72 ? String(line.prefix(72)) + "…" : line
        }
        if !bookmarkOf.isEmpty { return bookmarkOf }
        if !inReplyTo.isEmpty { return "Reply to \(inReplyTo)" }
        if !attachments.isEmpty {
            return "\(attachments.count) \(postType == .video ? "Video" : "Photo") attachment\(attachments.count == 1 ? "" : "s")"
        }
        return "Untitled \(postType.displayName)"
    }

    public func toPostDraftInput() -> PostDraftInput {
        let photoRefs = attachments
            .filter { $0.kind == .photo }
            .compactMap { att -> MediaReference? in
                guard let url = att.remoteURL else { return nil }
                return MediaReference(value: url, alt: att.altText)
            }
        let videoRefs = attachments
            .filter { $0.kind == .video }
            .compactMap { att -> MediaReference? in
                guard let url = att.remoteURL else { return nil }
                return MediaReference(value: url, alt: att.altText)
            }
        let safeBookmark = URL(string: bookmarkOf.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { SecureRedirectPolicy.isHTTPOrHTTPS($0) ? $0 : nil }
        let safeReply = URL(string: inReplyTo.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { SecureRedirectPolicy.isHTTPOrHTTPS($0) ? $0 : nil }
        return PostDraftInput(
            title: title,
            summary: summary,
            content: content,
            contentFormat: contentFormat,
            slug: remoteURL == nil ? slug : nil,
            status: targetStatus,
            visibility: targetVisibility,
            publishedAt: publishedAt,
            photos: photoRefs,
            videos: videoRefs,
            bookmarkOf: postType == .bookmark ? safeBookmark : nil,
            inReplyTo: postType == .reply ? safeReply : nil,
            tags: tags
        )
    }
}

@Model
public final class LocalDraft {
    @Attribute(.unique) public var id: UUID
    public var accountID: UUID
    public var destinationUID: String?
    public var siteID: SiteID { SiteID(accountID: accountID, uid: destinationUID) }
    public var remoteURL: String?
    public var postTypeRaw: String
    public var title: String
    public var summary: String
    public var content: String
    public var contentFormatRaw: String
    public var slug: String
    public var bookmarkOf: String
    public var inReplyTo: String
    public var tagsData: Data
    public var targetStatusRaw: String
    public var targetVisibilityRaw: String?
    public var publishedAt: Date?
    public var attachmentsData: Data
    public var syncStateRaw: String
    public var lastError: String?
    public var originalPostData: Data?
    public var createdAt: Date
    public var updatedAt: Date

    public init(snapshot: DraftSnapshot) {
        self.id = snapshot.id
        self.accountID = snapshot.accountID
        self.destinationUID = snapshot.destinationUID
        self.remoteURL = snapshot.remoteURL
        self.postTypeRaw = snapshot.postType.rawValue
        self.title = snapshot.title
        self.summary = snapshot.summary
        self.content = snapshot.content
        self.contentFormatRaw = snapshot.contentFormat.rawValue
        self.slug = snapshot.slug
        self.bookmarkOf = snapshot.bookmarkOf
        self.inReplyTo = snapshot.inReplyTo
        self.tagsData = (try? JSONEncoder().encode(snapshot.tags)) ?? Data()
        self.targetStatusRaw = snapshot.targetStatus.rawValue
        self.targetVisibilityRaw = snapshot.targetVisibility?.rawValue
        self.publishedAt = snapshot.publishedAt
        self.attachmentsData = (try? JSONEncoder().encode(snapshot.attachments)) ?? Data()
        self.syncStateRaw = snapshot.syncState.rawValue
        self.lastError = snapshot.lastError
        self.originalPostData = snapshot.originalPost.flatMap { try? JSONEncoder().encode($0) }
        self.createdAt = snapshot.createdAt
        self.updatedAt = snapshot.updatedAt
    }

    public var postType: PostType {
        get { PostType(rawValue: postTypeRaw) ?? .note }
        set { postTypeRaw = newValue.rawValue }
    }

    public var contentFormat: ContentFormat {
        get { ContentFormat(rawValue: contentFormatRaw) ?? .markdown }
        set { contentFormatRaw = newValue.rawValue }
    }

    public var targetStatus: PostStatus {
        get { PostStatus(rawValue: targetStatusRaw) ?? .published }
        set { targetStatusRaw = newValue.rawValue }
    }

    public var targetVisibility: PostVisibility? {
        get { targetVisibilityRaw.flatMap(PostVisibility.init(rawValue:)) }
        set { targetVisibilityRaw = newValue?.rawValue }
    }

    public var syncState: DraftSyncState {
        get { DraftSyncState(rawValue: syncStateRaw) ?? .localDraft }
        set { syncStateRaw = newValue.rawValue }
    }

    public var tags: [String] {
        get { (try? JSONDecoder().decode([String].self, from: tagsData)) ?? [] }
        set { tagsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    public var attachments: [DraftAttachment] {
        get { (try? JSONDecoder().decode([DraftAttachment].self, from: attachmentsData)) ?? [] }
        set { attachmentsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    public var originalPost: MicropubPost? {
        get { originalPostData.flatMap { try? JSONDecoder().decode(MicropubPost.self, from: $0) } }
        set { originalPostData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    public func toSnapshot() -> DraftSnapshot {
        DraftSnapshot(
            id: id,
            accountID: accountID,
            destinationUID: destinationUID,
            remoteURL: remoteURL,
            postType: postType,
            title: title,
            summary: summary,
            content: content,
            contentFormat: contentFormat,
            slug: slug,
            bookmarkOf: bookmarkOf,
            inReplyTo: inReplyTo,
            tags: tags,
            targetStatus: targetStatus,
            targetVisibility: targetVisibility,
            publishedAt: publishedAt,
            attachments: attachments,
            syncState: syncState,
            lastError: lastError,
            originalPost: originalPost,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    @MainActor
    public static func save(_ snapshot: DraftSnapshot, in context: ModelContext) throws {
        let id = snapshot.id
        let descriptor = FetchDescriptor<LocalDraft>(predicate: #Predicate { $0.id == id })
        if let existing = try context.fetch(descriptor).first {
            guard existing.syncState != .syncing else { throw MicropubError.conflict("This draft is already syncing.") }
            try existing.apply(snapshot: snapshot)
        } else {
            context.insert(LocalDraft(snapshot: snapshot))
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    private func apply(snapshot: DraftSnapshot) throws {
        let sameSite = snapshot.siteID == siteID
        if !sameSite && (remoteURL != nil || snapshot.attachments.contains { $0.localRelativePath == nil }) {
            throw DraftSyncError.siteUnavailable
        }
        let previous = attachments
        let merged = snapshot.attachments.map { item in
            guard let path = item.localRelativePath else { return item }
            var updated = item
            // The editor may still hold the pre-upload version after a partial failure.
            updated.remoteURL = sameSite ? previous.first {
                $0.id == item.id && $0.localRelativePath == path
            }?.remoteURL : nil
            return updated
        }
        self.accountID = snapshot.accountID
        self.destinationUID = snapshot.destinationUID
        self.remoteURL = snapshot.remoteURL
        self.postTypeRaw = snapshot.postType.rawValue
        self.title = snapshot.title
        self.summary = snapshot.summary
        self.content = snapshot.content
        self.contentFormatRaw = snapshot.contentFormat.rawValue
        self.slug = snapshot.slug
        self.bookmarkOf = snapshot.bookmarkOf
        self.inReplyTo = snapshot.inReplyTo
        self.tags = snapshot.tags
        self.targetStatusRaw = snapshot.targetStatus.rawValue
        self.targetVisibilityRaw = snapshot.targetVisibility?.rawValue
        self.publishedAt = snapshot.publishedAt
        self.attachments = merged
        self.syncStateRaw = snapshot.syncState.rawValue
        self.lastError = snapshot.lastError
        self.originalPost = snapshot.originalPost
        self.updatedAt = snapshot.updatedAt
    }
}
