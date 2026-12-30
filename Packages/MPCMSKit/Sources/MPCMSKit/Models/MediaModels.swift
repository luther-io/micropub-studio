import Foundation

public struct MediaVariant: Sendable, Codable, Equatable, Hashable {
    public let url: URL
    public let width: Int
    public let height: Int

    public init(url: URL, width: Int, height: Int) {
        self.url = url
        self.width = width
        self.height = height
    }
}

public struct MediaExif: Sendable, Codable, Equatable, Hashable {
    public let make: String?
    public let model: String?
    public let lens: String?
    public let focalLengthMm: Double?
    public let aperture: Double?
    public let shutterSpeed: String?
    public let iso: Int?
    public let capturedAt: String?
    public let tzOffset: String?

    public init(
        make: String? = nil,
        model: String? = nil,
        lens: String? = nil,
        focalLengthMm: Double? = nil,
        aperture: Double? = nil,
        shutterSpeed: String? = nil,
        iso: Int? = nil,
        capturedAt: String? = nil,
        tzOffset: String? = nil
    ) {
        self.make = make
        self.model = model
        self.lens = lens
        self.focalLengthMm = focalLengthMm
        self.aperture = aperture
        self.shutterSpeed = shutterSpeed
        self.iso = iso
        self.capturedAt = capturedAt
        self.tzOffset = tzOffset
    }

    public var cameraDescription: String? {
        let parts = [make, model]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        if parts.count == 2, parts[1].localizedCaseInsensitiveContains(parts[0]) {
            return parts[1]
        }
        return parts.joined(separator: " ")
    }

