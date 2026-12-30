import Foundation
import os

/// Bridges non-`@Sendable` Objective-C completion handlers (such as `ASWebAuthenticationSession.CompletionHandler`)
/// into Swift 6 structured concurrency without inheriting `@MainActor` isolation from the caller.
///
/// On macOS, `ASWebAuthenticationSession` invokes its completion handler on a background XPC queue.
/// Constructing that closure directly inside a `@MainActor` method causes Swift 6 to emit a runtime
/// `_swift_task_isCurrentExecutor` check (`BUG IN CLIENT OF LIBDISPATCH: Assertion failed: Block was
/// expected to execute on queue [com.apple.main-thread]`), aborting immediately when sign-in finishes.
public enum WebAuthCallbackBridge {
    /// Wraps a `CheckedContinuation<URL, Error>` in a non-isolated, `@Sendable`, one-shot completion closure
    /// safe to pass to Objective-C APIs that invoke their callback on arbitrary queues.
    public static func makeCompletionHandler(
        resuming continuation: CheckedContinuation<URL, Error>,
        canceledErrorDomain: String,
        canceledErrorCode: Int
    ) -> @Sendable (URL?, (any Error)?) -> Void {
        let resumed = OSAllocatedUnfairLock(initialState: false)
        return { callbackURL, error in
            let shouldResume = resumed.withLock { done -> Bool in
                if done { return false }
                done = true
                return true
            }
            guard shouldResume else { return }

            if let error {
                let nsError = error as NSError
                if nsError.domain == canceledErrorDomain,
                   nsError.code == canceledErrorCode
                {
                    continuation.resume(throwing: IndieAuthError.cancelled)
                } else {
                    continuation.resume(throwing: error)
                }
                return
            }

            guard let callbackURL else {
                continuation.resume(throwing: IndieAuthError.missingAuthorizationCode)
                return
            }
            continuation.resume(returning: callbackURL)
        }
    }
}
