import Foundation

public enum ReadLaterError: LocalizedError, Sendable, Equatable {
    case privateVisibilityUnsupported
    case missingScope(String)
    case invalidURL
    case missingBookmarkURL
    case emptyReply
    case incompletePagination(String)
    case replyPublishedButBookmarkDeleteFailed(replyURL: URL, deleteErrorDescription: String)

    public var errorDescription: String? {
        switch self {
        case .privateVisibilityUnsupported:
            "This site does not advertise private post support in q=config. Nothing was sent so the bookmark wouldn't be published publicly."
        case .missingScope(let scope):
            "Your token needs the '\(scope)' scope for this Read Later action. Re-authorize the site with Read & write permissions."
        case .invalidURL:
            "Enter a valid http:// or https:// URL."
        case .missingBookmarkURL:
            "This saved bookmark does not have a target URL to reply to."
        case .emptyReply:
            "Write a reply before posting."
        case .incompletePagination(let message):
            message
        case .replyPublishedButBookmarkDeleteFailed(_, let deleteErrorDescription):
            "Your reply was published, but deleting the saved bookmark failed: \(deleteErrorDescription)"
        }
    }
}

/// Implements the Micropub Read Later workflow (`docs/isa/read-later.md`):
/// - Saves private bookmarks only when `q=config` advertises `visibility: ["private"]`.
/// - Paginates `GET /micropub?q=source&visibility=private` across all pages and filters strictly to published private bookmarks.
/// - Shares bookmarks publicly with optional note and fresh publish time.
/// - Publishes a public reply to the original page, deleting the bookmark only after reply creation succeeds.
public struct ReadLaterClient: Sendable {
    private let micropubClient: MicropubClient

    public init(micropubClient: MicropubClient = MicropubClient()) {
        self.micropubClient = micropubClient
    }

    /// Saves a page as a private bookmark (`read-later/ISC-1`, `read-later/ISC-7`).
    /// Never sends a request if `account.supportsPrivateVisibility` is `false`.
    public func saveBookmark(
        account: Account,
        token: String,
        url: URL,
        title: String? = nil,
        destination: String? = nil
    ) async throws -> URL {
        guard account.supportsPrivateVisibility else {
            throw ReadLaterError.privateVisibilityUnsupported
        }
        guard account.canCreate else {
            throw ReadLaterError.missingScope("create")
        }
        guard SecureRedirectPolicy.isHTTPOrHTTPS(url) else {
            throw ReadLaterError.invalidURL
        }

        var props: [String: [Any]] = [
            "bookmark-of": [url.absoluteString],
            "visibility": [PostVisibility.private.rawValue],
        ]
        if let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanTitle.isEmpty {
            props["name"] = [cleanTitle]
        }

        var payload: [String: Any] = [
            "type": ["h-entry"],
            "properties": props,
        ]
        if let dest = destination ?? account.primaryDestinationUID {
            payload["mp-destination"] = dest
        }

        let (data, http) = try await micropubClient.postJSONPayload(
            account: account,
            token: token,
            payload: payload
        )
        return try extractCreatedURL(from: data, response: http, baseEndpoint: account.micropubEndpoint)
    }