    public var exposureSummary: String? {
        var parts: [String] = []
        if let focal = focalLengthMm {
            parts.append(focal.rounded() == focal ? "\(Int(focal)) mm" : String(format: "%.1f mm", focal))
        }
        if let aperture {
            parts.append(String(format: "f/%.1f", aperture))
        }
        if let shutter = shutterSpeed, !shutter.isEmpty {
            parts.append("\(shutter) s")
        }
        if let iso {
            parts.append("ISO \(iso)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

public struct MediaLocation: Sendable, Codable, Equatable, Hashable {
    public static let openStreetMapCopyrightURL = URL(string: "https://www.openstreetmap.org/copyright")!

    public let city: String?
    public let region: String?
    public let country: String?
    public let countryCode: String?
    public let attribution: String?

    public init(
        city: String? = nil,
        region: String? = nil,
        country: String? = nil,
        countryCode: String? = nil,
        attribution: String? = nil
    ) {
        self.city = city
        self.region = region
        self.country = country
        self.countryCode = countryCode
        self.attribution = attribution
    }

    public var displayName: String {
        [city, region, country]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    public var attributionText: String {
        let text = attribution?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text?.isEmpty == false ? text! : "© OpenStreetMap contributors")
    }
}

public struct MediaRights: Sendable, Codable, Equatable, Hashable {
    public let creator: String?
    public let copyrightNotice: String?
    public let licenseUrl: URL?
    public let sourceUrl: URL?

    public init(
        creator: String? = nil,
        copyrightNotice: String? = nil,
        licenseUrl: URL? = nil,
        sourceUrl: URL? = nil
    ) {
        self.creator = creator
        self.copyrightNotice = copyrightNotice
        self.licenseUrl = licenseUrl
        self.sourceUrl = sourceUrl
    }
}

public enum VideoProcessingStatus: String, Sendable, Codable, Equatable, Hashable {
    case processing
    case ready
    case failed

    public var displayName: String {
        switch self {
        case .processing: "Processing"
        case .ready: "Ready"
        case .failed: "Failed"
        }
    }
}

public struct MediaAsset: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let url: URL
    public let published: Date
    public let name: String
    public let contentType: String
    public let size: Int
    public let width: Int?
    public let height: Int?
    public let variants: [String: MediaVariant]
    public let exif: MediaExif?
    public let location: MediaLocation?
    public let rights: MediaRights?
    public let status: VideoProcessingStatus?
    public let duration: Double?

    public var id: String { url.absoluteString }

    public var isVideo: Bool {
        contentType.lowercased().hasPrefix("video/") || status != nil
    }

    public var thumbnailURL: URL? {
        if let v480 = variants["480"]?.url { return v480 }
        if let v960 = variants["960"]?.url { return v960 }
        if let first = variants.values.first?.url { return first }
        return isVideo ? nil : url
    }

    public var displayURL: URL {
        if isVideo { return url }
        return variants["1200"]?.url ?? variants["960"]?.url ?? url
    }

    public var formattedDuration: String? {
        guard let duration, duration.isFinite, duration >= 0 else { return nil }
        let totalSeconds = Int(duration.rounded())
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    enum CodingKeys: String, CodingKey {
        case url, published, name, size, width, height, variants, exif, location, rights, status, duration
        case contentType = "content-type"
    }

    public init(
        url: URL,
        published: Date,
        name: String,
        contentType: String,
        size: Int,
        width: Int? = nil,
        height: Int? = nil,
        variants: [String: MediaVariant] = [:],
        exif: MediaExif? = nil,
        location: MediaLocation? = nil,
        rights: MediaRights? = nil,
        status: VideoProcessingStatus? = nil,
        duration: Double? = nil
    ) {
        self.url = url
        self.published = published
        self.name = name
        self.contentType = contentType
        self.size = size
        self.width = width
        self.height = height
        self.variants = variants
        self.exif = exif
        self.location = location
        self.rights = rights
        self.status = status
        self.duration = duration
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.url = try c.decode(URL.self, forKey: .url)
        let publishedRaw = try c.decodeIfPresent(String.self, forKey: .published)
        self.published = ISO8601DateParser.parse(publishedRaw) ?? Date()
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? url.lastPathComponent
        self.contentType = try c.decodeIfPresent(String.self, forKey: .contentType)
            ?? Self.inferredContentType(for: url)
        self.size = try c.decodeIfPresent(Int.self, forKey: .size) ?? 0
        self.width = try c.decodeIfPresent(Int.self, forKey: .width)
        self.height = try c.decodeIfPresent(Int.self, forKey: .height)
        self.variants = try c.decodeIfPresent([String: MediaVariant].self, forKey: .variants) ?? [:]
        self.exif = try c.decodeIfPresent(MediaExif.self, forKey: .exif)
        self.location = try c.decodeIfPresent(MediaLocation.self, forKey: .location)
        self.rights = try c.decodeIfPresent(MediaRights.self, forKey: .rights)
        self.status = try c.decodeIfPresent(VideoProcessingStatus.self, forKey: .status)
        self.duration = try c.decodeIfPresent(Double.self, forKey: .duration)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(url, forKey: .url)
        try c.encode(ISO8601DateParser.format(published), forKey: .published)
        try c.encode(name, forKey: .name)
        try c.encode(contentType, forKey: .contentType)
        try c.encode(size, forKey: .size)
        try c.encodeIfPresent(width, forKey: .width)
        try c.encodeIfPresent(height, forKey: .height)
        try c.encode(variants, forKey: .variants)
        try c.encodeIfPresent(exif, forKey: .exif)
        try c.encodeIfPresent(location, forKey: .location)
        try c.encodeIfPresent(rights, forKey: .rights)
        try c.encodeIfPresent(status, forKey: .status)
        try c.encodeIfPresent(duration, forKey: .duration)
    }
    private static func inferredContentType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "webp": "image/webp"
        case "gif": "image/gif"
        case "avif": "image/avif"
        case "mp4", "m4v": "video/mp4"
        case "mov": "video/quicktime"
        default: "application/octet-stream"
        }
    }
}

public struct MediaSourceResponse: Sendable, Codable, Equatable {
    public let items: [MediaAsset]
    public let paging: PagingInfo?

    public init(items: [MediaAsset], paging: PagingInfo? = nil) {
        self.items = items
        self.paging = paging
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.items = try c.decodeIfPresent([MediaAsset].self, forKey: .items) ?? []
        self.paging = try c.decodeIfPresent(PagingInfo.self, forKey: .paging)
    }
}

public extension MediaAsset {
    /// Returns posts that reference this media asset via `photos`, `videos`, or inline inside `content`,
    /// matching both the original URL and any responsive variant URLs.
    func matchingPosts(in posts: [MicropubPost]) -> [MicropubPost] {
        let allAssetURLs = [url] + variants.values.map(\.url)
        let candidateKeys = Set(allAssetURLs.map(Self.normalizedMediaKey))
        let candidatePaths = Set(
            allAssetURLs
                .map(\.path)
                .filter { !$0.isEmpty && $0 != "/" }
        )

        return posts.filter { post in
            let mediaURLs = post.photos.map(\.value) + post.videos.map(\.value)
            if mediaURLs.contains(where: { mediaURL in
                candidateKeys.contains(Self.normalizedMediaKey(mediaURL))
                    || candidatePaths.contains(mediaURL.path)
            }) {
                return true
            }
            if !post.content.isEmpty {
                for key in candidateKeys where post.content.contains(key) {
                    return true
                }
                for path in candidatePaths where post.content.contains(path) {
                    return true
                }
            }
            return false
        }
    }

    private static func normalizedMediaKey(_ url: URL) -> String {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            return url.absoluteString
        }
        comps.query = nil
        comps.fragment = nil
        comps.scheme = comps.scheme?.lowercased()
        comps.host = comps.host?.lowercased()
        return comps.url?.absoluteString ?? url.absoluteString
    }
}
