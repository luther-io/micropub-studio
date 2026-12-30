import Foundation

public struct MicropubDestination: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let uid: String
    public let name: String

    public var id: String { uid }

    public init(uid: String, name: String) {
        self.uid = uid
        self.name = name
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
    public var meURL: URL
    public var siteURL: URL
    public var micropubEndpoint: URL
    public var mediaEndpoint: URL?
    public var tokenEndpoint: URL
    public var revocationEndpoint: URL?
    public var scopes: [String]
    public var supportedPostTypes: [PostType]
    public var destinations: [MicropubDestination]
    public var syndicateTargets: [SyndicateTarget]

    public init(
        id: UUID = UUID(),
        siteName: String,
        meURL: URL,
        siteURL: URL,
        micropubEndpoint: URL,
        mediaEndpoint: URL? = nil,
        tokenEndpoint: URL,
        revocationEndpoint: URL? = nil,
        scopes: [String],
        supportedPostTypes: [PostType] = [.article, .note, .photo, .bookmark, .reply],
        destinations: [MicropubDestination] = [],
        syndicateTargets: [SyndicateTarget] = []
    ) {
        self.id = id
        self.siteName = siteName
        self.meURL = meURL
        self.siteURL = siteURL
        self.micropubEndpoint = micropubEndpoint
        self.mediaEndpoint = mediaEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.revocationEndpoint = revocationEndpoint
        self.scopes = scopes
        self.supportedPostTypes = supportedPostTypes
        self.destinations = destinations
        self.syndicateTargets = syndicateTargets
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

    public var isReadOnly: Bool {
        !canCreate && !canUpdate && !canDelete
    }

    public var primaryDestinationUID: String? {
        destinations.first?.uid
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
