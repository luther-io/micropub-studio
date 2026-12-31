import Foundation
import MPCMSKit
import Observation
import SwiftData
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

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
        accountID: UUID,
        initialType: PostType? = nil,
        initialMediaURL: URL? = nil,
        initialMediaIsVideo: Bool = false
    )
    case editPost(accountID: UUID, post: MicropubPost)
    case editDraft(draftID: UUID)

    var id: String {
        switch self {
        case .new(let draftID, _, _, _, _):
            "new-\(draftID.uuidString)"
        case .editPost(let accountID, let post):
            "edit-\(accountID.uuidString)-\(post.id)"
        case .editDraft(let draftID):
            "draft-\(draftID.uuidString)"
        }
    }
}

struct UndoDeleteBanner: Equatable, Identifiable {
    let id = UUID()
    let accountID: UUID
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
    var accounts: [Account] = []
    var selectedAccountID: UUID?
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
    var typeFilter: PostType?
    var searchText: String = ""
    var categories: [String] = []

    // Read Later state
    var readLaterBookmarks: [MicropubPost] = []
    var isLoadingReadLater: Bool = false
    var hasLoadedReadLater: Bool = false
    var readLaterError: String?
    var readLaterShareNotes: [URL: String] = [:]
    var readLaterReplyDrafts: [URL: String] = [:]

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
    let tokenStore: KeychainTokenStore
    let micropubClient: MicropubClient
    let readLaterClient: ReadLaterClient
    let mediaClient: MediaClient
    let indieAuthClient: IndieAuthClient
    let authCoordinator: IndieAuthSessionCoordinator
    let syncEngine: DraftSyncEngine

