import Foundation

public enum PostType: String, CaseIterable, Codable, Sendable, Identifiable {
    case article
    case note
    case photo
    case video
    case bookmark
    case reply

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .article: "Article"
        case .note: "Note"
        case .photo: "Photo"
        case .video: "Video"
        case .bookmark: "Bookmark"
        case .reply: "Reply"
        }
    }

    public var systemImage: String {
        switch self {
        case .article: "doc.richtext"
        case .note: "text.bubble"
        case .photo: "photo"
        case .video: "video"
        case .bookmark: "bookmark"
        case .reply: "arrowshape.turn.up.left"
        }
    }
}

public enum PostStatus: String, CaseIterable, Codable, Sendable, Identifiable {
    case published
    case draft

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .published: "Published"
        case .draft: "Draft"
        }
    }
}

public enum PostVisibility: String, CaseIterable, Codable, Sendable, Hashable, Identifiable {
    case `public`
    case unlisted
    case `private`

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .public: "Public"
        case .unlisted: "Unlisted"
        case .private: "Private"
        }
    }

    public var systemImage: String {
        switch self {
        case .public: "globe"
        case .unlisted: "link"
        case .private: "lock.fill"
        }
    }
}

/// Pure visibility resolution and safety validation for Composer drafts and posts.
/// Preserves non-public visibility (such as `.private`) when a draft is reopened on a site
/// that no longer advertises it, and blocks publishing until the owner explicitly changes it
/// or the server advertises support again.
public enum ComposerVisibilityPolicy: Sendable {
    public static func availableVisibilities(
        supportedVisibilities: [PostVisibility],
        currentVisibility: PostVisibility,
        originalVisibility: PostVisibility?
    ) -> [PostVisibility] {
        var list = supportedVisibilities
        if let existing = originalVisibility, !list.contains(existing) {
            if existing != .public && !list.contains(.public) {
                list.insert(.public, at: 0)
            }
            list.append(existing)
        }
        if currentVisibility != .public, !list.contains(currentVisibility) {
            if !list.contains(.public) {
                list.insert(.public, at: 0)
            }
            list.append(currentVisibility)
        }
        return list
    }

    public static func effectiveTargetVisibility(
        currentVisibility: PostVisibility,
        originalVisibility: PostVisibility?,
        isEditingExistingPost: Bool,
        supportedVisibilities: [PostVisibility]
    ) -> PostVisibility? {
        if currentVisibility != .public {
            return currentVisibility
        }
        let available = availableVisibilities(
            supportedVisibilities: supportedVisibilities,
            currentVisibility: currentVisibility,
            originalVisibility: originalVisibility
        )
        guard !available.isEmpty else { return originalVisibility }
        return isEditingExistingPost ? .public : nil
    }

    public static func validationError(
        effectiveVisibility: PostVisibility?,
        supportedVisibilities: [PostVisibility]
    ) -> String? {
        guard let vis = effectiveVisibility, vis != .public else { return nil }
        if vis == .private && !supportedVisibilities.contains(.private) {
            return ReadLaterError.privateVisibilityUnsupported.localizedDescription
        }
        if !supportedVisibilities.contains(vis) {
            return "This site does not advertise '\(vis.rawValue)' visibility in q=config. Change visibility to Public or refresh site config before publishing."
        }
        return nil
    }
}

public enum PostVisibilityFilter: String, CaseIterable, Sendable, Identifiable {
    case `public`
    case unlisted
    case `private`
    case all

    public var id: String { rawValue }
}

public enum ContentFormat: String, Codable, Sendable {
    case markdown
    case html
}

