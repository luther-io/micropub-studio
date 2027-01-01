import Foundation

/// A nil UID is valid only for a provider that does not advertise destinations.
public struct SiteID: Hashable, Codable, Sendable {
    public let accountID: UUID
    public let uid: String?

    public init(accountID: UUID, uid: String?) {
        self.accountID = accountID
        self.uid = uid
    }

    // Swift String equality folds canonically equivalent spellings. Server UIDs are opaque.
    private var bytes: Data? { uid.map { Data($0.utf8) } }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.accountID == rhs.accountID && lhs.bytes == rhs.bytes
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(accountID)
        hasher.combine(bytes)
    }
}

public struct Site: Identifiable, Sendable {
    public let id: SiteID
    public let name: String
    public let url: URL?
    public let label: String
}

public extension Account {
    var serverHost: String { micropubEndpoint.host ?? signInURL.host ?? "Server" }
    var serverName: String { Self.alias(serverAlias) ?? serverHost }

    private static func alias(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    var sites: [Site] {
        guard !needsReauthorization else { return [] }
        func site(_ uid: String?, _ name: String, _ url: URL?) -> Site {
            let target = SiteID(accountID: id, uid: uid)
            let display = Self.alias(siteAliases[target]) ?? name
            return Site(id: target, name: name, url: url, label: "\(display) · \(serverName)")
        }
        if !requiresDestination && destinations.isEmpty { return [site(nil, siteName, siteURL)] }
        var seen = Set<SiteID>()
        return destinations.compactMap {
            guard !$0.uid.isEmpty, seen.insert(SiteID(accountID: id, uid: $0.uid)).inserted else { return nil }
            return site($0.uid, $0.name, $0.displayURL)
        }
    }

    /// Return a value for a single operation. Keep the full grant in settings.
    func scoped(to target: SiteID) -> Account? {
        guard let site = sites.first(where: { $0.id == target }) else { return nil }
        var copy = self
        copy.destinations = destinations.filter { SiteID(accountID: id, uid: $0.uid) == target }
        copy.siteName = site.name
        copy.siteURL = site.url
        return copy
    }

    var siteLabel: String {
        let available = sites
        return available.count == 1 ? available[0].label : "Choose a Site · \(serverName)"
    }

    func requestDestination(_ explicit: String?) throws -> String? {
        let available = sites
        if let explicit, available.contains(where: { $0.id == SiteID(accountID: id, uid: explicit) }) { return explicit }
        guard explicit == nil, available.count == 1 else { throw DraftSyncError.siteUnavailable }
        return available[0].id.uid
    }
}

public extension Array where Element == Account {
    func account(for target: SiteID?) -> Account? {
        guard let target else { return nil }
        return first { $0.id == target.accountID }?.scoped(to: target)
    }

    /// Only new work may automatically select a sole available Site.
    func selection(restoring target: SiteID?) -> SiteID? {
        if account(for: target) != nil { return target }
        let available = flatMap(\.sites)
        return available.count == 1 ? available[0].id : nil
    }
}

/// Each selection starts a fresh session, including a return to a previously visited Site.
public struct SiteSession: Sendable {
    public enum List: Sendable { case posts, categories, media, readLater }

    public let id = UUID()
    public let siteID: SiteID?
    private var latest: [List: UUID] = [:]

    public init(_ siteID: SiteID?) { self.siteID = siteID }

    public mutating func begin(_ list: List) -> UUID {
        let request = UUID()
        latest[list] = request
        return request
    }

    public func accepts(_ request: UUID, for list: List) -> Bool {
        latest[list] == request
    }
}
