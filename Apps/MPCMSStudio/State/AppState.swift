import Foundation
import MPCMSKit
import Observation
import SwiftData
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

private extension MicropubError {
    var requiresNewGrant: Bool {
        switch self {
        case .unauthorized, .insufficientScope: true
        default: false
        }
    }
}

enum SidebarSection: String, CaseIterable, Hashable, Identifiable {
    case posts
    case readLater
    case drafts
    case media

    var id: String { rawValue }

    var title: String {
        switch self {
        case .posts: "Posts"
        case .readLater: "Read Later"
        case .drafts: "Drafts & Queue"
        case .media: "Media Library"
        }
    }

    var systemImage: String {
        switch self {
        case .posts: "doc.text"
        case .readLater: "bookmark.circle"
        case .drafts: "tray.and.arrow.up"
        case .media: "photo.on.rectangle.angled"
        }
    }
}

enum ComposerRoute: Codable, Hashable, Sendable, Identifiable {
    case new(
        draftID: UUID = UUID(),
        siteID: SiteID,
        action: ComposerAction? = nil,
        initialType: PostType? = nil,
        initialMediaURL: URL? = nil,
        initialMediaIsVideo: Bool = false
    )
    case editPost(siteID: SiteID, post: MicropubPost)
    case editDraft(draftID: UUID)

    var id: String {
        switch self {
        case .new(let draftID, _, _, _, _, _):
            "new-\(draftID.uuidString)"
        case .editPost(let siteID, let post):
            "edit-\(siteID.accountID)-\(siteID.uid ?? "")-\(post.id)"
        case .editDraft(let draftID):
            "draft-\(draftID.uuidString)"
        }
    }
}

struct UndoDeleteBanner: Equatable, Identifiable {
    let id = UUID()
    let siteID: SiteID
    let postURL: URL
    let title: String
}

struct InfoToastBanner: Equatable, Identifiable {
    let id = UUID()
    let message: String
    let systemImage: String
}

@MainActor
@Observable
final class AppState {
    // Persistent settings
    private(set) var accounts: [Account] = []
    private(set) var session = SiteSession(nil)
    var selectedSiteID: SiteID? { session.siteID }
    private var configRequests: [UUID: UUID] = [:]
    var indieAuthConfig: IndieAuthClientConfig = IndieAuthClientConfig()
    var defaultPostStatus: PostStatus = .published
    var defaultPostType: PostType = .note
    var defaultEditorLayout: EditorLayoutPreference = .split
    var autoSyncEnabled: Bool = true
    var includeGPSLocation: Bool = true
    var allowLocalhostTesting: Bool = false

    // Navigation
    var selectedSection: SidebarSection = .posts
    var selectedPost: MicropubPost?
    var selectedReadLaterBookmark: MicropubPost?
    var selectedDraftID: UUID?
    var selectedMediaAsset: MediaAsset?
    var activeComposerSheet: ComposerRoute?
    var isPresentingSignIn: Bool = false
    var isPresentingSettings: Bool = false
    var reauthorizingAccount: Account?

    // Posts state
    var posts: [MicropubPost] = []
    var postsPaging: PagingInfo?
    var isLoadingPosts: Bool = false
    var hasLoadedPosts: Bool = false
    var statusFilter: PostStatusFilter = .all
    var newPostAction: ComposerAction {
        if selectedSection == .drafts { return .saveLocal }
        if selectedSection == .posts, statusFilter == .draft { return .submit(.draft) }
        return .submit(defaultPostStatus)
    }
    var typeFilter: PostType?
    var searchText: String = ""
    var categories: [String] = []

    // Read Later state
    var readLaterBookmarks: [MicropubPost] = []
    var isLoadingReadLater: Bool = false
    var hasLoadedReadLater: Bool = false
    var readLaterError: String?
    var readLaterShareNotes: [SiteID: [URL: String]] = [:]
    var readLaterReplyDrafts: [SiteID: [URL: String]] = [:]

    // Media state
    var mediaAssets: [MediaAsset] = []
    var mediaPaging: PagingInfo?
    var isLoadingMedia: Bool = false
    var hasLoadedMedia: Bool = false
    var isUploadingMedia: Bool = false
    var mediaUploadProgress: Double = 0

    // Feedback & diagnostics
    var errorMessage: String?
    var errorRequiresReauth: Bool = false
    var isUsingInMemoryDraftStore: Bool = false
    var undoBanner: UndoDeleteBanner?
    var infoToast: InfoToastBanner?

    private var undoDismissTask: Task<Void, Never>?
    private var infoToastDismissTask: Task<Void, Never>?
    private var postsTask: Task<Void, Never>?
    private var readLaterTask: Task<Void, Never>?
    private var mediaTask: Task<Void, Never>?
    private var categoriesTask: Task<Void, Never>?

