import Foundation

public struct MicropubDestination: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let uid: String
    public let name: String
    public let url: URL?

    public var id: String { uid }

    public init(uid: String, name: String, url: URL? = nil) {
        self.uid = uid
        self.name = name
        self.url = url
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uid = try c.decode(String.self, forKey: .uid)
        name = try c.decode(String.self, forKey: .name)
        url = try? c.decode(URL.self, forKey: .url)
    }

    public var displayURL: URL? {
        // Older servers use the public URL as the UID and omit the separate URL.
        guard let candidate = url ?? URL(string: uid) else { return nil }
        return try? IndieAuthDiscovery.validateEndpointURL(candidate, allowingHTTP: false)
    }
}

public struct SyndicateTarget: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let uid: String
    public let name: String

    public var id: String { uid }

    public init(uid: String, name: String) {
        self.uid = uid
        self.name = name
    }
}

public struct Account: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let id: UUID
    public var siteName: String
    public let signInURL: URL
    public var meURL: URL
    public var siteURL: URL?
    public var micropubEndpoint: URL
    public var mediaEndpoint: URL?
    public var tokenEndpoint: URL
    public var revocationEndpoint: URL?
    public var scopes: [String]
    public var supportedPostTypes: [PostType]
    public var destinations: [MicropubDestination]
    public var requiresDestination: Bool
    public var needsReauthorization = false
    public var serverAlias: String?
    public var siteAliases: [SiteID: String] = [:]
    public var syndicateTargets: [SyndicateTarget]
    public var supportedVisibilities: [PostVisibility]

    public init(
        id: UUID = UUID(),
        siteName: String,
        signInURL: URL? = nil,
        meURL: URL,
        siteURL: URL?,
        micropubEndpoint: URL,
        mediaEndpoint: URL? = nil,
        tokenEndpoint: URL,
        revocationEndpoint: URL? = nil,
        scopes: [String],
        supportedPostTypes: [PostType] = [.article, .note, .photo, .bookmark, .reply],
        destinations: [MicropubDestination] = [],
        syndicateTargets: [SyndicateTarget] = [],
        supportedVisibilities: [PostVisibility] = []
    ) {
        self.id = id
        self.siteName = siteName
        self.signInURL = signInURL ?? meURL
        self.meURL = meURL
        self.siteURL = siteURL
        self.micropubEndpoint = micropubEndpoint
        self.mediaEndpoint = mediaEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.revocationEndpoint = revocationEndpoint
        self.scopes = scopes
        self.supportedPostTypes = supportedPostTypes
        self.destinations = destinations
        self.requiresDestination = !destinations.isEmpty
        self.syndicateTargets = syndicateTargets
        self.supportedVisibilities = supportedVisibilities
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.siteName = try c.decode(String.self, forKey: .siteName)
        self.meURL = try c.decode(URL.self, forKey: .meURL)
        self.signInURL = try c.decodeIfPresent(URL.self, forKey: .signInURL) ?? meURL
        self.siteURL = try c.decodeIfPresent(URL.self, forKey: .siteURL)
        self.micropubEndpoint = try c.decode(URL.self, forKey: .micropubEndpoint)
        self.mediaEndpoint = try c.decodeIfPresent(URL.self, forKey: .mediaEndpoint)
        self.tokenEndpoint = try c.decode(URL.self, forKey: .tokenEndpoint)
        self.revocationEndpoint = try c.decodeIfPresent(URL.self, forKey: .revocationEndpoint)
        self.scopes = try c.decodeIfPresent([String].self, forKey: .scopes) ?? []
        self.supportedPostTypes = try c.decodeIfPresent([PostType].self, forKey: .supportedPostTypes)
            ?? [.article, .note, .photo, .bookmark, .reply]
        self.destinations = try c.decodeIfPresent([MicropubDestination].self, forKey: .destinations) ?? []
        requiresDestination = try c.decodeIfPresent(Bool.self, forKey: .requiresDestination) ?? !destinations.isEmpty
        needsReauthorization = try c.decodeIfPresent(Bool.self, forKey: .needsReauthorization) ?? false
        serverAlias = try c.decodeIfPresent(String.self, forKey: .serverAlias)
        siteAliases = try c.decodeIfPresent([SiteID: String].self, forKey: .siteAliases) ?? [:]
        self.syndicateTargets = try c.decodeIfPresent([SyndicateTarget].self, forKey: .syndicateTargets) ?? []
        self.supportedVisibilities = try c.decodeIfPresent([PostVisibility].self, forKey: .supportedVisibilities) ?? []
    }

    private var normalizedScopes: Set<String> {
        Set(scopes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
    }

    public var isMicroBlog: Bool {
        micropubEndpoint.host?.lowercased() == "micro.blog"
    }

    public var canCreate: Bool {
        normalizedScopes.contains("create")
    }

    public var canReadSyndication: Bool {
        !isMicroBlog && micropubEndpoint.path == "/micropub" && normalizedScopes.contains("read")
    }

    public var canUpdate: Bool {
        normalizedScopes.contains("update") || (isMicroBlog && normalizedScopes.contains("create"))
    }

    public var canDelete: Bool {
        normalizedScopes.contains("delete") || (isMicroBlog && normalizedScopes.contains("create"))
    }

    public var canUploadMedia: Bool {
        let s = normalizedScopes
        return mediaEndpoint != nil && (s.contains("media") || s.contains("create"))
    }

    public var canReadMedia: Bool {
        let s = normalizedScopes
        return mediaEndpoint != nil && (s.contains("media") || s.contains("read") || s.contains("create"))
    }

    /// Matches `mpcms_server`: reading drafts requires `draft`, `create`, or `update` scope.
    public var canReadDrafts: Bool {
        let s = normalizedScopes
        return s.contains("draft") || s.contains("create") || s.contains("update")
    }

    public var supportsVideo: Bool {
        supportedPostTypes.contains(.video)
    }

    public var supportsPrivateVisibility: Bool {
        supportedVisibilities.contains(.private)
    }

    public var canReadPrivatePosts: Bool {
        supportsPrivateVisibility && (canCreate || canUpdate)
    }

    public var canUseReadLater: Bool {
        supportsPrivateVisibility && canCreate && canUpdate && canDelete
    }

    public var isReadOnly: Bool {
        !canCreate && !canUpdate && !canDelete
    }

    public mutating func applyConfig(_ config: MicropubConfig) {
        let allowHTTP = micropubEndpoint.scheme == "http" && IndieAuthDiscovery.isLoopbackHost(micropubEndpoint.host)
        if let media = config.mediaEndpoint,
           let validated = try? IndieAuthDiscovery.validateEndpointURL(media, allowingHTTP: allowHTTP) {
            mediaEndpoint = validated
        }
        requiresDestination = requiresDestination || config.specifiesDestinations
        destinations = config.destinations
        if destinations.count == 1, let first = destinations.first {
            siteName = first.name
            siteURL = first.displayURL
        } else {
            siteURL = !requiresDestination && (isMicroBlog || meURL == signInURL) ? meURL : nil
            siteName = siteURL?.host ?? signInURL.host ?? "Site"
        }
        supportedPostTypes = config.resolvedPostTypes
        syndicateTargets = config.syndicateTo
        supportedVisibilities = config.visibility
    }
}

