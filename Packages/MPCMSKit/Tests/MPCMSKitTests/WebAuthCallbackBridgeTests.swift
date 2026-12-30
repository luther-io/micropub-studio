import Dispatch
import Foundation
import Testing
@testable import MPCMSKit

@Suite("WebAuthCallbackBridge")
struct WebAuthCallbackBridgeTests {
    private static let canceledDomain = "com.apple.AuthenticationServices.WebAuthenticationSession"
    private static let canceledCode = 1

    @Test("Delivers callback URL safely when invoked from a background queue inside a @MainActor caller")
    @MainActor
    func deliversCallbackURLFromBackgroundQueue() async throws {
        let expected = URL(string: "mpcms-studio://auth-callback?code=abc&state=xyz")!
        let actual: URL = try await withCheckedThrowingContinuation { continuation in
            let handler = WebAuthCallbackBridge.makeCompletionHandler(
                resuming: continuation,
                canceledErrorDomain: Self.canceledDomain,
                canceledErrorCode: Self.canceledCode
            )
            DispatchQueue.global(qos: .userInitiated).async {
                #expect(!Thread.isMainThread)
                handler(expected, nil)
            }
        }
        #expect(actual == expected)
    }

    @Test("Maps matching cancellation error to IndieAuthError.cancelled from a background queue")
    @MainActor
    func mapsCanceledErrorFromBackgroundQueue() async {
        await #expect(throws: IndieAuthError.cancelled) {
            let _: URL = try await withCheckedThrowingContinuation { continuation in
                let handler = WebAuthCallbackBridge.makeCompletionHandler(
                    resuming: continuation,
                    canceledErrorDomain: Self.canceledDomain,
                    canceledErrorCode: Self.canceledCode
                )
                DispatchQueue.global(qos: .userInitiated).async {
                    let canceled = NSError(domain: Self.canceledDomain, code: Self.canceledCode)
                    handler(nil, canceled)
                }
            }
        }
    }

    @Test("Throws IndieAuthError.missingAuthorizationCode when both URL and error are nil")
    @MainActor
    func throwsMissingAuthorizationCodeWhenNil() async {
        await #expect(throws: IndieAuthError.missingAuthorizationCode) {
            let _: URL = try await withCheckedThrowingContinuation { continuation in
                let handler = WebAuthCallbackBridge.makeCompletionHandler(
                    resuming: continuation,
                    canceledErrorDomain: Self.canceledDomain,
                    canceledErrorCode: Self.canceledCode
                )
                DispatchQueue.global(qos: .userInitiated).async {
                    handler(nil, nil)
                }
            }
        }
    }

    @Test("Propagates non-cancellation errors intact from a background queue")
    @MainActor
    func propagatesOtherErrors() async {
        let underlying = NSError(domain: "io.luther.test", code: 42)
        do {
            let _: URL = try await withCheckedThrowingContinuation { continuation in
                let handler = WebAuthCallbackBridge.makeCompletionHandler(
                    resuming: continuation,
                    canceledErrorDomain: Self.canceledDomain,
                    canceledErrorCode: Self.canceledCode
                )
                DispatchQueue.global(qos: .userInitiated).async {
                    handler(nil, underlying)
                }
            }
            Issue.record("Expected error to be thrown")
        } catch let nsError as NSError {
            #expect(nsError.domain == "io.luther.test")
            #expect(nsError.code == 42)
        }
    }

    @Test("Ignores duplicate invocations across concurrent background queues")
    @MainActor
    func ignoresDuplicateInvocations() async throws {
        let expected = URL(string: "mpcms-studio://auth-callback?code=first")!
        let duplicate = URL(string: "mpcms-studio://auth-callback?code=second")!
        let actual: URL = try await withCheckedThrowingContinuation { continuation in
            let handler = WebAuthCallbackBridge.makeCompletionHandler(
                resuming: continuation,
                canceledErrorDomain: Self.canceledDomain,
                canceledErrorCode: Self.canceledCode
            )
            DispatchQueue.global(qos: .userInitiated).async {
                handler(expected, nil)
                handler(duplicate, nil)
                handler(nil, NSError(domain: Self.canceledDomain, code: Self.canceledCode))
            }
        }
        #expect(actual == expected)
    }
}