    // Dependencies
    let storage: AppGroupStorage
    let tokenStore: any TokenStore
    let micropubClient: MicropubClient
    let readLaterClient: ReadLaterClient
    let mediaClient: MediaClient
    let indieAuthClient: IndieAuthClient
    let authCoordinator: IndieAuthSessionCoordinator
    let syncEngine: DraftSyncEngine

    var selectedAccount: Account? {
        accounts.account(for: selectedSiteID)
    }

    var availableTags: [String] {
        var seen = Set<String>()
        var merged: [String] = []
        for raw in categories + posts.flatMap(\.tags) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                merged.append(trimmed)
            }
        }
        return merged.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func associatedPosts(for asset: MediaAsset) -> [MicropubPost] {
        asset.matchingPosts(in: posts)
    }

    var filteredPosts: [MicropubPost] {
        posts.filter { post in
            if statusFilter == .published, post.status != .published { return false }
            if statusFilter == .draft, post.status != .draft { return false }
            if let typeFilter, post.type != typeFilter { return false }
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !query.isEmpty {
                let haystack = [
                    post.title ?? "",
                    post.summary ?? "",
                    post.content,
                    post.tags.joined(separator: " "),
                    post.bookmarkOf?.absoluteString ?? "",
                    post.inReplyTo?.absoluteString ?? "",
                ].joined(separator: " ")
                if !haystack.localizedCaseInsensitiveContains(query) {
                    return false
                }
            }
            return true
        }
    }

    init(
        storage: AppGroupStorage = AppGroupStorage(),
        tokenStore: any TokenStore = KeychainTokenStore(accessGroup: KeychainTokenStore.sharedAccessGroup),
        micropubClient: MicropubClient = MicropubClient(),
        mediaClient: MediaClient = MediaClient()
    ) {
        self.storage = storage
        self.tokenStore = tokenStore
        self.micropubClient = micropubClient
        self.readLaterClient = ReadLaterClient(micropubClient: self.micropubClient)
        self.mediaClient = mediaClient
        self.indieAuthClient = IndieAuthClient()
        self.authCoordinator = IndieAuthSessionCoordinator(
            micropubClient: self.micropubClient,
            tokenStore: tokenStore
        )
        self.syncEngine = DraftSyncEngine(
            micropubClient: self.micropubClient,
            mediaClient: self.mediaClient,
            storage: storage
        )

        let saved = storage.loadSettings()
        self.accounts = saved.accounts
        self.session = SiteSession(saved.selectedSiteID)
        self.indieAuthConfig = saved.indieAuthConfig
        self.defaultPostStatus = saved.defaultPostStatus
        self.defaultPostType = saved.defaultPostType
        self.defaultEditorLayout = saved.defaultEditorLayout
        self.autoSyncEnabled = saved.autoSyncEnabled
        self.includeGPSLocation = saved.includeGPSLocation
        self.allowLocalhostTesting = saved.allowLocalhostTesting
    }

    static func isSafeWebURL(_ url: URL) -> Bool {
        SecureRedirectPolicy.isHTTPOrHTTPS(url)
    }

    func configureAutoSync(modelContainer: ModelContainer) {
        syncEngine.currentAccounts = { [weak self] in self?.accounts ?? [] }
        syncEngine.onBecameOnline = { [weak self] in
            guard let self, self.autoSyncEnabled else { return }
            await self.refreshConnections()
            await self.syncQueuedDraftsIfNeeded(modelContext: modelContainer.mainContext)
        }
    }

    func syncQueuedDraftsIfNeeded(modelContext: ModelContext) async {
        guard autoSyncEnabled, syncEngine.isOnline, !accounts.isEmpty else { return }
        let results = await syncEngine.syncAllQueued(
            modelContext: modelContext,
            accounts: accounts,
            tokenStore: tokenStore,
            stripGPSMetadata: !includeGPSLocation
        )
        let syncedCount = results.values.filter {
            if case .success = $0 { return true }
            return false
        }.count
        if syncedCount > 0 {
            await refreshPosts()
            showInfoToast(
                syncedCount == 1 ? "Synced 1 queued post" : "Synced \(syncedCount) queued posts"
            )
        }
    }

    func persistSettings() {
        do {
            try saveSettings(accounts: accounts)
        } catch {
            presentError(error)
        }
    }

    private func saveSettings(accounts: [Account]) throws {
        try storage.saveSettings(StoredAppSettings(
            accounts: accounts,
            selectedAccountID: selectedSiteID?.accountID,
            selectedDestinationUID: selectedSiteID?.uid,
            indieAuthConfig: indieAuthConfig,
            defaultPostStatus: defaultPostStatus,
            defaultPostType: defaultPostType,
            defaultEditorLayout: defaultEditorLayout,
            autoSyncEnabled: autoSyncEnabled,
            includeGPSLocation: includeGPSLocation,
            allowLocalhostTesting: allowLocalhostTesting
        ))
    }

    func presentError(_ error: Error) {
        errorMessage = error.localizedDescription
        if let mpError = error as? MicropubError {
            switch mpError {
            case .unauthorized, .insufficientScope:
                errorRequiresReauth = true
            default:
                errorRequiresReauth = false
            }
        } else {
            errorRequiresReauth = false
        }
    }

    func showInfoToast(_ message: String, systemImage: String = "checkmark.circle.fill") {
        infoToastDismissTask?.cancel()
        let toast = InfoToastBanner(message: message, systemImage: systemImage)
        infoToast = toast
        infoToastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            if self?.infoToast?.id == toast.id {
                self?.infoToast = nil
            }
        }
    }

    func setAlias(_ value: String, for accountID: UUID, site: SiteID? = nil) throws {
        guard let index = accounts.firstIndex(where: { $0.id == accountID }) else {
            throw DraftSyncError.accountNotFound
        }
        var updated = accounts
        let alias = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        if let site {
            guard updated[index].sites.contains(where: { $0.id == site }) else { throw DraftSyncError.siteUnavailable }
            updated[index].siteAliases[site] = alias
        } else {
            updated[index].serverAlias = alias
        }
        try saveSettings(accounts: updated)
        accounts = updated
    }

    func selectSite(_ id: SiteID) {
        guard id != selectedSiteID, accounts.account(for: id) != nil else { return }
        resetContent(for: id)
        persistSettings()
    }

    private func resetContent(for id: SiteID?) {
        postsTask?.cancel()
        readLaterTask?.cancel()
        mediaTask?.cancel()
        categoriesTask?.cancel()

        session = SiteSession(id)
        isLoadingPosts = false
        isLoadingMedia = false
        isLoadingReadLater = false
        isUploadingMedia = false
        mediaUploadProgress = 0
        searchText = ""
        errorMessage = nil
        errorRequiresReauth = false
        infoToast = nil
        dismissUndoBanner()
        selectedPost = nil
        selectedReadLaterBookmark = nil
        selectedDraftID = nil
        selectedMediaAsset = nil
        posts = []
        postsPaging = nil
        hasLoadedPosts = false
        readLaterBookmarks = []
        hasLoadedReadLater = false
        readLaterError = nil
        mediaAssets = []
        mediaPaging = nil
        hasLoadedMedia = false
        categories = []
        if selectedAccount?.canReadDrafts == false {
            statusFilter = .published
        }
    }

    func signIn(rawMeURL: String, reauthorizing accountID: UUID? = nil) async throws -> Account {
        if let accountID {
            guard let existing = accounts.first(where: { $0.id == accountID }) else {
                throw IndieAuthError.cancelled
            }
            return try await connect(.reauthorize(existing))
        }
        return try await connect(.address(rawMeURL))
    }

    func signInWithMicroBlog() async throws -> Account {
        try await connect(.microBlog)
    }

    private func connect(_ request: IndieAuthSignIn.Request) async throws -> Account {
        let account = try await authCoordinator.signIn(
            request, config: indieAuthConfig, allowLocalhost: allowLocalhostTesting
        )
        if case .reauthorize = request, !accounts.contains(where: { $0.id == account.id }) {
            try? tokenStore.deleteToken(forAccountID: account.id)
            throw IndieAuthError.cancelled
        }
        configRequests[account.id] = nil
        accounts.storeConnection(account)
        reconcileSelection(after: account.id, reload: true)
        return account
    }

    func refreshConfig(for account: Account, silently: Bool = false) async {
        guard let current = accounts.first(where: { $0.id == account.id }) else { return }
        let request = UUID()
        configRequests[account.id] = request
        let token: String?
        do {
            token = try tokenStore.loadToken(forAccountID: account.id)
        } catch {
            if !silently { presentError(error) }
            return
        }
        do {
            guard let token else { throw DraftSyncError.missingAccessToken }
            let config = try await micropubClient.fetchConfig(account: current, token: token)
            guard configRequests[account.id] == request,
                  let index = accounts.firstIndex(where: { $0.id == account.id }),
                  try tokenStore.loadToken(forAccountID: account.id) == token else { return }
            var updated = accounts[index]
            updated.applyConfig(config)
            let capabilitiesChanged = updated.supportedVisibilities != accounts[index].supportedVisibilities
                || updated.mediaEndpoint != accounts[index].mediaEndpoint
            accounts[index] = updated
            reconcileSelection(after: account.id, reload: capabilitiesChanged || !silently)
            if !silently { showInfoToast("Refreshed Sites for \(updated.serverName)") }
        } catch {
            guard configRequests[account.id] == request,
                  let index = accounts.firstIndex(where: { $0.id == account.id }),
                  (try? tokenStore.loadToken(forAccountID: account.id)) == token else { return }
            if token == nil || (error as? MicropubError)?.requiresNewGrant == true {
                invalidateGrant(accounts[index], error: error)
            } else if !silently {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func invalidateGrant(_ account: Account, error: Error) {
        guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        configRequests[account.id] = nil
        accounts[index].needsReauthorization = true
        reconcileSelection(after: account.id, reload: true)
        errorRequiresReauth = false
        errorMessage = "Re-authorize \(account.serverName) in Settings → Servers. \(error.localizedDescription)"
    }

    private func handleReadFailure(_ error: Error, account: Account, readLater: Bool = false) {
        if case .unauthorized = error as? MicropubError {
            invalidateGrant(account, error: error)
        } else if readLater {
            readLaterError = error.localizedDescription
        } else {
            presentError(error)
        }
    }

    private func reconcileSelection(after accountID: UUID, reload: Bool) {
        let next = accounts.selection(restoring: selectedSiteID)
        let lostSite = selectedSiteID != nil && next != selectedSiteID
        if next != selectedSiteID || (reload && selectedSiteID?.accountID == accountID) {
            resetContent(for: next)
        }
        persistSettings()
        if lostSite {
            errorMessage = "Your previous Site is unavailable. Drafts remain on their original Site."
        }
    }

    func refreshConnections() async {
        for account in accounts where !account.needsReauthorization {
            guard !Task.isCancelled else { return }
            await refreshConfig(for: account, silently: true)
        }
    }

    func signOut(account: Account) async {
        let token = try? tokenStore.loadToken(forAccountID: account.id)
        try? tokenStore.deleteToken(forAccountID: account.id)
        configRequests[account.id] = nil
        accounts.removeAll { $0.id == account.id }
        readLaterShareNotes = readLaterShareNotes.filter { $0.key.accountID != account.id }
        readLaterReplyDrafts = readLaterReplyDrafts.filter { $0.key.accountID != account.id }
        let next = accounts.selection(restoring: selectedSiteID)
        if next != selectedSiteID { resetContent(for: next) }
        persistSettings()
        if let token {
            let endpoint = account.revocationEndpoint ?? account.tokenEndpoint
            try? await indieAuthClient.revokeToken(revocationEndpoint: endpoint, accessToken: token)
        }
    }

    // MARK: - Posts

    func clearPostSelectionIfFilteredOut() {
        if let selectedPost, !filteredPosts.contains(where: { $0.id == selectedPost.id }) {
            self.selectedPost = nil
        }
    }

    func refreshPosts() async {
        guard let account = selectedAccount else { return }
        let targetAccountID = account.id
        let request = session.begin(.posts)
        postsTask?.cancel()

        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.session.accepts(request, for: .posts) else { return }
            self.isLoadingPosts = true
            defer {
                if self.session.accepts(request, for: .posts) {
                    self.isLoadingPosts = false
                    if !Task.isCancelled {
                        self.hasLoadedPosts = true
                    }
                }
            }
            do {
                guard let token = try self.tokenStore.loadToken(forAccountID: targetAccountID) else {
                    self.invalidateGrant(account, error: DraftSyncError.missingAccessToken)
                    return
                }
                let response = try await self.micropubClient.listPosts(
                    account: account,
                    token: token,
                    limit: 20,
                    offset: 0,
                    statusFilter: account.canReadDrafts ? self.statusFilter : .published
                )
                guard !Task.isCancelled, self.session.accepts(request, for: .posts) else { return }
                self.posts = response.items
                self.postsPaging = response.paging
                if let current = self.selectedPost {
                    self.selectedPost = response.items.first(where: { $0.url == current.url })
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.session.accepts(request, for: .posts) else { return }
                self.handleReadFailure(error, account: account)
            }
        }
        postsTask = task
        await task.value
    }

    func loadMorePosts() async {
        guard let account = selectedAccount,
              let paging = postsPaging,
              paging.hasMore,
              !isLoadingPosts
        else { return }
        let targetAccountID = account.id
        let request = session.begin(.posts)
        isLoadingPosts = true
        defer {
            if session.accepts(request, for: .posts) {
                isLoadingPosts = false
            }
        }

        do {
            guard let token = try tokenStore.loadToken(forAccountID: targetAccountID) else {
                invalidateGrant(account, error: DraftSyncError.missingAccessToken)
                return
            }
            let nextOffset = posts.count
            let response = try await micropubClient.listPosts(
                account: account,
                token: token,
                limit: paging.limit,
                offset: nextOffset,
                statusFilter: account.canReadDrafts ? statusFilter : .published
            )
            guard session.accepts(request, for: .posts) else { return }
            let existingURLs = Set(posts.map(\.url))
            posts.append(contentsOf: response.items.filter { !existingURLs.contains($0.url) })
            postsPaging = response.paging
        } catch {
            guard session.accepts(request, for: .posts) else { return }
            handleReadFailure(error, account: account)
        }
    }

    func refreshCategories() async {
        guard let account = selectedAccount else { return }
        let targetAccountID = account.id
        let request = session.begin(.categories)
        categoriesTask?.cancel()

        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.session.accepts(request, for: .categories) else { return }
            guard let token = try? self.tokenStore.loadToken(forAccountID: targetAccountID) else { return }
            if let fetched = try? await self.micropubClient.fetchCategories(account: account, token: token) {
                guard !Task.isCancelled, self.session.accepts(request, for: .categories) else { return }
                self.categories = fetched.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            }
        }
        categoriesTask = task
        await task.value
    }

    @discardableResult
    func updatePostCaption(siteID: SiteID, post: MicropubPost, newContent: String) async throws -> MicropubPost {
        let sessionID = session.id
        guard selectedSiteID == siteID, let account = selectedAccount else { throw DraftSyncError.accountNotFound }
        guard let token = try tokenStore.loadToken(forAccountID: account.id) else {
            errorRequiresReauth = true
            throw DraftSyncError.missingAccessToken
        }
        let cleaned = newContent.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = PostDraftInput(
            title: post.title,
            summary: post.summary,
            content: cleaned,
            contentFormat: post.contentFormat,
            slug: post.slug,
            status: post.status,
            visibility: post.visibility,
            publishedAt: post.published,
            photos: post.photos,
            videos: post.videos,
            bookmarkOf: post.bookmarkOf,
            inReplyTo: post.inReplyTo,
            tags: post.tags
        )
        _ = try await micropubClient.updatePost(
            account: account,
            token: token,
            url: post.url,
            original: post,
            updated: input
        )
        guard session.id == sessionID else { throw CancellationError() }
        let updatedPost = MicropubPost(
            uid: post.uid,
            url: post.url,
            published: post.published,
            updated: Date(),
            status: post.status,
            visibility: post.visibility,
            slug: post.slug,
            title: post.title,
            summary: post.summary,
            content: cleaned,
            contentFormat: post.contentFormat,
            photos: post.photos,
            videos: post.videos,
            bookmarkOf: post.bookmarkOf,
            inReplyTo: post.inReplyTo,
            tags: post.tags,
            syndication: post.syndication
        )
        applyUpdatedPostLocally(updatedPost)
        showInfoToast("Caption updated")
        return updatedPost
    }

    @discardableResult
    func updatePhotoAltText(siteID: SiteID, post: MicropubPost, photoIndex: Int, newAlt: String) async throws -> MicropubPost {
        let sessionID = session.id
        guard selectedSiteID == siteID, let account = selectedAccount else { throw DraftSyncError.accountNotFound }
        guard let token = try tokenStore.loadToken(forAccountID: account.id) else {
            errorRequiresReauth = true
            throw DraftSyncError.missingAccessToken
        }
        guard post.photos.indices.contains(photoIndex) else { return post }
        var updatedPhotos = post.photos
        updatedPhotos[photoIndex] = MediaReference(value: post.photos[photoIndex].value, alt: newAlt)

        let input = PostDraftInput(
            title: post.title,
            summary: post.summary,
            content: post.content,
            contentFormat: post.contentFormat,
            slug: post.slug,
            status: post.status,
            visibility: post.visibility,
            publishedAt: post.published,
            photos: updatedPhotos,
            videos: post.videos,
            bookmarkOf: post.bookmarkOf,
            inReplyTo: post.inReplyTo,
            tags: post.tags
        )
        _ = try await micropubClient.updatePost(
            account: account,
            token: token,
            url: post.url,
            original: post,
            updated: input
        )
        guard session.id == sessionID else { throw CancellationError() }
        let updatedPost = MicropubPost(
            uid: post.uid,
            url: post.url,
            published: post.published,
            updated: Date(),
            status: post.status,
            visibility: post.visibility,
            slug: post.slug,
            title: post.title,
            summary: post.summary,
            content: post.content,
            contentFormat: post.contentFormat,
            photos: updatedPhotos,
            videos: post.videos,
            bookmarkOf: post.bookmarkOf,
            inReplyTo: post.inReplyTo,
            tags: post.tags,
            syndication: post.syndication
        )
        applyUpdatedPostLocally(updatedPost)
        showInfoToast("Photo caption saved")
        return updatedPost
    }

    private func applyUpdatedPostLocally(_ updated: MicropubPost) {
        if let idx = posts.firstIndex(where: { $0.url == updated.url || $0.id == updated.id }) {
            posts[idx] = updated
        }
        if selectedPost?.url == updated.url || selectedPost?.id == updated.id {
            selectedPost = updated
        }
    }

    func deletePost(_ post: MicropubPost, siteID: SiteID) async {
        guard let account = accounts.account(for: siteID) else { return }
        let sessionID = session.id
        do {
            guard let token = try tokenStore.loadToken(forAccountID: account.id) else {
                errorMessage = "Missing access token."
                errorRequiresReauth = true
                return
            }
            try await micropubClient.deletePost(account: account, token: token, url: post.url)
            guard session.id == sessionID, selectedSiteID == siteID else { return }
            posts.removeAll { $0.url == post.url }
            if selectedPost?.url == post.url {
                selectedPost = nil
            }
            showUndoBanner(siteID: siteID, postURL: post.url, title: post.displayTitle)
        } catch {
            guard session.id == sessionID, selectedSiteID == siteID else { return }
            presentError(error)
        }
    }

    func undoLastDelete() async {
        guard let banner = undoBanner,
              let account = accounts.account(for: banner.siteID)
        else { return }
        undoDismissTask?.cancel()
        undoBanner = nil

        do {
            guard let token = try tokenStore.loadToken(forAccountID: account.id) else { return }
            _ = try await micropubClient.undeletePost(account: account, token: token, url: banner.postURL)
            await refreshPosts()
            if account.supportsPrivateVisibility {
                await refreshReadLater()
            }
            showInfoToast("Restored “\(banner.title)”")
        } catch {
            presentError(error)
        }
    }

    func dismissUndoBanner() {
        undoDismissTask?.cancel()
        undoBanner = nil
    }

    private func showUndoBanner(siteID: SiteID, postURL: URL, title: String) {
        undoDismissTask?.cancel()
        let banner = UndoDeleteBanner(siteID: siteID, postURL: postURL, title: title)
        undoBanner = banner
        undoDismissTask = Task { [weak self] in
            // Keep visible longer when VoiceOver is running so users aren't raced.
            let isVoiceOverActive: Bool
            #if canImport(UIKit)
            isVoiceOverActive = UIAccessibility.isVoiceOverRunning
            #elseif canImport(AppKit)
            isVoiceOverActive = NSWorkspace.shared.isVoiceOverEnabled
            #endif
            if isVoiceOverActive { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            if self?.undoBanner?.id == banner.id {
                self?.undoBanner = nil
            }
        }
    }

    // MARK: - Read Later

    func refreshReadLater(showToastOnSuccess: Bool = false) async {
        guard let account = selectedAccount else { return }
        let targetAccountID = account.id
        let request = session.begin(.readLater)
        readLaterTask?.cancel()

        guard account.supportsPrivateVisibility, account.canReadPrivatePosts else {
            readLaterBookmarks = []
            selectedReadLaterBookmark = nil
            readLaterError = nil
            hasLoadedReadLater = true
            isLoadingReadLater = false
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.session.accepts(request, for: .readLater) else { return }
            self.isLoadingReadLater = true
            self.readLaterError = nil
            defer {
                if self.session.accepts(request, for: .readLater) {
                    self.isLoadingReadLater = false
                    if !Task.isCancelled {
                        self.hasLoadedReadLater = true
                    }
                }
            }
            do {
                guard let token = try self.tokenStore.loadToken(forAccountID: targetAccountID) else {
                    self.invalidateGrant(account, error: DraftSyncError.missingAccessToken)
                    return
                }
                let fetched = try await self.readLaterClient.listAllBookmarks(
                    account: account,
                    token: token
                )
                guard !Task.isCancelled, self.session.accepts(request, for: .readLater) else { return }
                self.readLaterBookmarks = fetched
                if let current = self.selectedReadLaterBookmark {
                    self.selectedReadLaterBookmark = fetched.first(where: { $0.url == current.url })
                }
                if showToastOnSuccess {
                    self.showInfoToast("Read Later refreshed", systemImage: "arrow.clockwise")
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.session.accepts(request, for: .readLater) else { return }
                self.handleReadFailure(error, account: account, readLater: true)
            }
        }
        readLaterTask = task
        await task.value
    }

    @discardableResult
    func updateReadLaterBookmarkTitle(siteID: SiteID, _ bookmark: MicropubPost, newTitle: String?) async throws -> MicropubPost {
        let sessionID = session.id
        guard selectedSiteID == siteID, let account = selectedAccount else {
            throw DraftSyncError.accountNotFound
        }
        guard let token = try tokenStore.loadToken(forAccountID: account.id) else {
            errorRequiresReauth = true
            throw DraftSyncError.missingAccessToken
        }
        let trimmed = newTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTitle = (trimmed?.isEmpty == false) ? trimmed : nil

        _ = try await readLaterClient.updateBookmarkTitle(
            account: account,
            token: token,
            bookmark: bookmark,
            title: normalizedTitle
        )
        guard session.id == sessionID else { throw CancellationError() }
        let updatedBookmark = MicropubPost(
            uid: bookmark.uid,
            url: bookmark.url,
            published: bookmark.published,
            updated: Date(),
            status: bookmark.status,
            visibility: bookmark.visibility,
            slug: bookmark.slug,
            title: normalizedTitle,
            summary: bookmark.summary,
            content: bookmark.content,
            contentFormat: bookmark.contentFormat,
            photos: bookmark.photos,
            videos: bookmark.videos,
            bookmarkOf: bookmark.bookmarkOf,
            inReplyTo: bookmark.inReplyTo,
            tags: bookmark.tags,
            syndication: bookmark.syndication
        )
        if let idx = readLaterBookmarks.firstIndex(where: { $0.url == bookmark.url || $0.id == bookmark.id }) {
            readLaterBookmarks[idx] = updatedBookmark
        }
        if selectedReadLaterBookmark?.url == bookmark.url || selectedReadLaterBookmark?.id == bookmark.id {
            selectedReadLaterBookmark = updatedBookmark
        }
        showInfoToast(normalizedTitle == nil ? "Bookmark title cleared" : "Bookmark title saved")
        return updatedBookmark
    }

    @discardableResult
    func saveToReadLater(siteID: SiteID, rawURL: String, title: String?) async throws -> URL {
        let sessionID = session.id
        guard selectedSiteID == siteID, let account = selectedAccount else {
            throw DraftSyncError.accountNotFound
        }
        guard account.supportsPrivateVisibility else {
            throw ReadLaterError.privateVisibilityUnsupported
        }
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: trimmed), SecureRedirectPolicy.isHTTPOrHTTPS(parsed) else {
            throw ReadLaterError.invalidURL
        }
        guard let token = try tokenStore.loadToken(forAccountID: account.id) else {
            errorRequiresReauth = true
            throw DraftSyncError.missingAccessToken
        }
        let createdURL = try await readLaterClient.saveBookmark(
            account: account,
            token: token,
            url: parsed,
            title: title
        )
        guard session.id == sessionID else { return createdURL }
        await refreshReadLater()
        showInfoToast("Saved to Read Later", systemImage: "bookmark.fill")
        return createdURL
    }

    func shareReadLaterBookmark(siteID: SiteID, _ bookmark: MicropubPost, note: String, title: String? = nil) async throws {
        let sessionID = session.id
        guard selectedSiteID == siteID, let account = selectedAccount else {
            throw DraftSyncError.accountNotFound
        }
        guard let token = try tokenStore.loadToken(forAccountID: account.id) else {
            errorRequiresReauth = true
            throw DraftSyncError.missingAccessToken
        }
        _ = try await readLaterClient.shareBookmark(
            account: account,
            token: token,
            bookmark: bookmark,
            note: note,
            title: title,
            publishedAt: Date()
        )
        guard session.id == sessionID else { return }
        readLaterBookmarks.removeAll { $0.url == bookmark.url }
        if selectedReadLaterBookmark?.url == bookmark.url {
            selectedReadLaterBookmark = nil
        }
        readLaterShareNotes[siteID]?.removeValue(forKey: bookmark.url)
        readLaterReplyDrafts[siteID]?.removeValue(forKey: bookmark.url)
        await refreshPosts()
        showInfoToast("Shared bookmark publicly", systemImage: "paperplane.fill")
    }

    func replyToReadLaterBookmark(siteID: SiteID, _ bookmark: MicropubPost, replyText: String) async throws {
        let sessionID = session.id
        guard selectedSiteID == siteID, let account = selectedAccount else {
            throw DraftSyncError.accountNotFound
        }
        guard let token = try tokenStore.loadToken(forAccountID: account.id) else {
            errorRequiresReauth = true
            throw DraftSyncError.missingAccessToken
        }
        do {
            _ = try await readLaterClient.replyToBookmark(
                account: account,
                token: token,
                bookmark: bookmark,
                replyText: replyText
            )
            guard session.id == sessionID else { return }
            readLaterBookmarks.removeAll { $0.url == bookmark.url }
            if selectedReadLaterBookmark?.url == bookmark.url {
                selectedReadLaterBookmark = nil
            }
            readLaterShareNotes[siteID]?.removeValue(forKey: bookmark.url)
            readLaterReplyDrafts[siteID]?.removeValue(forKey: bookmark.url)
            await refreshPosts()
            showInfoToast("Reply published", systemImage: "arrowshape.turn.up.left.fill")
        } catch let error as ReadLaterError {
            if case .replyPublishedButBookmarkDeleteFailed = error {
                await refreshPosts()
            }
            throw error
        }
    }

    func deleteReadLaterBookmark(siteID: SiteID, _ bookmark: MicropubPost) async throws {
        let sessionID = session.id
        guard selectedSiteID == siteID, let account = selectedAccount else {
            throw DraftSyncError.accountNotFound
        }
        guard let token = try tokenStore.loadToken(forAccountID: account.id) else {
            errorRequiresReauth = true
            throw DraftSyncError.missingAccessToken
        }
        try await readLaterClient.deleteBookmark(
            account: account,
            token: token,
            bookmark: bookmark
        )
        guard session.id == sessionID else { return }
        readLaterBookmarks.removeAll { $0.url == bookmark.url }
        if selectedReadLaterBookmark?.url == bookmark.url {
            selectedReadLaterBookmark = nil
        }
        readLaterShareNotes[siteID]?.removeValue(forKey: bookmark.url)
        readLaterReplyDrafts[siteID]?.removeValue(forKey: bookmark.url)
        showUndoBanner(siteID: siteID, postURL: bookmark.url, title: bookmark.displayTitle)
    }

    // MARK: - Media Library

    func refreshMedia() async {
        guard let account = selectedAccount, account.canReadMedia else { return }
        let targetAccountID = account.id
        let request = session.begin(.media)
        mediaTask?.cancel()

        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.session.accepts(request, for: .media) else { return }
            self.isLoadingMedia = true
            defer {
                if self.session.accepts(request, for: .media) {
                    self.isLoadingMedia = false
                    if !Task.isCancelled {
                        self.hasLoadedMedia = true
                    }
                }
            }
            do {
                guard let token = try self.tokenStore.loadToken(forAccountID: targetAccountID) else {
                    self.invalidateGrant(account, error: DraftSyncError.missingAccessToken)
                    return
                }
                let response = try await self.mediaClient.listMedia(
                    account: account,
                    token: token,
                    limit: 24,
                    offset: 0
                )
                guard !Task.isCancelled, self.session.accepts(request, for: .media) else { return }
                self.mediaAssets = response.items
                self.mediaPaging = response.paging
                if let current = self.selectedMediaAsset {
                    self.selectedMediaAsset = response.items.first(where: { $0.url == current.url })
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.session.accepts(request, for: .media) else { return }
                self.handleReadFailure(error, account: account)
            }
        }
        mediaTask = task
        await task.value
    }

    func loadMoreMedia() async {
        guard let account = selectedAccount,
              let paging = mediaPaging,
              paging.hasMore,
              !isLoadingMedia
        else { return }
        let targetAccountID = account.id
        let request = session.begin(.media)
        isLoadingMedia = true
        defer {
            if session.accepts(request, for: .media) {
                isLoadingMedia = false
            }
        }

        do {
            guard let token = try tokenStore.loadToken(forAccountID: targetAccountID) else {
                invalidateGrant(account, error: DraftSyncError.missingAccessToken)
                return
            }
            let response = try await mediaClient.listMedia(
                account: account,
                token: token,
                limit: paging.limit,
                offset: mediaAssets.count
            )
            guard session.accepts(request, for: .media) else { return }
            let existing = Set(mediaAssets.map(\.url))
            mediaAssets.append(contentsOf: response.items.filter { !existing.contains($0.url) })
            mediaPaging = response.paging
        } catch {
            guard session.accepts(request, for: .media) else { return }
            handleReadFailure(error, account: account)
        }
    }

    func uploadImageData(siteID: SiteID, _ data: Data, filename: String, refreshAfter: Bool = true) async throws -> URL {
        let sessionID = session.id
        guard selectedSiteID == siteID, let account = selectedAccount else { throw DraftSyncError.accountNotFound }
        guard let token = try tokenStore.loadToken(forAccountID: account.id) else {
            throw DraftSyncError.missingAccessToken
        }
        let prepared = try MediaTranscoder.prepareImageForUpload(
            data: data,
            filename: filename,
            stripGPSMetadata: !includeGPSLocation
        )
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mpcms-img-\(UUID().uuidString).jpg")
        FileManager.default.createFile(
            atPath: tempURL.path,
            contents: prepared.data,
            attributes: [.posixPermissions: 0o600]
        )
        defer { try? FileManager.default.removeItem(at: tempURL) }

        isUploadingMedia = true
        mediaUploadProgress = 0
        defer { if session.id == sessionID { isUploadingMedia = false } }

        let url = try await mediaClient.uploadMedia(
            account: account,
            token: token,
            fileURL: tempURL,
            filename: prepared.filename,
            contentType: prepared.contentType,
            onProgress: { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard self?.session.id == sessionID else { return }
                    self?.mediaUploadProgress = progress
                }
            }
        )
        if refreshAfter, session.id == sessionID {
            await refreshMedia()
        }
        return url
    }

    func uploadVideoFile(siteID: SiteID, at fileURL: URL, filename: String? = nil, refreshAfter: Bool = true) async throws -> URL {
        let sessionID = session.id
        guard selectedSiteID == siteID, let account = selectedAccount else { throw DraftSyncError.accountNotFound }
        guard let token = try tokenStore.loadToken(forAccountID: account.id) else {
            throw DraftSyncError.missingAccessToken
        }
        let prepared = try MediaTranscoder.validateVideoForUpload(fileURL: fileURL, filename: filename)
        isUploadingMedia = true
        mediaUploadProgress = 0
        defer { if session.id == sessionID { isUploadingMedia = false } }

        let url = try await mediaClient.uploadMedia(
            account: account,
            token: token,
            fileURL: prepared.fileURL,
            filename: prepared.filename,
            contentType: prepared.contentType,
            onProgress: { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard self?.session.id == sessionID else { return }
                    self?.mediaUploadProgress = progress
                }
            }
        )
        if refreshAfter, session.id == sessionID {
            await refreshMedia()
        }
        return url
    }

    // MARK: - Helpers

    func copyToClipboard(_ text: String, label: String = "Copied to clipboard") {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
        showInfoToast(label, systemImage: "doc.on.doc")
    }
}