    var selectedAccount: Account? {
        if let selectedAccountID, let match = accounts.first(where: { $0.id == selectedAccountID }) {
            return match
        }
        return accounts.first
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
        tokenStore: KeychainTokenStore = KeychainTokenStore(accessGroup: KeychainTokenStore.sharedAccessGroup)
    ) {
        self.storage = storage
        self.tokenStore = tokenStore
        self.micropubClient = MicropubClient()
        self.readLaterClient = ReadLaterClient(micropubClient: self.micropubClient)
        self.mediaClient = MediaClient()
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
        self.selectedAccountID = saved.selectedAccountID ?? saved.accounts.first?.id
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
        syncEngine.onBecameOnline = { [weak self] in
            guard let self, self.autoSyncEnabled else { return }
            let context = ModelContext(modelContainer)
            let results = await self.syncEngine.syncAllQueued(
                modelContext: context,
                accounts: self.accounts,
                tokenStore: self.tokenStore,
                stripGPSMetadata: !self.includeGPSLocation
            )
            if results.values.contains(where: { if case .success = $0 { return true } else { return false } }) {
                await self.refreshPosts()
            }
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
        let snapshot = StoredAppSettings(
            accounts: accounts,
            selectedAccountID: selectedAccountID,
            indieAuthConfig: indieAuthConfig,
            defaultPostStatus: defaultPostStatus,
            defaultPostType: defaultPostType,
            defaultEditorLayout: defaultEditorLayout,
            autoSyncEnabled: autoSyncEnabled,
            includeGPSLocation: includeGPSLocation,
            allowLocalhostTesting: allowLocalhostTesting
        )
        do {
            try storage.saveSettings(snapshot)
        } catch {
            presentError(error)
        }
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

    func selectAccount(_ account: Account) {
        postsTask?.cancel()
        readLaterTask?.cancel()
        mediaTask?.cancel()
        categoriesTask?.cancel()

        selectedAccountID = account.id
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
        readLaterShareNotes = [:]
        readLaterReplyDrafts = [:]
        mediaAssets = []
        mediaPaging = nil
        hasLoadedMedia = false
        categories = []
        if !account.canReadDrafts {
            statusFilter = .published
        }
        persistSettings()
    }

    func addOrUpdateAccount(_ account: Account) {
        if let idx = accounts.firstIndex(where: { $0.id == account.id || $0.meURL == account.meURL }) {
            let previousID = accounts[idx].id
            if previousID != account.id {
                try? tokenStore.deleteToken(forAccountID: previousID)
            }
            accounts[idx] = account
        } else {
            accounts.append(account)
        }
        selectedAccountID = account.id
        if !account.canReadDrafts {
            statusFilter = .published
        }
        persistSettings()
    }

    func signIn(rawMeURL: String, reauthorizing accountID: UUID? = nil) async throws -> Account {
        let expectedMe = accountID.flatMap { id in accounts.first(where: { $0.id == id })?.meURL }
        let account = try await authCoordinator.signIn(
            rawMeURL: rawMeURL,
            config: indieAuthConfig,
            allowLocalhost: allowLocalhostTesting,
            existingAccountID: accountID,
            expectedMeURL: expectedMe
        )
        addOrUpdateAccount(account)
        await refreshPosts()
        await refreshCategories()
        return account
    }

    func signInWithMicroBlog() async throws -> Account {
        let account = try await authCoordinator.signInWithMicroBlog(config: indieAuthConfig)
        addOrUpdateAccount(account)
        await refreshPosts()
        await refreshCategories()
        return account
    }

    func refreshConfig(for account: Account) async {
        do {
            guard let token = try tokenStore.loadToken(forAccountID: account.id) else {
                errorMessage = "Missing access token for \(account.siteName). Please sign in again."
                errorRequiresReauth = true
                return
            }
            let allowHTTP = account.micropubEndpoint.scheme?.lowercased() == "http"
                && IndieAuthDiscovery.isLoopbackHost(account.micropubEndpoint.host)
            let config = try await micropubClient.fetchConfig(account: account, token: token)
            var updated = account
            if let mediaEP = config.mediaEndpoint,
               (try? IndieAuthDiscovery.validateEndpointURL(mediaEP, allowingHTTP: allowHTTP)) != nil
            {
                updated.mediaEndpoint = mediaEP
            }
            if !config.destinations.isEmpty {
                updated.destinations = config.destinations
                if let first = config.destinations.first {
                    updated.siteName = first.name
                    if let url = URL(string: first.uid),
                       (try? IndieAuthDiscovery.validateEndpointURL(url, allowingHTTP: allowHTTP)) != nil
                    {
                        updated.siteURL = url
                    }
                }
            }
            updated.supportedPostTypes = config.resolvedPostTypes
            updated.syndicateTargets = config.syndicateTo
            updated.supportedVisibilities = config.visibility
            addOrUpdateAccount(updated)
            showInfoToast("Configuration refreshed for \(updated.siteName)")
        } catch {
            presentError(error)
        }
    }

    /// Quietly refreshes `q=config` when an already-signed-in account hasn't recorded server
    /// visibility capabilities yet, so Read Later activates automatically after server upgrades.
    func refreshConfigSilentlyIfNeeded() async {
        guard let account = selectedAccount, account.supportedVisibilities.isEmpty else { return }
        let targetID = account.id
        guard let token = try? tokenStore.loadToken(forAccountID: targetID) else { return }
        guard let config = try? await micropubClient.fetchConfig(account: account, token: token) else { return }
        guard let idx = accounts.firstIndex(where: { $0.id == targetID }) else { return }
        var updated = accounts[idx]
        updated.supportedPostTypes = config.resolvedPostTypes
        updated.syndicateTargets = config.syndicateTo
        updated.supportedVisibilities = config.visibility
        accounts[idx] = updated
        persistSettings()
    }

    func signOut(account: Account, modelContext: ModelContext? = nil) async {
        if let token = try? tokenStore.loadToken(forAccountID: account.id) {
            let endpoint = account.revocationEndpoint ?? account.tokenEndpoint
            try? await indieAuthClient.revokeToken(revocationEndpoint: endpoint, accessToken: token)
        }
        try? tokenStore.deleteToken(forAccountID: account.id)

        // Purge any local drafts and staged GPS/media files belonging to the signed-out account.
        if let modelContext {
            let targetAccountID = account.id
            let descriptor = FetchDescriptor<LocalDraft>(
                predicate: #Predicate { $0.accountID == targetAccountID }
            )
            if let drafts = try? modelContext.fetch(descriptor) {
                for draft in drafts {
                    storage.cleanupDraftMedia(draftID: draft.id)
                    modelContext.delete(draft)
                }
                try? modelContext.save()
            }
        }

        accounts.removeAll { $0.id == account.id }
        if selectedAccountID == account.id {
            postsTask?.cancel()
            readLaterTask?.cancel()
            mediaTask?.cancel()
            categoriesTask?.cancel()
            selectedAccountID = accounts.first?.id
            posts = []
            postsPaging = nil
            hasLoadedPosts = false
            readLaterBookmarks = []
            hasLoadedReadLater = false
            readLaterError = nil
            readLaterShareNotes = [:]
            readLaterReplyDrafts = [:]
            mediaAssets = []
            mediaPaging = nil
            hasLoadedMedia = false
            categories = []
            selectedPost = nil
            selectedReadLaterBookmark = nil
            selectedDraftID = nil
            selectedMediaAsset = nil
        }
        persistSettings()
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
        postsTask?.cancel()

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isLoadingPosts = true
            defer {
                if self.selectedAccountID == targetAccountID {
                    self.isLoadingPosts = false
                    if !Task.isCancelled {
                        self.hasLoadedPosts = true
                    }
                }
            }
            do {
                guard let token = try self.tokenStore.loadToken(forAccountID: targetAccountID) else {
                    self.errorMessage = "Missing access token. Please sign in again."
                    self.errorRequiresReauth = true
                    return
                }
                let response = try await self.micropubClient.listPosts(
                    account: account,
                    token: token,
                    limit: 20,
                    offset: 0,
                    statusFilter: account.canReadDrafts ? self.statusFilter : .published
                )
                guard !Task.isCancelled, self.selectedAccountID == targetAccountID else { return }
                self.posts = response.items
                self.postsPaging = response.paging
                if let current = self.selectedPost {
                    self.selectedPost = response.items.first(where: { $0.url == current.url })
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.selectedAccountID == targetAccountID else { return }
                self.presentError(error)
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
        isLoadingPosts = true
        defer {
            if selectedAccountID == targetAccountID {
                isLoadingPosts = false
            }
        }

        do {
            guard let token = try tokenStore.loadToken(forAccountID: targetAccountID) else {
                errorMessage = "Missing access token. Please sign in again."
                errorRequiresReauth = true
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
            guard selectedAccountID == targetAccountID else { return }
            let existingURLs = Set(posts.map(\.url))
            posts.append(contentsOf: response.items.filter { !existingURLs.contains($0.url) })
            postsPaging = response.paging
        } catch {
            guard selectedAccountID == targetAccountID else { return }
            presentError(error)
        }
    }

    func refreshCategories() async {
        guard let account = selectedAccount else { return }
        let targetAccountID = account.id
        categoriesTask?.cancel()

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let token = try? self.tokenStore.loadToken(forAccountID: targetAccountID) else { return }
            if let fetched = try? await self.micropubClient.fetchCategories(account: account, token: token) {
                guard !Task.isCancelled, self.selectedAccountID == targetAccountID else { return }
                self.categories = fetched.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            }
        }
        categoriesTask = task
        await task.value
    }

    @discardableResult
    func updatePostCaption(post: MicropubPost, newContent: String) async throws -> MicropubPost {
        guard let account = selectedAccount else { throw DraftSyncError.accountNotFound }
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
    func updatePhotoAltText(post: MicropubPost, photoIndex: Int, newAlt: String) async throws -> MicropubPost {
        guard let account = selectedAccount else { throw DraftSyncError.accountNotFound }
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

    func deletePost(_ post: MicropubPost, accountID: UUID? = nil) async {
        let resolvedID = accountID ?? selectedAccount?.id
        guard let resolvedID, let account = accounts.first(where: { $0.id == resolvedID }) else { return }
        do {
            guard let token = try tokenStore.loadToken(forAccountID: account.id) else {
                errorMessage = "Missing access token."
                errorRequiresReauth = true
                return
            }
            try await micropubClient.deletePost(account: account, token: token, url: post.url)
            if selectedAccountID == account.id {
                posts.removeAll { $0.url == post.url }
                if selectedPost?.url == post.url {
                    selectedPost = nil
                }
            }
            showUndoBanner(accountID: account.id, postURL: post.url, title: post.displayTitle)
        } catch {
            presentError(error)
        }
    }

    func undoLastDelete() async {
        guard let banner = undoBanner,
              let account = accounts.first(where: { $0.id == banner.accountID })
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

    private func showUndoBanner(accountID: UUID, postURL: URL, title: String) {
        undoDismissTask?.cancel()
        let banner = UndoDeleteBanner(accountID: accountID, postURL: postURL, title: title)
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
        await refreshConfigSilentlyIfNeeded()
        guard let account = selectedAccount else { return }
        let targetAccountID = account.id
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
            guard let self else { return }
            self.isLoadingReadLater = true
            self.readLaterError = nil
            defer {
                if self.selectedAccountID == targetAccountID {
                    self.isLoadingReadLater = false
                    if !Task.isCancelled {
                        self.hasLoadedReadLater = true
                    }
                }
            }
            do {
                guard let token = try self.tokenStore.loadToken(forAccountID: targetAccountID) else {
                    self.readLaterError = "Missing access token. Please sign in again."
                    self.errorRequiresReauth = true
                    return
                }
                let fetched = try await self.readLaterClient.listAllBookmarks(
                    account: account,
                    token: token
                )
                guard !Task.isCancelled, self.selectedAccountID == targetAccountID else { return }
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
                guard self.selectedAccountID == targetAccountID else { return }
                self.readLaterError = error.localizedDescription
            }
        }
        readLaterTask = task
        await task.value
    }

    @discardableResult
    func updateReadLaterBookmarkTitle(_ bookmark: MicropubPost, newTitle: String?) async throws -> MicropubPost {
        guard let account = selectedAccount else {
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
    func saveToReadLater(rawURL: String, title: String?) async throws -> URL {
        guard let account = selectedAccount else {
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
        await refreshReadLater()
        showInfoToast("Saved to Read Later", systemImage: "bookmark.fill")
        return createdURL
    }

    func shareReadLaterBookmark(_ bookmark: MicropubPost, note: String, title: String? = nil) async throws {
        guard let account = selectedAccount else {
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
        readLaterBookmarks.removeAll { $0.url == bookmark.url }
        if selectedReadLaterBookmark?.url == bookmark.url {
            selectedReadLaterBookmark = nil
        }
        readLaterShareNotes.removeValue(forKey: bookmark.url)
        readLaterReplyDrafts.removeValue(forKey: bookmark.url)
        await refreshPosts()
        showInfoToast("Shared bookmark publicly", systemImage: "paperplane.fill")
    }

    func replyToReadLaterBookmark(_ bookmark: MicropubPost, replyText: String) async throws {
        guard let account = selectedAccount else {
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
            readLaterBookmarks.removeAll { $0.url == bookmark.url }
            if selectedReadLaterBookmark?.url == bookmark.url {
                selectedReadLaterBookmark = nil
            }
            readLaterShareNotes.removeValue(forKey: bookmark.url)
            readLaterReplyDrafts.removeValue(forKey: bookmark.url)
            await refreshPosts()
            showInfoToast("Reply published", systemImage: "arrowshape.turn.up.left.fill")
        } catch let error as ReadLaterError {
            if case .replyPublishedButBookmarkDeleteFailed = error {
                await refreshPosts()
            }
            throw error
        }
    }

    func deleteReadLaterBookmark(_ bookmark: MicropubPost) async throws {
        guard let account = selectedAccount else {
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
        readLaterBookmarks.removeAll { $0.url == bookmark.url }
        if selectedReadLaterBookmark?.url == bookmark.url {
            selectedReadLaterBookmark = nil
        }
        readLaterShareNotes.removeValue(forKey: bookmark.url)
        readLaterReplyDrafts.removeValue(forKey: bookmark.url)
        showUndoBanner(accountID: account.id, postURL: bookmark.url, title: bookmark.displayTitle)
    }

    // MARK: - Media Library

    func refreshMedia() async {
        guard let account = selectedAccount, account.canReadMedia else { return }
        let targetAccountID = account.id
        mediaTask?.cancel()

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isLoadingMedia = true
            defer {
                if self.selectedAccountID == targetAccountID {
                    self.isLoadingMedia = false
                    if !Task.isCancelled {
                        self.hasLoadedMedia = true
                    }
                }
            }
            do {
                guard let token = try self.tokenStore.loadToken(forAccountID: targetAccountID) else {
                    self.errorMessage = "Missing access token. Please sign in again."
                    self.errorRequiresReauth = true
                    return
                }
                let response = try await self.mediaClient.listMedia(
                    account: account,
                    token: token,
                    limit: 24,
                    offset: 0
                )
                guard !Task.isCancelled, self.selectedAccountID == targetAccountID else { return }
                self.mediaAssets = response.items
                self.mediaPaging = response.paging
                if let current = self.selectedMediaAsset {
                    self.selectedMediaAsset = response.items.first(where: { $0.url == current.url })
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.selectedAccountID == targetAccountID else { return }
                self.presentError(error)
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
        isLoadingMedia = true
        defer {
            if selectedAccountID == targetAccountID {
                isLoadingMedia = false
            }
        }

        do {
            guard let token = try tokenStore.loadToken(forAccountID: targetAccountID) else {
                errorMessage = "Missing access token. Please sign in again."
                errorRequiresReauth = true
                return
            }
            let response = try await mediaClient.listMedia(
                account: account,
                token: token,
                limit: paging.limit,
                offset: mediaAssets.count
            )
            guard selectedAccountID == targetAccountID else { return }
            let existing = Set(mediaAssets.map(\.url))
            mediaAssets.append(contentsOf: response.items.filter { !existing.contains($0.url) })
            mediaPaging = response.paging
        } catch {
            guard selectedAccountID == targetAccountID else { return }
            presentError(error)
        }
    }

    func uploadImageData(_ data: Data, filename: String, refreshAfter: Bool = true) async throws -> URL {
        guard let account = selectedAccount else { throw DraftSyncError.accountNotFound }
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
        defer { isUploadingMedia = false }

        let url = try await mediaClient.uploadMedia(
            account: account,
            token: token,
            fileURL: tempURL,
            filename: prepared.filename,
            contentType: prepared.contentType,
            onProgress: { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.mediaUploadProgress = progress
                }
            }
        )
        if refreshAfter {
            await refreshMedia()
        }
        return url
    }

    func uploadVideoFile(at fileURL: URL, filename: String? = nil, refreshAfter: Bool = true) async throws -> URL {
        guard let account = selectedAccount else { throw DraftSyncError.accountNotFound }
        guard let token = try tokenStore.loadToken(forAccountID: account.id) else {
            throw DraftSyncError.missingAccessToken
        }
        let prepared = try MediaTranscoder.validateVideoForUpload(fileURL: fileURL, filename: filename)
        isUploadingMedia = true
        mediaUploadProgress = 0
        defer { isUploadingMedia = false }

        let url = try await mediaClient.uploadMedia(
            account: account,
            token: token,
            fileURL: prepared.fileURL,
            filename: prepared.filename,
            contentType: prepared.contentType,
            onProgress: { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.mediaUploadProgress = progress
                }
            }
        )
        if refreshAfter {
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