public struct MediaReference: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let value: URL
    public var alt: String?

    public var id: String { value.absoluteString }

    public init(value: URL, alt: String? = nil) {
        self.value = value
        let cleaned = alt?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.alt = cleaned?.isEmpty == false ? cleaned : nil
    }

    enum CodingKeys: String, CodingKey {
        case value
        case alt
    }

    public init(from decoder: Decoder) throws {
        if let container = try? decoder.singleValueContainer(),
           let raw = try? container.decode(String.self),
           let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))
        {
            self.value = url
            self.alt = nil
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decode(String.self, forKey: .value)
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw DecodingError.dataCorruptedError(
                forKey: .value,
                in: container,
                debugDescription: "Invalid media URL: \(raw)"
            )
        }
        self.value = url
        let altRaw = try container.decodeIfPresent(String.self, forKey: .alt)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.alt = altRaw?.isEmpty == false ? altRaw : nil
    }

    public func encode(to encoder: Encoder) throws {
        if let alt, !alt.isEmpty {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(value.absoluteString, forKey: .value)
            try container.encode(alt, forKey: .alt)
        } else {
            var container = encoder.singleValueContainer()
            try container.encode(value.absoluteString)
        }
    }

    public func toJSONObject() -> Any {
        if let alt, !alt.isEmpty {
            return ["value": value.absoluteString, "alt": alt]
        }
        return value.absoluteString
    }
}

public struct ContentValue: Codable, Equatable, Hashable, Sendable {
    public let text: String
    public let format: ContentFormat

    public init(text: String, format: ContentFormat = .markdown) {
        self.text = text
        self.format = format
    }

    enum CodingKeys: String, CodingKey {
        case html
        case value
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self)
        {
            self.text = raw
            self.format = .markdown
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let html = try container.decodeIfPresent(String.self, forKey: .html) {
            self.text = html
            self.format = .html
        } else if let value = try container.decodeIfPresent(String.self, forKey: .value) {
            self.text = value
            self.format = .markdown
        } else {
            self.text = ""
            self.format = .markdown
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch format {
        case .markdown:
            var container = encoder.singleValueContainer()
            try container.encode(text)
        case .html:
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(text, forKey: .html)
        }
    }

    public func toJSONObject() -> Any {
        switch format {
        case .markdown: text
        case .html: ["html": text]
        }
    }
}

public enum ISO8601DateParser {
    public static func parse(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFractional.date(from: raw) {
            return d
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }

    public static func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}

public struct MicropubPost: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let uid: String
    public let url: URL
    public let published: Date
    public let updated: Date?
    public let status: PostStatus
    public let visibility: PostVisibility?
    public let slug: String?
    public let title: String?
    public let summary: String?
    public let content: String
    public let contentFormat: ContentFormat
    public let photos: [MediaReference]
    public let videos: [MediaReference]
    public let bookmarkOf: URL?
    public let inReplyTo: URL?
    public let tags: [String]
    public let syndication: [URL]
    public let type: PostType

    public var id: String { uid.isEmpty ? url.absoluteString : uid }

    public init(
        uid: String,
        url: URL,
        published: Date,
        updated: Date? = nil,
        status: PostStatus = .published,
        visibility: PostVisibility? = nil,
        slug: String? = nil,
        title: String? = nil,
        summary: String? = nil,
        content: String = "",
        contentFormat: ContentFormat = .markdown,
        photos: [MediaReference] = [],
        videos: [MediaReference] = [],
        bookmarkOf: URL? = nil,
        inReplyTo: URL? = nil,
        tags: [String] = [],
        syndication: [URL] = []
    ) {
        self.uid = uid
        self.url = url
        self.published = published
        self.updated = updated
        self.status = status
        self.visibility = visibility
        self.slug = slug
        self.title = title
        self.summary = summary
        self.content = content
        self.contentFormat = contentFormat
        self.photos = photos
        self.videos = videos
        self.bookmarkOf = bookmarkOf
        self.inReplyTo = inReplyTo
        self.tags = tags
        self.syndication = syndication
        self.type = Self.inferType(
            bookmarkOf: bookmarkOf,
            inReplyTo: inReplyTo,
            videos: videos,
            photos: photos,
            title: title
        )
    }

    /// Mirrors `mpcms_server/apps/server/src/posts/mf2.ts` classification order.
    public static func inferType(
        bookmarkOf: URL?,
        inReplyTo: URL?,
        videos: [MediaReference],
        photos: [MediaReference],
        title: String?
    ) -> PostType {
        if bookmarkOf != nil { return .bookmark }
        if inReplyTo != nil { return .reply }
        if !videos.isEmpty { return .video }
        if !photos.isEmpty { return .photo }
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .article
        }
        return .note
    }

