#if os(macOS)
import Foundation

public struct MacVersion: Comparable, Sendable, CustomStringConvertible {
    private let components: [Int]

    public init?(version: String, build: String) {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers: [Int] = []
        for part in parts + [Substring(build)] {
            guard let number = Int(part), number >= 0, String(number) == part else { return nil }
            numbers.append(number)
        }
        components = numbers
    }

    public var description: String {
        "\(components[0]).\(components[1]).\(components[2]) (\(components[3]))"
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}

public enum MacUpdate: Sendable, Equatable {
    case noRelease
    case current
    case available(version: MacVersion, notes: String, download: URL)

    public enum Failure: LocalizedError {
        case invalidRelease, missingArchive, rateLimited, unavailable

        public var errorDescription: String? {
            switch self {
            case .invalidRelease: "Studio couldn’t read the latest release on GitHub."
            case .missingArchive: "The latest release has no matching Mac download."
            case .rateLimited: "GitHub is limiting update checks. Please try again later."
            case .unavailable: "GitHub couldn’t complete the update check. Please try again later."
            }
        }
    }

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let state: String
            let browserDownloadUrl: String
        }

        let tagName: String
        let draft: Bool
        let prerelease: Bool
        let publishedAt: String?
        let body: String?
        let assets: [Asset]
    }

    private static let repository = "luther-io/micropub-studio"
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config)
    }()

    public static func check(installed: MacVersion) async throws -> Self {
        try await check(installed: installed, session: session)
    }

    static func check(installed: MacVersion, session: URLSession) async throws -> Self {
        let endpoint = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("MicropubStudio", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == endpoint else {
            throw Failure.invalidRelease
        }
        switch http.statusCode {
        case 404: return .noRelease
        case 429: throw Failure.rateLimited
        case 403 where http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0":
            throw Failure.rateLimited
        case 200: break
        default: throw Failure.unavailable
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let release = try? decoder.decode(Release.self, from: data) else {
            throw Failure.invalidRelease
        }
        guard !release.draft, !release.prerelease, release.publishedAt != nil else { return .noRelease }
        let suffix = release.tagName.dropFirst()
        let parts = suffix.split(separator: "-", omittingEmptySubsequences: false)
        guard release.tagName.first == "v", parts.count == 2,
              let version = MacVersion(version: String(parts[0]), build: String(parts[1])) else {
            throw Failure.invalidRelease
        }
        guard version > installed else { return .current }

        // Only open the canonical download for this repository and exact build.
        let name = "MicropubStudio-\(suffix).zip"
        let path = "https://github.com/\(repository)/releases/download/\(release.tagName)/\(name)"
        guard release.assets.contains(where: {
            $0.state == "uploaded" && $0.name == name && $0.browserDownloadUrl == path
        }), let url = URL(string: path) else { throw Failure.missingArchive }
        return .available(version: version, notes: release.body ?? "", download: url)
    }
}
#endif