    /// Lists every private bookmark across all pages (`read-later/ISC-2`).
    /// Excludes drafts, public/unlisted posts, and private non-bookmark post types.
    public func listAllBookmarks(
        account: Account,
        token: String,
        pageSize: Int = 100,
        destination: String? = nil
    ) async throws -> [MicropubPost] {
        guard account.supportsPrivateVisibility else {
            throw ReadLaterError.privateVisibilityUnsupported
        }
        guard account.canReadPrivatePosts else {
            throw ReadLaterError.missingScope("create or update")
        }

        let clampedLimit = min(max(pageSize, 1), 100)
        var offset = 0
        var seenOffsets = Set<Int>()
        var seenItemURLs = Set<URL>()
        var seenBookmarkURLs = Set<URL>()
        var bookmarks: [MicropubPost] = []

        while true {
            try Task.checkCancellation()
            guard seenOffsets.insert(offset).inserted else {
                throw ReadLaterError.incompletePagination(
                    "Read Later pagination repeated offset \(offset) before the server finished."
                )
            }

            let response = try await micropubClient.listPosts(
                account: account,
                token: token,
                limit: clampedLimit,
                offset: offset,
                statusFilter: .published,
                visibility: .private,
                includePostStatus: false,
                destination: destination
            )

            var pageHadNewItems = false
            for post in response.items {
                if seenItemURLs.insert(post.url).inserted {
                    pageHadNewItems = true
                }
                guard post.status == .published,
                      post.visibility == .private,
                      post.bookmarkOf != nil
                else {
                    continue
                }
                if seenBookmarkURLs.insert(post.url).inserted {
                    bookmarks.append(post)
                }
            }

            guard let paging = response.paging, paging.hasMore else {
                break
            }
            guard !response.items.isEmpty else {
                throw ReadLaterError.incompletePagination(
                    "Server reported more Read Later items at offset \(offset), but returned an empty page."
                )
            }
            guard pageHadNewItems else {
                throw ReadLaterError.incompletePagination(
                    "Server kept returning previously seen items while reporting more Read Later pages."
                )
            }

            let nextOffset = offset + response.items.count
            guard nextOffset > offset else {
                throw ReadLaterError.incompletePagination(
                    "Read Later pagination failed to advance past offset \(offset)."
                )
            }
            offset = nextOffset
        }

        return bookmarks.sorted { $0.published > $1.published }
    }

    /// Updates only a saved bookmark's `name` while keeping `visibility`, `post-status`, and `published` untouched
    /// so the bookmark remains private (`read-later/ISC-7`). Passing `nil` or whitespace deletes `name`.
    @discardableResult
    public func updateBookmarkTitle(
        account: Account,
        token: String,
        bookmark: MicropubPost,
        title: String?,
        destination: String? = nil
    ) async throws -> URL {
        guard account.canUpdate else {
            throw ReadLaterError.missingScope("update")
        }

        var payload: [String: Any] = [
            "action": "update",
            "url": bookmark.url.absoluteString,
        ]
        if let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanTitle.isEmpty {
            payload["replace"] = ["name": [cleanTitle]]
        } else {
            payload["delete"] = ["name"]
        }
        if let dest = destination ?? account.primaryDestinationUID {
            payload["mp-destination"] = dest
        }

        let (data, _) = try await micropubClient.postJSONPayload(
            account: account,
            token: token,
            payload: payload
        )
        struct UpdateResponse: Decodable { let url: URL? }
        if let parsed = try? JSONDecoder().decode(UpdateResponse.self, from: data),
           let url = parsed.url,
           SecureRedirectPolicy.isHTTPOrHTTPS(url)
        {
            return url
        }
        return bookmark.url
    }

    /// Publishes a private bookmark with an optional note and the current timestamp (`read-later/ISC-3`, `read-later/ISC-7`).
    /// Replaces `content` when `note` is non-empty, explicitly deletes `content` when `note` is empty/nil
    /// on a bookmark that previously had private content (so private commentary is never unintentionally published),
    /// and optionally updates `name` if `title` is provided.
    @discardableResult
    public func shareBookmark(
        account: Account,
        token: String,
        bookmark: MicropubPost,
        note: String? = nil,
        title: String? = nil,
        publishedAt: Date = Date(),
        destination: String? = nil
    ) async throws -> URL {
        guard account.canUpdate else {
            throw ReadLaterError.missingScope("update")
        }

        let existingContent = bookmark.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)

        var replace: [String: [Any]] = [
            "visibility": [PostVisibility.public.rawValue],
            "published": [ISO8601DateParser.format(publishedAt)],
        ]
        var deleteKeys: [String] = []