    private struct RawEntry: Decodable {
        let properties: RawProperties
    }

    private struct StringOrNumber: Decodable {
        let stringValue: String

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let str = try? container.decode(String.self) {
                self.stringValue = str
            } else if let intVal = try? container.decode(Int.self) {
                self.stringValue = String(intVal)
            } else if let doubleVal = try? container.decode(Double.self) {
                self.stringValue = String(doubleVal)
            } else {
                throw DecodingError.typeMismatch(
                    String.self,
                    DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected String or Number")
                )
            }
        }
    }

    private struct RawProperties: Decodable {
        let uid: [StringOrNumber]?
        let url: [String]?
        let published: [String]?
        let updated: [String]?
        let postStatus: [String]?
        let visibility: [String]?
        let mpSlug: [String]?
        let name: [String]?
        let summary: [String]?
        let content: [ContentValue]?
        let photo: [MediaReference]?
        let video: [MediaReference]?
        let bookmarkOf: [String]?
        let inReplyTo: [String]?
        let category: [String]?
        let syndication: [String]?

        enum CodingKeys: String, CodingKey {
            case uid, url, published, updated, visibility, name, summary, content, photo, video, category, syndication
            case postStatus = "post-status"
            case mpSlug = "mp-slug"
            case bookmarkOf = "bookmark-of"
            case inReplyTo = "in-reply-to"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try RawEntry(from: decoder)
        let p = raw.properties
        let urlString = p.url?.first ?? ""
        guard let url = URL(string: urlString) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Missing or invalid post url property"
                )
            )
        }
        let uid = p.uid?.first?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? url.absoluteString
        let published = ISO8601DateParser.parse(p.published?.first) ?? Date()
        let updated = ISO8601DateParser.parse(p.updated?.first)
        let status = PostStatus(rawValue: p.postStatus?.first ?? "") ?? .published
        let visibility = p.visibility?.first.flatMap { PostVisibility(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
        let slug = p.mpSlug?.first
        let title = p.name?.first?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        let summary = p.summary?.first?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        let contentVal = p.content?.first
        let content = contentVal?.text ?? ""
        let contentFormat = contentVal?.format ?? .markdown
        let photos = p.photo ?? []
        let videos = p.video ?? []
        let bookmarkOf = p.bookmarkOf?.first.flatMap(URL.init(string:))
        let inReplyTo = p.inReplyTo?.first.flatMap(URL.init(string:))
        let tags = p.category ?? []
        let syndication = (p.syndication ?? []).compactMap(URL.init(string:))

        self.init(
            uid: uid,
            url: url,
            published: published,
            updated: updated,
            status: status,
            visibility: visibility,
            slug: slug,
            title: title,
            summary: summary,
            content: content,
            contentFormat: contentFormat,
            photos: photos,
            videos: videos,
            bookmarkOf: bookmarkOf,
            inReplyTo: inReplyTo,
            tags: tags,
            syndication: syndication
        )
    }

    public func encode(to encoder: Encoder) throws {
        var root = encoder.container(keyedBy: RootCodingKeys.self)
        try root.encode(["h-entry"], forKey: .type)
        var props = root.nestedContainer(keyedBy: PropCodingKeys.self, forKey: .properties)
        try props.encode([uid], forKey: .uid)
        try props.encode([url.absoluteString], forKey: .url)
        try props.encode([ISO8601DateParser.format(published)], forKey: .published)
        if let updated {
            try props.encode([ISO8601DateParser.format(updated)], forKey: .updated)
        }
        try props.encode([status.rawValue], forKey: .postStatus)
        if let visibility { try props.encode([visibility.rawValue], forKey: .visibility) }
        if let slug { try props.encode([slug], forKey: .mpSlug) }
        if let title { try props.encode([title], forKey: .name) }
        if let summary { try props.encode([summary], forKey: .summary) }
        if !content.isEmpty {
            try props.encode([ContentValue(text: content, format: contentFormat)], forKey: .content)
        }
        if !photos.isEmpty { try props.encode(photos, forKey: .photo) }
        if !videos.isEmpty { try props.encode(videos, forKey: .video) }
        if let bookmarkOf { try props.encode([bookmarkOf.absoluteString], forKey: .bookmarkOf) }
        if let inReplyTo { try props.encode([inReplyTo.absoluteString], forKey: .inReplyTo) }
        if !tags.isEmpty { try props.encode(tags, forKey: .category) }
        if !syndication.isEmpty {
            try props.encode(syndication.map(\.absoluteString), forKey: .syndication)
        }
    }

    private enum RootCodingKeys: String, CodingKey {
        case type, properties
    }

    private enum PropCodingKeys: String, CodingKey {
        case uid, url, published, updated, visibility, name, summary, content, photo, video, category, syndication
        case postStatus = "post-status"
        case mpSlug = "mp-slug"
        case bookmarkOf = "bookmark-of"
        case inReplyTo = "in-reply-to"
    }

    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let firstLine = trimmed.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? trimmed
            return firstLine.count > 80 ? String(firstLine.prefix(80)) + "…" : firstLine
        }
        if let bookmarkOf { return bookmarkOf.host ?? bookmarkOf.absoluteString }
        if let inReplyTo { return "Reply to \(inReplyTo.host ?? inReplyTo.absoluteString)" }
        if !videos.isEmpty { return "Video Post" }
        if !photos.isEmpty { return "Photo Post" }
        return url.lastPathComponent
    }
}

