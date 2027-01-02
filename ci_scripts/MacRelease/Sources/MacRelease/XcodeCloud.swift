import Foundation

enum ReleaseError: Error, Equatable {
    case missingCredentials, invalidInput, invalidResponse, appleHTTP(Int)
    case buildNotFound, buildMismatch, incompleteList, missingOrAmbiguousArchive
    case invalidDownload, downloadFailed
}

struct XcodeCloud {
    let get: (String) async throws -> Data

    private struct Resource<Attributes: Decodable>: Decodable {
        let id: String
        let attributes: Attributes
    }

    private struct Reference: Decodable {
        let id: String
    }

    private struct Product: Decodable {
        let data: Reference
    }

    private struct Builds: Decodable {
        struct Run: Decodable {
            struct Attributes: Decodable {
                struct Commit: Decodable { let commitSha: String }
                let number: Int
                let sourceCommit: Commit?
                let isPullRequestBuild: Bool
                let completionStatus: String?
            }
            struct Relationships: Decodable {
                struct Branch: Decodable { let data: Reference? }
                let sourceBranchOrTag: Branch?
            }
            let id: String
            let attributes: Attributes
            let relationships: Relationships?
        }
        struct GitRef: Decodable {
            let name: String
            let kind: String
        }
        let data: [Run]
        let included: [Resource<GitRef>]?
    }

    private struct Page<Attributes: Decodable>: Decodable {
        struct Links: Decodable { let next: String? }
        let data: [Resource<Attributes>]
        let links: Links
    }

    private struct Action: Decodable {
        let actionType: String
        let completionStatus: String?
    }

    struct Artifact: Decodable {
        let fileType: String
        let downloadUrl: URL?
        let fileSize: Int64?
    }

    private func page<T: Decodable>(_ path: String) async throws -> [Resource<T>] {
        let page = try JSONDecoder().decode(Page<T>.self, from: await get(path + "?limit=200"))
        guard page.links.next == nil else { throw ReleaseError.incompleteList }
        return page.data
    }

    enum BuildSelector {
        case number(Int)
        case run(UUID)

        init(_ value: String) throws {
            if let number = Int(value), number > 0, String(number) == value {
                self = .number(number)
            } else if let match = value.wholeMatch(of: #/https://appstoreconnect\.apple\.com/teams/([0-9a-fA-F-]+)/apps/6854243007/ci/builds/([0-9a-fA-F-]+)/?/#),
                      UUID(uuidString: String(match.1)) != nil, let run = UUID(uuidString: String(match.2)) {
                // Never fetch an event-supplied URL. Resolve the run within Studio's Apple product.
                self = .run(run)
            } else {
                throw ReleaseError.invalidInput
            }
        }
    }

    func archive(build: BuildSelector, commit: String) async throws -> (number: Int, artifact: Artifact) {
        let decoder = JSONDecoder()
        let product = try decoder.decode(Product.self, from: await get("apps/6854243007/ciProduct"))
        let path = "ciProducts/\(product.data.id)/buildRuns?sort=-number&limit=200&include=sourceBranchOrTag"
        let builds = try decoder.decode(Builds.self, from: await get(path))
        let matches = builds.data.filter { run in
            switch build {
            case .number(let number): run.attributes.number == number
            case .run(let id): UUID(uuidString: run.id) == id
            }
        }
        guard matches.count == 1, let run = matches.first else { throw ReleaseError.buildNotFound }
        guard run.attributes.number > 0, run.attributes.completionStatus == "SUCCEEDED",
              !run.attributes.isPullRequestBuild,
              run.attributes.sourceCommit?.commitSha == commit,
              let ref = run.relationships?.sourceBranchOrTag?.data,
              let branch = builds.included?.first(where: { $0.id == ref.id })?.attributes,
              branch.kind == "BRANCH", branch.name == "main" else { throw ReleaseError.buildMismatch }

        let actions: [Resource<Action>] = try await page("ciBuildRuns/\(run.id)/actions")
        var archives = [Artifact]()
        for action in actions where action.attributes.actionType == "ARCHIVE"
            && action.attributes.completionStatus == "SUCCEEDED" {
            let artifacts: [Resource<Artifact>] = try await page("ciBuildActions/\(action.id)/artifacts")
            archives += artifacts.map(\.attributes).filter { $0.fileType == "STAPLED_NOTARIZED_ARCHIVE" }
        }
        guard archives.count == 1, let archive = archives.first else {
            throw ReleaseError.missingOrAmbiguousArchive
        }
        guard let url = archive.downloadUrl, url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil, (archive.fileSize ?? 0) > 0 else {
            throw ReleaseError.invalidDownload
        }
        return (run.attributes.number, archive)
    }
}