        if let cleanNote, !cleanNote.isEmpty {
            replace["content"] = [cleanNote]
        } else if !existingContent.isEmpty {
            deleteKeys.append("content")
        }
        if let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanTitle.isEmpty {
            replace["name"] = [cleanTitle]
        }

        var payload: [String: Any] = [
            "action": "update",
            "url": bookmark.url.absoluteString,
            "replace": replace,
        ]
        if !deleteKeys.isEmpty {
            payload["delete"] = deleteKeys
        }
        if let dest = destination ?? account.primaryDestinationUID {
            payload["mp-destination"] = dest
        }

        let (data, _) = try await micropubClient.postJSONPayload(
            account: account,
            token: token,
            payload: payload
        )
        struct UpdateResponse: Decodable { let url: URL? }
        if let parsed = try? JSONDecoder().decode(UpdateResponse.self, from: data),
           let url = parsed.url,
           SecureRedirectPolicy.isHTTPOrHTTPS(url)
        {
            return url
        }
        return bookmark.url
    }

    /// Creates a public reply to the bookmarked page, then deletes the saved bookmark (`read-later/ISC-4`).
    /// If creating the reply fails, the bookmark is untouched.
    @discardableResult
    public func replyToBookmark(
        account: Account,
        token: String,
        bookmark: MicropubPost,
        replyText: String,
        destination: String? = nil
    ) async throws -> URL {
        guard account.canCreate else {
            throw ReadLaterError.missingScope("create")
        }
        guard account.canDelete else {
            throw ReadLaterError.missingScope("delete")
        }
        guard let targetURL = bookmark.bookmarkOf, SecureRedirectPolicy.isHTTPOrHTTPS(targetURL) else {
            throw ReadLaterError.missingBookmarkURL
        }
        let cleanReply = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanReply.isEmpty else {
            throw ReadLaterError.emptyReply
        }

        var payload: [String: Any] = [
            "type": ["h-entry"],
            "properties": [
                "in-reply-to": [targetURL.absoluteString],
                "content": [cleanReply],
            ],
        ]
        if let dest = destination ?? account.primaryDestinationUID {
            payload["mp-destination"] = dest
        }

        let (data, http) = try await micropubClient.postJSONPayload(
            account: account,
            token: token,
            payload: payload
        )
        let replyURL = try extractCreatedURL(from: data, response: http, baseEndpoint: account.micropubEndpoint)

        do {
            try await micropubClient.deletePost(
                account: account,
                token: token,
                url: bookmark.url,
                destination: destination
            )
        } catch {
            throw ReadLaterError.replyPublishedButBookmarkDeleteFailed(
                replyURL: replyURL,
                deleteErrorDescription: error.localizedDescription
            )
        }

        return replyURL
    }

    /// Deletes a saved bookmark (`read-later/ISC-5`).
    public func deleteBookmark(
        account: Account,
        token: String,
        bookmark: MicropubPost,
        destination: String? = nil
    ) async throws {
        guard account.canDelete else {
            throw ReadLaterError.missingScope("delete")
        }
        try await micropubClient.deletePost(
            account: account,
            token: token,
            url: bookmark.url,
            destination: destination
        )
    }

    private func extractCreatedURL(
        from data: Data,
        response http: HTTPURLResponse,
        baseEndpoint: URL
    ) throws -> URL {
        if let locationHeader = http.value(forHTTPHeaderField: "Location"),
           let locationURL = URL(string: locationHeader, relativeTo: baseEndpoint)?.absoluteURL,
           SecureRedirectPolicy.isHTTPOrHTTPS(locationURL)
        {
            return locationURL
        }
        struct CreateResponse: Decodable { let url: URL }
        if let parsed = try? JSONDecoder().decode(CreateResponse.self, from: data),
           SecureRedirectPolicy.isHTTPOrHTTPS(parsed.url)
        {
            return parsed.url
        }
        throw MicropubError.invalidResponse("Create response did not contain a post URL")
    }
}
