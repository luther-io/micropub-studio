import Foundation

public enum SecureRedirectPolicy {
    public static func isHTTPOrHTTPS(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// Evaluates an HTTP redirect to prevent Bearer token exfiltration across origins or HTTPS→HTTP downgrades.
    /// Returns `nil` (canceling redirect) if an authenticated request redirects to a different origin,
    /// downgrades from `https` to `http`, or uses a non-HTTP(S) scheme.
    public static func sanitizedRedirectRequest(
        originalURL: URL?,
        originalRequest: URLRequest? = nil,
        newRequest: URLRequest
    ) -> URLRequest? {
        guard let targetURL = newRequest.url, isHTTPOrHTTPS(targetURL) else {
            return nil
        }
        let hadAuth =
            newRequest.value(forHTTPHeaderField: "Authorization") != nil
            || originalRequest?.value(forHTTPHeaderField: "Authorization") != nil

        if let originalURL {
            // Never allow an HTTPS request to downgrade to cleartext HTTP.
            if originalURL.scheme?.lowercased() == "https",
               targetURL.scheme?.lowercased() != "https"
            {
                return nil
            }
            if hadAuth {
                func destinations(_ url: URL) -> [URLQueryItem] {
                    URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems?
                        .filter { $0.name == "mp-destination" } ?? []
                }
                guard IndieAuthDiscovery.hasSameOrigin(originalURL, targetURL),
                      destinations(originalURL) == destinations(targetURL) else { return nil }
                if let method = originalRequest?.httpMethod, method != newRequest.httpMethod {
                    return nil
                }
            }
        } else if hadAuth {
            return nil
        }
        return newRequest
    }
}

public final class SecureRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    public override init() {
        super.init()
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let allowed = SecureRedirectPolicy.sanitizedRedirectRequest(
            originalURL: task.originalRequest?.url,
            originalRequest: task.originalRequest,
            newRequest: request
        )
        completionHandler(allowed)
    }
}

public enum SecureURLSession {
    public static let shared: URLSession = {
        let config = URLSessionConfiguration.default
        return URLSession(configuration: config, delegate: SecureRedirectDelegate(), delegateQueue: nil)
    }()
}