public struct PagingInfo: Sendable, Codable, Equatable, Hashable {
    public let limit: Int
    public let offset: Int
    public let total: Int
    public let hasMore: Bool

    public init(limit: Int, offset: Int, total: Int, hasMore: Bool) {
        self.limit = limit
        self.offset = offset
        self.total = total
        self.hasMore = hasMore
    }
}

public struct MicropubSourceResponse: Sendable, Codable, Equatable {
    public let items: [MicropubPost]
    public let paging: PagingInfo?

    public init(items: [MicropubPost], paging: PagingInfo? = nil) {
        self.items = items
        self.paging = paging
    }
}

public struct MicropubPostTypeInfo: Sendable, Codable, Equatable, Hashable {
    public let type: String
    public let name: String

    public init(type: String, name: String) {
        self.type = type
        self.name = name
    }
}

public struct MicropubConfig: Sendable, Codable, Equatable {
    public let mediaEndpoint: URL?
    private let advertisedDestinations: [MicropubDestination]?
    public var destinations: [MicropubDestination] { advertisedDestinations ?? [] }
    public var specifiesDestinations: Bool { advertisedDestinations != nil }
    public let postTypes: [MicropubPostTypeInfo]
    public let syndicateTo: [SyndicateTarget]
    public let visibility: [PostVisibility]

    enum CodingKeys: String, CodingKey {
        case mediaEndpoint = "media-endpoint"
        case advertisedDestinations = "destination"
        case postTypes = "post-types"
        case syndicateTo = "syndicate-to"
        case visibility
    }

