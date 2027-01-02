import CryptoKit
import Foundation
import Testing
@testable import MacRelease

private let sha = String(repeating: "a", count: 40)

private func fixture(
    branch: String = "main", kind: String = "BRANCH", pullRequest: Bool = false,
    completion: String = "SUCCEEDED", copies: Int = 1, next: String = "null", scheme: String = "https"
) -> XcodeCloud {
    XcodeCloud { path in
        let json: String
        switch path {
        case "apps/6854243007/ciProduct":
            json = #"{"data":{"id":"studio"}}"#
        case "ciProducts/studio/buildRuns?sort=-number&limit=200&include=sourceBranchOrTag":
            json = """
            {"data":[{"id":"run","attributes":{"number":17,"isPullRequestBuild":\(pullRequest),
            "sourceCommit":{"commitSha":"\(sha)"},"completionStatus":"\(completion)"},
            "relationships":{"sourceBranchOrTag":{"data":{"id":"ref"}}}}],
            "included":[{"id":"ref","attributes":{"kind":"\(kind)","name":"\(branch)"}}]}
            """
        case "ciBuildRuns/run/actions?limit=200":
            json = """
            {"data":[{"id":"mac","attributes":{"actionType":"ARCHIVE","completionStatus":"SUCCEEDED"}},
            {"id":"test","attributes":{"actionType":"TEST","completionStatus":"SUCCEEDED"}}],"links":{}}
            """
        case "ciBuildActions/mac/artifacts?limit=200":
            let archive = """
            {"id":"zip","attributes":{"fileType":"STAPLED_NOTARIZED_ARCHIVE",
            "downloadUrl":"\(scheme)://example.org/stapled.zip","fileSize":341}}
            """
            let assets = [#"{"id":"raw","attributes":{"fileType":"ARCHIVE"}}"#]
                + Array(repeating: archive, count: copies)
            json = #"{"data":[\#(assets.joined(separator: ","))],"links":{"next":\#(next)}}"#
        default:
            Issue.record("Unexpected Apple request: \(path)")
            throw ReleaseError.invalidInput
        }
        return Data(json.utf8)
    }
}

@Test func matchesExactBuild() async throws {
    let archive = try await fixture().archive(build: 17, commit: sha)
    #expect(archive.downloadUrl?.absoluteString == "https://example.org/stapled.zip")
    #expect(archive.fileSize == 341)
}

@Test func rejectsWrongSource() async {
    await #expect(throws: ReleaseError.buildNotFound) { try await fixture().archive(build: 16, commit: sha) }
    await #expect(throws: ReleaseError.buildMismatch) { try await fixture().archive(build: 17, commit: "other") }
    for cloud in [fixture(branch: "feature"), fixture(kind: "TAG"), fixture(pullRequest: true),
                  fixture(completion: "FAILED")] {
        await #expect(throws: ReleaseError.buildMismatch) { try await cloud.archive(build: 17, commit: sha) }
    }
}

@Test func rejectsUnverifiedArtifacts() async {
    for copies in [0, 2] {
        await #expect(throws: ReleaseError.missingOrAmbiguousArchive) {
            try await fixture(copies: copies).archive(build: 17, commit: sha)
        }
    }
    await #expect(throws: ReleaseError.incompleteList) {
        try await fixture(next: #""https://example.org/more""#).archive(build: 17, commit: sha)
    }
    await #expect(throws: ReleaseError.invalidDownload) {
        try await fixture(scheme: "http").archive(build: 17, commit: sha)
    }
}

@Test func usesShortLivedReadOnlyAppleToken() throws {
    #expect(throws: ReleaseError.missingCredentials) { try AppleAPI(environment: [:]) }
    let key = P256.Signing.PrivateKey()
    let api = try AppleAPI(environment: [
        "ASC_ISSUER_ID": "issuer", "ASC_KEY_ID": "example", "ASC_PRIVATE_KEY": key.pemRepresentation,
    ])
    let token = try api.token(for: "ciBuildRuns/run/actions?limit=200")
    let parts = token.split(separator: ".")
    try #require(parts.count == 3)
    func decode(_ part: Substring) throws -> Data {
        var base64 = String(part).replacing("-", with: "+").replacing("_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        return try #require(Data(base64Encoded: base64))
    }
    let signature = try P256.Signing.ECDSASignature(rawRepresentation: decode(parts[2]))
    #expect(key.publicKey.isValidSignature(signature, for: Data(parts.prefix(2).joined(separator: ".").utf8)))
    let payload = try JSONSerialization.jsonObject(with: decode(parts[1])) as? [String: Any]
    #expect(payload?["scope"] as? [String] == ["GET /v1/ciBuildRuns/run/actions?limit=200"])
    let expiry = try #require(payload?["exp"] as? Int)
    let issued = try #require(payload?["iat"] as? Int)
    #expect(expiry - issued == 120)
}
