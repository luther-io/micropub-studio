import Foundation

public struct Syndication: Sendable {
    public enum Website: String, Decodable, Sendable {
        case waiting, failed, ready, skipped
    }

    public enum Status: String, Decodable, Sendable {
        case waiting, sending, published, preview, failed, uncertain, cancelled
    }

    /// Only a failure returned for this exact Site and post can authorize an attempt.
    public struct Retry: Sendable {
        fileprivate let site: SiteID
        fileprivate let postURL: URL
        fileprivate let id: String
    }

    public struct Delivery: Sendable {
        public let network: String
        public let status: Status
        public let error: String?
        public let url: URL?
        public let retry: Retry?
    }

    public let website: Website
    public let dryRun: Bool
    public let networks: [Delivery]
}

/// Scoped to one post revision in one Site session.
public struct SyndicationState: Sendable {
    public enum Notice: Sendable {
        case noResults, retryUnconfirmed, refreshFailed, reauthorize
    }

    public private(set) var sharing: Syndication?
    public private(set) var notice: Notice?
    private var published: [URL] = []

    public init() {}

    public var canRefresh: Bool {
        notice != .reauthorize && (sharing != nil || notice != nil)
    }

    public mutating func loaded(_ result: Syndication?, accepted: Bool = true) {
        sharing = result
        published = result?.networks.compactMap(\.url) ?? []
        notice = result == nil ? .noResults : nil
        if !accepted { notice = .retryUnconfirmed }
    }

    public mutating func failed(_ error: Error) {
        sharing = nil
        switch error {
        case MicropubError.notFound:
            // Older servers only provide links in the Micropub post.
            published = []
            notice = nil
        case MicropubError.unauthorized, MicropubError.insufficientScope, DraftSyncError.missingAccessToken:
            published = []
            notice = .reauthorize
        default:
            // The post itself may not yet include a link confirmed by a previous retry.
            notice = .refreshFailed
        }
    }

    public func links(for post: MicropubPost) -> [URL] {
        var seen = Set<URL>()
        return (post.syndication + published).filter {
            SecureRedirectPolicy.isHTTPOrHTTPS($0) && $0.host != nil &&
                $0.user == nil && $0.password == nil && seen.insert($0).inserted
        }
    }
}

private struct SyndicationResponse: Decodable {
    struct Sharing: Decodable {
        struct Network: Decodable {
            let network: String
            let status: Syndication.Status
            let error: String?
            let url: String?
            let retryId: String?
        }

        let website: Syndication.Website
        let dryRun: Bool
        let networks: [Network]
    }

    let url: URL
    let sharing: Sharing?
}

public extension MicropubClient {
    func fetchSyndication(account: Account, token: String, postURL: URL) async throws -> Syndication? {
        guard account.canReadSyndication, let uid = try account.requestDestination(nil) else { return nil }
        let endpoint = try syndicationURL(account: account, uid: uid, postURL: postURL, retry: false)
        let (data, _) = try await performAuthorizedGET(url: endpoint, token: token)
        let response = try JSONDecoder().decode(SyndicationResponse.self, from: data)
        guard response.url == postURL else {
            throw MicropubError.invalidResponse("Sharing results belong to a different post.")
        }
        guard let sharing = response.sharing else { return nil }
        let networks = sharing.networks.map { item in
            var retry: Syndication.Retry?
            if account.canUpdate, sharing.website == .ready, item.status == .failed,
               let id = item.retryId, id.wholeMatch(of: /[a-f0-9]{32}/) != nil {
                retry = .init(site: SiteID(accountID: account.id, uid: uid), postURL: postURL, id: id)
            }
            return Syndication.Delivery(
                network: item.network, status: item.status, error: item.error,
                url: item.status == .published && !sharing.dryRun ? item.url.flatMap(URL.init(string:)) : nil,
                retry: retry
            )
        }
        return Syndication(website: sharing.website, dryRun: sharing.dryRun, networks: networks)
    }

    /// A 204 records an attempt. Read back the outcome after success, conflict or a lost response.
    func retrySyndication(
        _ retry: Syndication.Retry, account: Account, token: String, postURL: URL
    ) async throws -> (sharing: Syndication?, accepted: Bool) {
        guard let uid = try account.requestDestination(nil),
              retry.site == SiteID(accountID: account.id, uid: uid), retry.postURL == postURL else {
            throw DraftSyncError.siteUnavailable
        }
        guard account.canUpdate, account.canReadSyndication else {
            throw MicropubError.insufficientScope(scope: "update", description: "Cannot retry sharing.")
        }
        let endpoint = try syndicationURL(account: account, uid: uid, postURL: postURL, retry: true)
        let body = try JSONEncoder().encode(["retryId": retry.id])
        try Task.checkCancellation()
        let accepted: Bool
        do {
            let (_, response) = try await performAuthorizedPOST(url: endpoint, token: token, body: body)
            accepted = response.statusCode == 204
        } catch let error as MicropubError {
            switch error {
            case .unauthorized, .insufficientScope: throw error
            default: accepted = false
            }
        } catch {
            accepted = false
        }
        try Task.checkCancellation()
        let sharing = try await fetchSyndication(account: account, token: token, postURL: postURL)
        return (sharing, accepted)
    }

    private func syndicationURL(account: Account, uid: String, postURL: URL, retry: Bool) throws -> URL {
        let path = retry ? "/syndication/retry" : "/syndication"
        guard let endpoint = URL(string: path, relativeTo: account.micropubEndpoint)?.absoluteURL else {
            throw MicropubError.invalidResponse("Invalid sharing endpoint.")
        }
        return try buildQueryURL(endpoint: endpoint, items: [
            URLQueryItem(name: "mp-destination", value: uid),
            URLQueryItem(name: "url", value: postURL.absoluteString),
        ])
    }
}