    public init(
        mediaEndpoint: URL? = nil,
        destinations: [MicropubDestination]? = nil,
        postTypes: [MicropubPostTypeInfo] = [],
        syndicateTo: [SyndicateTarget] = [],
        visibility: [PostVisibility] = []
    ) {
        self.mediaEndpoint = mediaEndpoint
        self.advertisedDestinations = destinations
        self.postTypes = postTypes
        self.syndicateTo = syndicateTo
        self.visibility = visibility
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let rawMedia = try container.decodeIfPresent(String.self, forKey: .mediaEndpoint) {
            self.mediaEndpoint = URL(string: rawMedia)
        } else {
            self.mediaEndpoint = nil
        }
        advertisedDestinations = container.contains(.advertisedDestinations)
            ? try container.decodeIfPresent([MicropubDestination].self, forKey: .advertisedDestinations) ?? []
            : nil
        self.postTypes = try container.decodeIfPresent([MicropubPostTypeInfo].self, forKey: .postTypes) ?? []
        self.syndicateTo = try container.decodeIfPresent([SyndicateTarget].self, forKey: .syndicateTo) ?? []
        let rawVis = try container.decodeIfPresent([String].self, forKey: .visibility) ?? []
        self.visibility = rawVis.compactMap { PostVisibility(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
    }

    public var resolvedPostTypes: [PostType] {
        let parsed = postTypes.compactMap { PostType(rawValue: $0.type.lowercased()) }
        return parsed.isEmpty ? [.article, .note, .photo, .bookmark, .reply] : parsed
    }
}

public struct PostDraftInput: Sendable, Equatable {
    public var title: String?
    public var summary: String?
    public var content: String
    public var contentFormat: ContentFormat
    public var slug: String?
    public var status: PostStatus
    public var visibility: PostVisibility?
    public var publishedAt: Date?
    public var photos: [MediaReference]
    public var videos: [MediaReference]
    public var bookmarkOf: URL?
    public var inReplyTo: URL?
    public var tags: [String]

    public init(
        title: String? = nil,
        summary: String? = nil,
        content: String = "",
        contentFormat: ContentFormat = .markdown,
        slug: String? = nil,
        status: PostStatus = .published,
        visibility: PostVisibility? = nil,
        publishedAt: Date? = nil,
        photos: [MediaReference] = [],
        videos: [MediaReference] = [],
        bookmarkOf: URL? = nil,
        inReplyTo: URL? = nil,
        tags: [String] = []
    ) {
        self.title = title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        self.summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        self.content = content
        self.contentFormat = contentFormat
        self.slug = slug?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        self.status = status
        self.visibility = visibility
        self.publishedAt = publishedAt
        self.photos = photos
        self.videos = videos
        self.bookmarkOf = bookmarkOf
        self.inReplyTo = inReplyTo
        self.tags = tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public func buildCreatePayload(destination: String? = nil) throws -> Data {
        var props: [String: [Any]] = [
            "post-status": [status.rawValue],
        ]
        if let visibility { props["visibility"] = [visibility.rawValue] }
        if let title { props["name"] = [title] }
        if let summary { props["summary"] = [summary] }
        if !content.isEmpty {
            props["content"] = [ContentValue(text: content, format: contentFormat).toJSONObject()]
        }
        if let slug { props["mp-slug"] = [slug] }
        if let publishedAt { props["published"] = [ISO8601DateParser.format(publishedAt)] }
        if !photos.isEmpty { props["photo"] = photos.map { $0.toJSONObject() } }
        if !videos.isEmpty { props["video"] = videos.map { $0.toJSONObject() } }
        if let bookmarkOf { props["bookmark-of"] = [bookmarkOf.absoluteString] }
        if let inReplyTo { props["in-reply-to"] = [inReplyTo.absoluteString] }
        if !tags.isEmpty { props["category"] = tags }

        var payload: [String: Any] = [
            "type": ["h-entry"],
            "properties": props,
        ]
        if let destination, !destination.isEmpty {
            payload["mp-destination"] = destination
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    /// Builds an `action: "update"` JSON payload with minimal `replace` and `delete` keys.
    /// `mp-slug` is intentionally omitted because canonical URLs and slugs are immutable after creation.
    public func buildUpdatePayload(
        url: URL,
        original: MicropubPost?,
        destination: String? = nil
    ) throws -> Data {
        var replace: [String: [Any]] = [:]
        var deleteKeys: [String] = []

        if let title {
            if original?.title != title { replace["name"] = [title] }
        } else if original?.title != nil {
            deleteKeys.append("name")
        }

        if let summary {
            if original?.summary != summary { replace["summary"] = [summary] }
        } else if original?.summary != nil {
            deleteKeys.append("summary")
        }

        if !content.isEmpty {
            if original == nil || original?.content != content || original?.contentFormat != contentFormat {
                replace["content"] = [ContentValue(text: content, format: contentFormat).toJSONObject()]
            }
        } else if original?.content.isEmpty == false {
            deleteKeys.append("content")
        }

        if original == nil || original?.status != status {
            replace["post-status"] = [status.rawValue]
        }

        if let visibility, original == nil || original?.visibility != visibility {
            replace["visibility"] = [visibility.rawValue]
        }

        if let publishedAt {
            if original == nil || abs((original?.published.timeIntervalSince(publishedAt) ?? 1)) > 1 {
                replace["published"] = [ISO8601DateParser.format(publishedAt)]
            }
        }

        if !photos.isEmpty {
            if original?.photos != photos {
                replace["photo"] = photos.map { $0.toJSONObject() }
            }
        } else if original?.photos.isEmpty == false {
            deleteKeys.append("photo")
        }

        if !videos.isEmpty {
            if original?.videos != videos {
                replace["video"] = videos.map { $0.toJSONObject() }
            }
        } else if original?.videos.isEmpty == false {
            deleteKeys.append("video")
        }

        if let bookmarkOf {
            if original?.bookmarkOf != bookmarkOf {
                replace["bookmark-of"] = [bookmarkOf.absoluteString]
            }
        } else if original?.bookmarkOf != nil {
            deleteKeys.append("bookmark-of")
        }

        if let inReplyTo {
            if original?.inReplyTo != inReplyTo {
                replace["in-reply-to"] = [inReplyTo.absoluteString]
            }
        } else if original?.inReplyTo != nil {
            deleteKeys.append("in-reply-to")
        }

        if !tags.isEmpty {
            if original?.tags != tags {
                replace["category"] = tags
            }
        } else if original?.tags.isEmpty == false {
            deleteKeys.append("category")
        }

        var payload: [String: Any] = [
            "action": "update",
            "url": url.absoluteString,
        ]
        if let destination, !destination.isEmpty {
            payload["mp-destination"] = destination
        }
        if !replace.isEmpty {
            payload["replace"] = replace
        }
        if !deleteKeys.isEmpty {
            payload["delete"] = deleteKeys
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }
}

public enum MicropubError: LocalizedError, Sendable, Equatable {
    case unauthorized(String)
    case insufficientScope(scope: String?, description: String)
    case notFound(String)
    case conflict(String)
    case payloadTooLarge(String)
    case badRequest(String)
    case serverError(Int, String)
    case missingMediaEndpoint
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized(let msg):
            "Authentication required: \(msg)"
        case .insufficientScope(let scope, let msg):
            if let scope, !scope.isEmpty {
                "Missing required scope '\(scope)': \(msg)"
            } else {
                "Insufficient permission: \(msg)"
            }
        case .notFound(let msg):
            msg.isEmpty ? "The requested item was not found." : msg
        case .conflict(let msg):
            msg.isEmpty ? "Concurrent edit conflict. Refresh and try again." : msg
        case .payloadTooLarge(let msg):
            msg.isEmpty ? "Upload exceeds the server size limit." : msg
        case .badRequest(let msg):
            msg.isEmpty ? "The server rejected the request." : msg
        case .serverError(let status, let msg):
            "Server error (HTTP \(status)): \(msg)"
        case .missingMediaEndpoint:
            "This site does not have a configured media endpoint."
        case .invalidResponse(let msg):
            "Unexpected server response: \(msg)"
        }
    }

    public static func fromHTTPResponse(statusCode: Int, data: Data) -> MicropubError {
        struct ErrorPayload: Decodable {
            let error: String?
            let errorDescription: String?
            let scope: String?

            enum CodingKeys: String, CodingKey {
                case error
                case errorDescription = "error_description"
                case scope
            }
        }
        let decoded = try? JSONDecoder().decode(ErrorPayload.self, from: data)
        let message = decoded?.errorDescription ?? decoded?.error ?? HTTPURLResponse.localizedString(forStatusCode: statusCode)

        switch statusCode {
        case 401:
            return .unauthorized(message)
        case 403:
            return .insufficientScope(scope: decoded?.scope, description: message)
        case 404:
            return .notFound(message)
        case 409:
            return .conflict(message)
        case 413:
            return .payloadTooLarge(message)
        case 400..<500:
            return .badRequest(message)
        default:
            return .serverError(statusCode, message)
        }
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
