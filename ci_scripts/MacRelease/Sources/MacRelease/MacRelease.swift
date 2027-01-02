import CryptoKit
import Foundation

private extension Data {
    var base64URL: String {
        base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }
}

struct AppleAPI {
    let issuer: String
    let keyID: String
    let key: P256.Signing.PrivateKey

    init(environment: [String: String]) throws {
        guard let issuer = environment["ASC_ISSUER_ID"], !issuer.isEmpty,
              let id = environment["ASC_KEY_ID"], !id.isEmpty,
              let pem = environment["ASC_PRIVATE_KEY"],
              let key = try? P256.Signing.PrivateKey(pemRepresentation: pem.trimmingCharacters(in: .whitespacesAndNewlines))
        else { throw ReleaseError.missingCredentials }
        self.issuer = issuer
        self.keyID = id
        self.key = key
    }

    func token(for path: String) throws -> String {
        let now = Int(Date.now.timeIntervalSince1970)
        let header = ["alg": "ES256", "kid": keyID, "typ": "JWT"]
        let claims: [String: Any] = [
            "iss": issuer, "aud": "appstoreconnect-v1", "iat": now, "exp": now + 120,
            "scope": ["GET /v1/\(path)"],
        ]
        let unsigned = try JSONSerialization.data(withJSONObject: header).base64URL + "."
            + JSONSerialization.data(withJSONObject: claims).base64URL
        return try unsigned + "." + key.signature(for: Data(unsigned.utf8)).rawRepresentation.base64URL
    }

    func get(_ path: String) async throws -> Data {
        guard let url = URL(string: "https://api.appstoreconnect.apple.com/v1/\(path)") else {
            throw ReleaseError.invalidInput
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(try token(for: path))", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request, delegate: NoRedirects())
        guard let http = response as? HTTPURLResponse else { throw ReleaseError.invalidResponse }
        guard http.statusCode == 200 else { throw ReleaseError.appleHTTP(http.statusCode) }
        return data
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

@main
enum MacRelease {
    static func main() async {
        do {
            let args = CommandLine.arguments
            guard args.count == 4, args[2].wholeMatch(of: /[0-9a-f]{40}/) != nil else {
                throw ReleaseError.invalidInput
            }
            let selector = try XcodeCloud.BuildSelector(args[1])
            let api = try AppleAPI(environment: ProcessInfo.processInfo.environment)
            let (number, archive) = try await XcodeCloud(get: api.get).archive(build: selector, commit: args[2])
            guard let url = archive.downloadUrl else { throw ReleaseError.invalidDownload }
            // The signed artifact URL authorizes this download. Never attach the API token.
            let (file, response) = try await URLSession.shared.download(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https",
                  try file.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) == archive.fileSize
            else { throw ReleaseError.downloadFailed }
            try FileManager.default.moveItem(at: file, to: URL(filePath: args[3]))
            try String(number).write(to: URL(filePath: args[3] + ".build"), atomically: true, encoding: .utf8)
        } catch {
            // Foundation errors can include the temporary signed download URL.
            let reason = (error as? ReleaseError).map { String(describing: $0) }
                ?? (error is DecodingError ? "unexpected Apple API response" : "network or file error")
            print("Xcode Cloud archive retrieval failed: \(reason)")
            exit(1)
        }
    }
}
