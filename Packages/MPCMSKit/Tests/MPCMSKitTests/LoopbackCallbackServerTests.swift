import Foundation
import Testing
@testable import MPCMSKit

@Suite("Loopback Callback Server")
struct LoopbackCallbackServerTests {
    @Test("Parses GET callback request line with query parameters")
    func parseCallbackRequest() {
        let raw = "GET /callback?code=xyz&state=s1&iss=https%3A%2F%2Fcms.example.com%2Fsites%2Fmain HTTP/1.1\r\nHost: 127.0.0.1:51234\r\n\r\n"
        let parsed = LoopbackHTTPParser.parseRequestLine(Data(raw.utf8))
        #expect(parsed?.method == "GET")
        #expect(parsed?.path == "/callback")
        #expect(parsed?.query == "code=xyz&state=s1&iss=https%3A%2F%2Fcms.example.com%2Fsites%2Fmain")
    }

    @Test("Builds 302 redirect response to custom URL scheme")
    func buildRedirectResponse() {
        let data = LoopbackHTTPParser.buildRedirectResponse(
            customScheme: "mpcms-studio",
            query: "code=abc&state=123"
        )
        let text = String(data: data, encoding: .utf8) ?? ""
        #expect(text.hasPrefix("HTTP/1.1 302 Found\r\n"))
        #expect(text.contains("Location: mpcms-studio://auth-callback?code=abc&state=123\r\n"))
        #expect(text.contains("Cache-Control: no-store\r\n"))
    }

    @Test("Builds 404 error response cleanly")
    func buildErrorResponse() {
        let data = LoopbackHTTPParser.buildErrorResponse(status: "404 Not Found", body: "Not found")
        let text = String(data: data, encoding: .utf8) ?? ""
        #expect(text.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
        #expect(text.hasSuffix("\r\n\r\nNot found"))
    }

    @Test("Rejects HTTP response splitting via bare LF/CR and validates custom scheme")
    func rejectsResponseSplittingAndInvalidScheme() {
        let injectedRequest = "GET /callback?code=a\nSet-Cookie: evil=1 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        #expect(LoopbackHTTPParser.parseRequestLine(Data(injectedRequest.utf8)) == nil)

        let badRedirect = LoopbackHTTPParser.buildRedirectResponse(
            customScheme: "mpcms-studio",
            query: "code=1\r\nX-Injected: yes"
        )
        let badText = String(data: badRedirect, encoding: .utf8) ?? ""
        #expect(badText.hasPrefix("HTTP/1.1 400 Bad Request"))
        #expect(!badText.contains("X-Injected"))

        #expect(LoopbackHTTPParser.isValidScheme("mpcms-studio"))
        #expect(!LoopbackHTTPParser.isValidScheme("javascript:\r\nLocation:evil"))
        #expect(!LoopbackHTTPParser.isValidScheme("123invalid"))
    }
}