public extension Array where Element == Account {
    /// A single IndieAuth profile can authorize multiple independent connections.
    mutating func storeConnection(_ account: Account) {
        if let index = firstIndex(where: { $0.id == account.id }) {
            let previous = self[index]
            self[index] = account
            self[index].serverAlias = previous.serverAlias
            self[index].siteAliases = previous.siteAliases
        } else {
            append(account)
        }
    }
}

public struct IndieAuthClientConfig: Sendable, Codable, Equatable, Hashable {
    public enum CallbackMode: String, Sendable, Codable, CaseIterable, Identifiable {
        case loopback
        case universalLink

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .loopback: "Local Loopback (127.0.0.1)"
            case .universalLink: "HTTPS Universal Link"
            }
        }
    }

    public var mode: CallbackMode
    public var universalLinkClientID: String
    public var universalLinkRedirectURI: String
    public var customScheme: String

    public init(
        mode: CallbackMode = .loopback,
        universalLinkClientID: String = "",
        universalLinkRedirectURI: String = "",
        customScheme: String = "mpcms-studio"
    ) {
        self.mode = mode
        self.universalLinkClientID = universalLinkClientID
        self.universalLinkRedirectURI = universalLinkRedirectURI
        self.customScheme = customScheme
    }

    public var validatedUniversalLink: (clientID: URL, redirectURI: URL, host: String, path: String)? {
        guard
            let clientComponents = URLComponents(string: universalLinkClientID.trimmingCharacters(in: .whitespacesAndNewlines)),
            let redirectComponents = URLComponents(string: universalLinkRedirectURI.trimmingCharacters(in: .whitespacesAndNewlines)),
            clientComponents.scheme?.lowercased() == "https",
            redirectComponents.scheme?.lowercased() == "https",
            clientComponents.user == nil, clientComponents.password == nil, clientComponents.fragment == nil,
            redirectComponents.user == nil, redirectComponents.password == nil, redirectComponents.fragment == nil,
            !IndieAuthDiscovery.hasDotSegments(in: clientComponents.path),
            !IndieAuthDiscovery.hasDotSegments(in: redirectComponents.path),
            let clientHost = clientComponents.host?.lowercased(), !clientHost.isEmpty,
            let redirectHost = redirectComponents.host?.lowercased(), !redirectHost.isEmpty,
            clientHost == redirectHost,
            clientComponents.port == redirectComponents.port,
            let clientURL = clientComponents.url,
            let redirectURL = redirectComponents.url
        else {
            return nil
        }
        let path = redirectURL.path.isEmpty ? "/" : redirectURL.path
        return (clientURL, redirectURL, redirectHost, path)
    }

    public var isUniversalLinkConfigured: Bool {
        validatedUniversalLink != nil
    }
}
