#if os(macOS)
import Foundation
import Testing
@testable import MPCMSKit

@Suite("MacUpdate")
struct MacUpdateTests {
    private let installed = MacVersion(version: "0.1.0", build: "17")!
    private let download = "https://github.com/luther-io/micropub-studio/releases/download/v0.1.0-18/MicropubStudio-0.1.0-18.zip"

    private var fixture: String {
        """
        {"tag_name":"v0.1.0-18","draft":false,"prerelease":false,
         "published_at":"2027-01-02T00:00:00Z","body":"New features",
         "assets":[{"name":"MicropubStudio-0.1.0-18.zip","state":"uploaded","browser_download_url":"\(download)"}]}
        """
    }

    private func check(_ json: String, status: Int = 200) async throws -> MacUpdate {
        let session = MockURLProtocol.makeSession { request, _ in
            #expect(request.url?.absoluteString == "https://api.github.com/repos/luther-io/micropub-studio/releases/latest")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            return (makeHTTPResponse(url: request.url!, statusCode: status), Data(json.utf8))
        }
        return try await MacUpdate.check(installed: installed, session: session)
    }

    @Test("Compares numeric version components before build number")
    func ordering() {
        #expect(MacVersion(version: "0.1.0", build: "9")! < installed)
        #expect(installed < MacVersion(version: "0.1.0", build: "100")!)
        #expect(installed < MacVersion(version: "0.1.1", build: "1")!)
        #expect(MacVersion(version: "0.2.9", build: "99")! < MacVersion(version: "0.10.0", build: "1")!)
        #expect(MacVersion(version: "1.0", build: "18") == nil)
        #expect(MacVersion(version: "0.1.0", build: "18-beta") == nil)
        #expect(installed.description == "0.1.0 (17)")
    }

    @Test("A higher build of the same version offers notes and an exact ZIP")
    func available() async throws {
        let expected = MacUpdate.available(version: MacVersion(version: "0.1.0", build: "18")!,
                                           notes: "New features", download: URL(string: download)!)
        #expect(try await check(fixture) == expected)
    }

    @Test("Equal and older builds offer no download", arguments: ["0.1.0-17", "0.1.0-9", "0.0.9-999"])
    func current(_ suffix: String) async throws {
        #expect(try await check(fixture.replacing("0.1.0-18", with: suffix)) == .current)
    }

    @Test("No public release, drafts and prereleases are distinct from being up to date")
    func unpublished() async throws {
        #expect(try await check("{}", status: 404) == .noRelease)
        for field in ["draft", "prerelease"] {
            #expect(try await check(fixture.replacing("\"\(field)\":false", with: "\"\(field)\":true")) == .noRelease)
        }
        #expect(try await check(fixture.replacing("\"2027-01-02T00:00:00Z\"", with: "null")) == .noRelease)
    }

    @Test("Rejects missing, unfinished, mismatched and external assets")
    func missingArchive() async {
        for json in [
            fixture.replacing("uploaded", with: "starter"),
            fixture.replacing("MicropubStudio-", with: "other-"),
            fixture.replacing(download, with: "https://example.org/app.zip"),
            fixture.replacing(download, with: download.replacing("-18", with: "-17")),
        ] {
            await #expect(throws: MacUpdate.Failure.missingArchive) { try await check(json) }
        }
    }

    @Test("Malformed data, HTTP failures and network failures don’t claim success")
    func errors() async {
        await #expect(throws: MacUpdate.Failure.invalidRelease) { try await check("{") }
        await #expect(throws: MacUpdate.Failure.invalidRelease) {
            try await check(fixture.replacing("v0.1.0-18", with: "v0.1.0-18-rc"))
        }
        await #expect(throws: MacUpdate.Failure.rateLimited) { try await check("{}", status: 429) }
        await #expect(throws: MacUpdate.Failure.unavailable) { try await check("{}", status: 503) }
        let offline = MockURLProtocol.makeSession { _, _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: URLError.self) { try await MacUpdate.check(installed: installed, session: offline) }
    }
}
#endif
