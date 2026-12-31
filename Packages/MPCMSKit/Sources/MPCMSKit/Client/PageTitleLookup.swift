import Foundation
import LinkPresentation
import Observation

/// Result of classifying a fetched HTML / OpenGraph page title (`read-later/ISC-9`).
public enum PageTitleFetchResult: Sendable, Equatable {
    case found(String)
    case siteNameOnly(String)
    case unavailable
    case cancelled
}

/// Filters fetched HTML / OpenGraph page titles so generic site names (such as `"X"`) or
/// interstitial walls are treated as no title (`read-later/ISC-9`).
public enum PageTitleFilter {
    private static let multiPartPublicSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk",
        "com.au", "net.au", "org.au",
        "co.jp", "ne.jp", "or.jp",
        "co.nz", "co.in", "com.br", "com.mx",
    ]

    private static let genericSiteTitles: Set<String> = [
        "x",
        "x (formerly twitter)",
        "twitter",
        "x / home",
        "home / x",
        "youtube",
        "instagram",
        "facebook",
        "linkedin",
        "reddit",
        "threads",
        "bluesky",
        "tiktok",
        "medium",
        "substack",
        "github",
        "hacker news",
        "wikipedia",
        "the new york times",
        "new york times",
        "the wall street journal",
        "wall street journal",
        "wsj",
        "the washington post",
        "washington post",
        "bloomberg",
        "financial times",
        "the atlantic",
        "the economist",
        "the new yorker",
        "just a moment...",
        "just a moment",
        "attention required! | cloudflare",
        "access denied",
        "403 forbidden",
        "404 not found",
        "sign in",
        "log in",
        "login",
        "subscribe to read",
        "robot or human?",
        "are you a robot?",
        "verify you are human",
        "please verify you are a human",
        "pardon our interruption",
        "access to this page has been denied",
        "human verification",
        "security check",
        "checking your browser",
        "one moment, please...",
        "page not found",
    ]

    /// Classifies a fetched page title into a usable headline, a site-name/interstitial-only title,
    /// or unavailable (blank/missing).
    public static func classify(_ rawTitle: String?, for url: URL) -> PageTitleFetchResult {
        guard let rawTitle else { return .unavailable }
        let collapsed = rawTitle
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return .unavailable }

        let lowered = collapsed.lowercased()
        if genericSiteTitles.contains(lowered) {
            return .siteNameOnly(collapsed)
        }

        let normalizedTitle = normalizeAlphanumeric(lowered)
        guard !normalizedTitle.isEmpty else { return .unavailable }

        if let host = url.host?.lowercased(), !host.isEmpty {
            let strippedHost = stripCommonSubdomain(host)
            let normalizedHost = normalizeAlphanumeric(strippedHost)
            if normalizedTitle == normalizedHost || normalizedTitle == normalizeAlphanumeric(host) {
                return .siteNameOnly(collapsed)
            }
            if let domainLabel = primaryDomainLabel(from: strippedHost),
               normalizedTitle == normalizeAlphanumeric(domainLabel)
            {
                return .siteNameOnly(collapsed)
            }
        }

        return .found(collapsed)
    }

    /// Returns a cleaned page title, or `nil` if the title is blank, an interstitial wall,
    /// or only the site's own name/domain.
    public static func usableTitle(_ rawTitle: String?, for url: URL) -> String? {
        if case .found(let title) = classify(rawTitle, for: url) {
            return title
        }
        return nil
    }

    private static func stripCommonSubdomain(_ host: String) -> String {
        for prefix in ["www.", "m.", "mobile.", "amp."] {
            if host.hasPrefix(prefix), host.count > prefix.count {
                return String(host.dropFirst(prefix.count))
            }
        }
        return host
    }

    private static func primaryDomainLabel(from host: String) -> String? {
        let parts = host.split(separator: ".").map(String.init)
        guard parts.count >= 2 else { return parts.first }
        if parts.count >= 3 {
            let lastTwo = "\(parts[parts.count - 2]).\(parts[parts.count - 1])"
            if multiPartPublicSuffixes.contains(lastTwo) {
                return parts[parts.count - 3]
            }
        }
        return parts[parts.count - 2]
    }

    private static func normalizeAlphanumeric(_ input: String) -> String {
        String(input.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}

public protocol PageTitleProvider: Sendable {
    @MainActor
    func fetchTitle(for url: URL) async throws -> String?
}

/// Fetches page titles on-device via `LinkPresentation`.
/// Always allocates a brand-new `LPMetadataProvider` per URL because each instance works only once.
public struct LinkPresentationTitleProvider: PageTitleProvider {
    public init() {}

    @MainActor
    public func fetchTitle(for url: URL) async throws -> String? {
        let provider = LPMetadataProvider()
        provider.shouldFetchSubresources = false
        provider.timeout = 8
        let metadata = try await provider.startFetchingMetadata(for: url)
        return metadata.title
    }
}

/// Coordinates non-blocking, race-safe page title auto-fill when a URL is pasted into a bookmark form.
/// - Never replaces a title typed by the owner (`read-later/ISC-8`).
/// - Never blocks saving; `cancel()` drops any in-flight lookup immediately (`read-later/ISC-9`).
/// - Ignores stale results and clears stale auto-filled titles when the URL changes (`read-later/ISC-10`).
@MainActor
@Observable
public final class PageTitleLookupController {
    public private(set) var isLookingUp: Bool = false

    private let provider: any PageTitleProvider
    private let debounceDuration: Duration
    private var activeRequestID: UUID?
    private var activeURL: URL?
    private var activeTask: Task<Void, Never>?
    private var lastAutoFilledTitle: String?
    private var userHasEditedTitle: Bool = false
    private var isApplyingAutoFill: Bool = false
    private var sawSyncTitleChangeDuringAutoFill: Bool = false
    private var pendingProgrammaticTitle: String?
    private var titleEditRevision: UInt64 = 0

    public init(
        provider: any PageTitleProvider = LinkPresentationTitleProvider(),
        debounceDuration: Duration = .milliseconds(250)
    ) {
        self.provider = provider
        self.debounceDuration = debounceDuration
    }

    /// Marks an existing non-empty title (e.g., when editing a saved post or receiving a Share Sheet title)
    /// as owner-provided so automatic lookup will never overwrite it.
    public func seedExistingTitle(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            pendingProgrammaticTitle = nil
            userHasEditedTitle = true
            lastAutoFilledTitle = nil
            titleEditRevision &+= 1
        }
    }

    /// Records an initial bookmark URL (e.g., when opening an existing bookmark in the Composer)
    /// without starting a lookup, so opening an untitled bookmark doesn't auto-dirty the form
    /// until the URL changes or the owner explicitly requests a title lookup.
    public func seedInitialURL(_ rawURL: String) {
        activeURL = Self.parseLookupURL(rawURL)
    }

    /// Filters a host-supplied title (such as a Share Sheet `NSExtensionItem.attributedTitle`)
    /// for a shared URL. Keeps and seeds the title only if it passes `PageTitleFilter.usableTitle`;
    /// otherwise clears the title and immediately starts an on-device page-title lookup
    /// (`read-later/ISC-8`, `read-later/ISC-9`).
    public func seedSharedURL(
        _ url: URL,
        incomingTitle: String?,
        getCurrentTitle: @escaping @MainActor () -> String,
        setTitle: @escaping @MainActor (String) -> Void
    ) {
        if let usable = PageTitleFilter.usableTitle(incomingTitle, for: url) {
            applyAutoFill(usable, previousTitle: getCurrentTitle(), setTitle: setTitle)
            seedExistingTitle(usable)
            seedInitialURL(url.absoluteString)
        } else {
            applyAutoFill("", previousTitle: getCurrentTitle(), setTitle: setTitle)
            urlDidChange(
                url.absoluteString,
                getCurrentTitle: getCurrentTitle,
                setTitle: setTitle
            )
        }
    }

    /// Records edits made in the title field, ignoring programmatic auto-fills (including SwiftUI's
    /// asynchronous `.onChange` delivery after `applyAutoFill` returns).
    public func noteTitleChanged(_ currentTitle: String) {
        if isApplyingAutoFill {
            sawSyncTitleChangeDuringAutoFill = true
            return
        }
        if let pending = pendingProgrammaticTitle {
            pendingProgrammaticTitle = nil
            if currentTitle == pending {
                return
            }
        }
        titleEditRevision &+= 1
        let hasText = !currentTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        userHasEditedTitle = hasText
        lastAutoFilledTitle = nil
    }

    /// Starts (or cancels) a page title lookup whenever the URL text changes.
    public func urlDidChange(
        _ rawURL: String,
        getCurrentTitle: @escaping @MainActor () -> String,
        setTitle: @escaping @MainActor (String) -> Void
    ) {
        let parsedURL = Self.parseLookupURL(rawURL)

        if parsedURL != activeURL {
            activeTask?.cancel()
            activeTask = nil
            activeRequestID = nil
            activeURL = nil
            isLookingUp = false

            if !userHasEditedTitle,
               let previousAuto = lastAutoFilledTitle,
               getCurrentTitle() == previousAuto
            {
                lastAutoFilledTitle = nil
                applyAutoFill("", previousTitle: previousAuto, setTitle: setTitle)
            }
        }

        guard let parsedURL else { return }
        guard parsedURL != activeURL else { return }

        // Never overwrite an owner-typed title (and skip unnecessary network lookups when already titled).
        let currentTrimmed = getCurrentTitle().trimmingCharacters(in: .whitespacesAndNewlines)
        if userHasEditedTitle || !currentTrimmed.isEmpty {
            activeURL = parsedURL
            return
        }

        let requestID = UUID()
        activeURL = parsedURL
        activeRequestID = requestID
        isLookingUp = true

        let debounce = debounceDuration
        let provider = self.provider

        activeTask = Task { @MainActor [weak self] in
            if debounce > .zero {
                try? await Task.sleep(for: debounce)
            }
            guard let self,
                  !Task.isCancelled,
                  self.activeRequestID == requestID,
                  self.activeURL == parsedURL
            else {
                return
            }

            let fetched = try? await provider.fetchTitle(for: parsedURL)

            guard !Task.isCancelled,
                  self.activeRequestID == requestID,
                  self.activeURL == parsedURL
            else {
                return
            }

            self.isLookingUp = false
            self.activeTask = nil

            guard let usable = PageTitleFilter.usableTitle(fetched, for: parsedURL) else {
                return
            }
            guard !self.userHasEditedTitle else { return }

            let currentRawTitle = getCurrentTitle()
            let latestTitle = currentRawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard latestTitle.isEmpty || latestTitle == self.lastAutoFilledTitle else {
                return
            }

            self.lastAutoFilledTitle = usable
            self.applyAutoFill(usable, previousTitle: currentRawTitle, setTitle: setTitle)
        }
    }

    /// Immediately fetches the page title on demand (no debounce), replacing the title field
    /// only if a usable headline is returned. Cancels cleanly and drops stale responses if the
    /// URL changes, `cancel()` is called, or the owner edits the title while in flight (`read-later/ISC-10`).
    @discardableResult
    public func fetchNow(
        for rawURL: String,
        getCurrentTitle: (@MainActor () -> String)? = nil,
        setTitle: @escaping @MainActor (String) -> Void
    ) async -> PageTitleFetchResult {
        activeTask?.cancel()
        activeTask = nil
        activeRequestID = nil
        isLookingUp = false

        guard let parsedURL = Self.parseLookupURL(rawURL) else {
            activeURL = nil
            return .unavailable
        }

        let requestID = UUID()
        let startingRevision = titleEditRevision
        let startingTitle = getCurrentTitle?()
        activeURL = parsedURL
        activeRequestID = requestID
        isLookingUp = true

        let provider = self.provider
        let fetchTask = Task<PageTitleFetchResult, Never> { @MainActor [weak self] in
            let fetched = try? await provider.fetchTitle(for: parsedURL)
            guard let self else { return .cancelled }
            guard !Task.isCancelled,
                  self.activeRequestID == requestID,
                  self.activeURL == parsedURL
            else {
                if self.activeRequestID == requestID {
                    self.isLookingUp = false
                    self.activeTask = nil
                }
                return .cancelled
            }

            self.isLookingUp = false
            self.activeTask = nil

            // Protect owner edits made while this lookup was in flight.
            if self.titleEditRevision != startingRevision {
                return .cancelled
            }
            if let startingTitle, let currentTitle = getCurrentTitle?(), currentTitle != startingTitle {
                return .cancelled
            }

            let outcome = PageTitleFilter.classify(fetched, for: parsedURL)
            if case .found(let usable) = outcome {
                self.userHasEditedTitle = false
                self.lastAutoFilledTitle = usable
                self.applyAutoFill(usable, previousTitle: getCurrentTitle?(), setTitle: setTitle)
            }
            return outcome
        }

        activeTask = Task<Void, Never> {
            await withTaskCancellationHandler {
                _ = await fetchTask.value
            } onCancel: {
                fetchTask.cancel()
            }
        }

        return await withTaskCancellationHandler {
            await fetchTask.value
        } onCancel: {
            fetchTask.cancel()
        }
    }

    /// Cancels any in-flight lookup immediately without blocking save/dismiss.
    public func cancel() {
        activeTask?.cancel()
        activeTask = nil
        activeRequestID = nil
        isLookingUp = false
    }

    private func applyAutoFill(
        _ value: String,
        previousTitle: String?,
        setTitle: @MainActor (String) -> Void
    ) {
        if let previousTitle, previousTitle == value {
            return
        }
        isApplyingAutoFill = true
        sawSyncTitleChangeDuringAutoFill = false
        setTitle(value)
        isApplyingAutoFill = false
        if !sawSyncTitleChangeDuringAutoFill {
            pendingProgrammaticTitle = value
        }
    }

    public static func parseLookupURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              SecureRedirectPolicy.isHTTPOrHTTPS(url),
              let host = url.host?.lowercased(),
              !host.isEmpty,
              host.contains(".") || IndieAuthDiscovery.isLoopbackHost(host)
        else {
            return nil
        }
        return url
    }
}
