import Foundation

public enum PostStatusFilter: String, CaseIterable, Sendable, Identifiable {
    case all
    case published
    case draft

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: "All"
        case .published: "Published"
        case .draft: "Drafts"
        }
    }
}

public struct MicropubClient: Sendable {
    private let session: URLSession

    public init(session: URLSession = SecureURLSession.shared) {
        self.session = session
    }

    public func fetchConfig(endpoint: URL, token: String) async throws -> MicropubConfig {
        let url = try buildQueryURL(endpoint: endpoint, items: [URLQueryItem(name: "q", value: "config")])
        let (data, _) = try await performAuthorizedGET(url: url, token: token)
        return try JSONDecoder().decode(MicropubConfig.self, from: data)
    }

    public func fetchConfig(account: Account, token: String) async throws -> MicropubConfig {
        try await fetchConfig(endpoint: account.micropubEndpoint, token: token)
    }

    public func fetchCategories(
        account: Account,
        token: String,
        destination: String? = nil
    ) async throws -> [String] {
        var items = [URLQueryItem(name: "q", value: "category")]
        if let destination = try account.requestDestination(destination) {
            items.append(URLQueryItem(name: "mp-destination", value: destination))
        }
        let url = try buildQueryURL(endpoint: account.micropubEndpoint, items: items)
        let (data, _) = try await performAuthorizedGET(url: url, token: token)
        struct CategoryResponse: Decodable {
            let categories: [String]?
            let category: [String]?
        }
        let decoded = try JSONDecoder().decode(CategoryResponse.self, from: data)
        let raw = decoded.categories ?? decoded.category ?? []
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    public func listPosts(
        account: Account,
        token: String,
        limit: Int = 20,
        offset: Int = 0,
        statusFilter: PostStatusFilter = .all,
        visibility: PostVisibilityFilter? = nil,
        includePostStatus: Bool = true,
        destination: String? = nil
    ) async throws -> MicropubSourceResponse {
        var items = [
            URLQueryItem(name: "q", value: "source"),
            URLQueryItem(name: "limit", value: String(min(max(limit, 1), 100))),
            URLQueryItem(name: "offset", value: String(max(offset, 0))),
        ]
        if let destination = try account.requestDestination(destination) {
            items.append(URLQueryItem(name: "mp-destination", value: destination))
        }
        if let visibility {
            items.append(URLQueryItem(name: "visibility", value: visibility.rawValue))
        }
        if includePostStatus {
            // mpcms_server returns 403 if a read-only token requests post-status=all or draft.
            // Micro.blog omits post-status when listing all posts (post-status=all is non-standard there).
            if account.isMicroBlog {
                if statusFilter != .all {
                    items.append(URLQueryItem(name: "post-status", value: statusFilter.rawValue))
                }
            } else if account.canReadDrafts {
                items.append(URLQueryItem(name: "post-status", value: statusFilter.rawValue))
            } else {
                items.append(URLQueryItem(name: "post-status", value: PostStatusFilter.published.rawValue))
            }
        }

        let url = try buildQueryURL(endpoint: account.micropubEndpoint, items: items)
        let (data, _) = try await performAuthorizedGET(url: url, token: token)
        return try JSONDecoder().decode(MicropubSourceResponse.self, from: data)
    }

    public func fetchPost(
        account: Account,
        token: String,
        url postURL: URL,
        destination: String? = nil
    ) async throws -> MicropubPost {
        var items = [
            URLQueryItem(name: "q", value: "source"),
            URLQueryItem(name: "url", value: postURL.absoluteString),
        ]
        if let destination = try account.requestDestination(destination) {
            items.append(URLQueryItem(name: "mp-destination", value: destination))
        }
        let url = try buildQueryURL(endpoint: account.micropubEndpoint, items: items)
        let (data, _) = try await performAuthorizedGET(url: url, token: token)
        return try JSONDecoder().decode(MicropubPost.self, from: data)
    }

    public func createPost(
        account: Account,
        token: String,
        draft: PostDraftInput,
        destination: String? = nil
    ) async throws -> URL {
        let body = try draft.buildCreatePayload(destination: account.requestDestination(destination))
        let (data, http) = try await performAuthorizedPOST(
            url: account.micropubEndpoint,
            token: token,
            body: body
        )
        if let locationHeader = http.value(forHTTPHeaderField: "Location"),
           let locationURL = URL(string: locationHeader, relativeTo: account.micropubEndpoint)?.absoluteURL,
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

    public func updatePost(
        account: Account,
        token: String,
        url postURL: URL,
        original: MicropubPost?,
        updated: PostDraftInput,
        destination: String? = nil
    ) async throws -> URL {
        let body = try updated.buildUpdatePayload(
            url: postURL,
            original: original,
            destination: account.requestDestination(destination)
        )
        let (data, _) = try await performAuthorizedPOST(
            url: account.micropubEndpoint,
            token: token,
            body: body
        )
        struct UpdateResponse: Decodable { let url: URL? }
        if let parsed = try? JSONDecoder().decode(UpdateResponse.self, from: data),
           let url = parsed.url,
           SecureRedirectPolicy.isHTTPOrHTTPS(url)
        {
            return url
        }
        return postURL
    }

    public func deletePost(
        account: Account,
        token: String,
        url postURL: URL,
        destination: String? = nil
    ) async throws {
        var payload: [String: Any] = [
            "action": "delete",
            "url": postURL.absoluteString,
        ]
        if let dest = try account.requestDestination(destination) {
            payload["mp-destination"] = dest
        }
        let body = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        _ = try await performAuthorizedPOST(url: account.micropubEndpoint, token: token, body: body)
    }

    public func undeletePost(
        account: Account,
        token: String,
        url postURL: URL,
        destination: String? = nil
    ) async throws -> URL {
        var payload: [String: Any] = [
            "action": "undelete",
            "url": postURL.absoluteString,
        ]
        if let dest = try account.requestDestination(destination) {
            payload["mp-destination"] = dest
        }
        let body = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let (data, _) = try await performAuthorizedPOST(url: account.micropubEndpoint, token: token, body: body)
        struct UndeleteResponse: Decodable { let url: URL? }
        if let parsed = try? JSONDecoder().decode(UndeleteResponse.self, from: data),
           let url = parsed.url,
           SecureRedirectPolicy.isHTTPOrHTTPS(url)
        {
            return url
        }
        return postURL
    }

    internal func postJSONPayload(
        account: Account,
        token: String,
        payload: [String: Any]
    ) async throws -> (Data, HTTPURLResponse) {
        let body = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return try await performAuthorizedPOST(url: account.micropubEndpoint, token: token, body: body)
    }

    private func buildQueryURL(endpoint: URL, items: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: true) else {
            throw MicropubError.invalidResponse("Invalid Micropub endpoint URL")
        }
        var existing = components.queryItems ?? []
        existing.append(contentsOf: items)
        components.queryItems = existing
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else {
            throw MicropubError.invalidResponse("Could not build Micropub query URL")
        }
        return url
    }

    private func performAuthorizedGET(url: URL, token: String) async throws -> (Data, HTTPURLResponse) {
        // Different grants share the same endpoint, even when their Site lists differ.
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await execute(request)
    }

    private func performAuthorizedPOST(url: URL, token: String, body: Data) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        return try await execute(request)
    }

    private func execute(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MicropubError.invalidResponse("Non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MicropubError.fromHTTPResponse(statusCode: http.statusCode, data: data)
        }
        return (data, http)
    }
}
