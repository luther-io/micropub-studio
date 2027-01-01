import Foundation
import Network
import Observation
import SwiftData

public enum DraftSyncError: LocalizedError, Sendable, Equatable {
    case draftNotFound
    case accountNotFound
    case siteUnavailable
    case missingAccessToken
    case missingStagedAttachment(String)

    public var errorDescription: String? {
        switch self {
        case .draftNotFound:
            "Draft could not be found."
        case .accountNotFound:
            "The site account for this draft is no longer signed in."
        case .siteUnavailable:
            "The original Site is unavailable or unknown. Check Site access in Settings → Servers."
        case .missingAccessToken:
            "No access token found for this site. Please sign in again."
        case .missingStagedAttachment(let name):
            "Staged attachment '\(name)' is missing from local storage."
        }
    }
}

@MainActor
@Observable
public final class DraftSyncEngine {
    public private(set) var isOnline: Bool = true
    public private(set) var syncingDraftIDs: Set<UUID> = []

    public var onBecameOnline: (@MainActor () async -> Void)?

    private let micropubClient: MicropubClient
    private let mediaClient: MediaClient
    private let storage: AppGroupStorage
    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "io.luther.mpcms-studio.path-monitor")

    public init(
        micropubClient: MicropubClient = MicropubClient(),
        mediaClient: MediaClient = MediaClient(),
        storage: AppGroupStorage = AppGroupStorage(),
        startMonitoringNetwork: Bool = true
    ) {
        self.micropubClient = micropubClient
        self.mediaClient = mediaClient
        self.storage = storage
        if startMonitoringNetwork {
            startNetworkMonitoring()
        }
    }

    public func startNetworkMonitoring() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasOffline = !self.isOnline
                self.isOnline = online
                if wasOffline, online {
                    await self.onBecameOnline?()
                }
            }
        }
        monitor.start(queue: monitorQueue)
        pathMonitor = monitor
    }

    public func stopNetworkMonitoring() {
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    @discardableResult
    public func syncDraft(
        id draftID: UUID,
        modelContext: ModelContext,
        accounts: [Account],
        tokenStore: any TokenStore,
        stripGPSMetadata: Bool = false,
        onUploadProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        guard !syncingDraftIDs.contains(draftID) else {
            throw MicropubError.conflict("This draft is already syncing.")
        }
        guard let draft = fetchDraft(id: draftID, in: modelContext) else {
            throw DraftSyncError.draftNotFound
        }
        var snapshot = draft.toSnapshot()

        guard let account = accounts.account(for: snapshot.siteID) else {
            let error: DraftSyncError = accounts.contains { $0.id == snapshot.accountID } ? .siteUnavailable : .accountNotFound
            draft.syncState = .failed
            draft.lastError = error.localizedDescription
            try? modelContext.save()
            throw error
        }
        if snapshot.targetVisibility == .private && !account.supportsPrivateVisibility {
            draft.syncState = .failed
            draft.lastError = ReadLaterError.privateVisibilityUnsupported.localizedDescription
            try? modelContext.save()
            throw ReadLaterError.privateVisibilityUnsupported
        }
        if let vis = snapshot.targetVisibility, vis != .public, !account.supportedVisibilities.contains(vis) {
            let error = MicropubError.badRequest("This site does not advertise '\(vis.rawValue)' visibility in q=config.")
            draft.syncState = .failed
            draft.lastError = error.localizedDescription
            try? modelContext.save()
            throw error
        }
        guard let token = try tokenStore.loadToken(forAccountID: account.id), !token.isEmpty else {
            draft.syncState = .failed
            draft.lastError = DraftSyncError.missingAccessToken.localizedDescription
            try? modelContext.save()
            throw DraftSyncError.missingAccessToken
        }

        syncingDraftIDs.insert(draftID)
        draft.syncState = .syncing
        draft.lastError = nil
        try? modelContext.save()
        defer { syncingDraftIDs.remove(draftID) }

        do {
            // 1. Upload pending media attachments sequentially, persisting each remoteURL immediately
            // so retries after a mid-sync failure never re-upload already succeeded files.
            let pendingCount = snapshot.attachments.filter { $0.remoteURL == nil }.count
            var completedCount = 0

            for idx in snapshot.attachments.indices {
                if snapshot.attachments[idx].remoteURL != nil { continue }
                let attachment = snapshot.attachments[idx]
                guard let relPath = attachment.localRelativePath else {
                    throw DraftSyncError.missingStagedAttachment(attachment.filename)
                }
                let localURL = try storage.safeFileURL(forRelativePath: relPath)
                guard FileManager.default.fileExists(atPath: localURL.path) else {
                    throw DraftSyncError.missingStagedAttachment(attachment.filename)
                }

                let uploadFileURL: URL
                let uploadFilename: String
                let uploadContentType: String
                var tempConvertedURL: URL?

                switch attachment.kind {
                case .photo:
                    let prepared: PreparedImageUpload = try autoreleasepool {
                        try MediaTranscoder.validateInputImageFileSize(at: localURL)
                        let rawData = try Data(contentsOf: localURL)
                        return try MediaTranscoder.prepareImageForUpload(
                            data: rawData,
                            filename: attachment.filename,
                            stripGPSMetadata: stripGPSMetadata
                        )
                    }
                    if prepared.wasTranscoded {
                        let tmp = FileManager.default.temporaryDirectory
                            .appendingPathComponent("mpcms-transcode-\(UUID().uuidString).jpg")
                        FileManager.default.createFile(
                            atPath: tmp.path,
                            contents: prepared.data,
                            attributes: [.posixPermissions: 0o600]
                        )
                        tempConvertedURL = tmp
                        uploadFileURL = tmp
                    } else {
                        uploadFileURL = localURL
                    }
                    uploadFilename = prepared.filename
                    uploadContentType = prepared.contentType

                case .video:
                    let prepared = try MediaTranscoder.validateVideoForUpload(
                        fileURL: localURL,
                        filename: attachment.filename
                    )
                    uploadFileURL = prepared.fileURL
                    uploadFilename = prepared.filename
                    uploadContentType = prepared.contentType
                }

                defer {
                    if let tempConvertedURL {
                        try? FileManager.default.removeItem(at: tempConvertedURL)
                    }
                }

                let baseCompleted = completedCount
                let totalPending = max(pendingCount, 1)
                let remoteURL = try await mediaClient.uploadMedia(
                    account: account,
                    token: token,
                    fileURL: uploadFileURL,
                    filename: uploadFilename,
                    contentType: uploadContentType,
                    onProgress: { fileProgress in
                        let overall = (Double(baseCompleted) + fileProgress) / Double(totalPending)
                        onUploadProgress?(overall)
                    }
                )

                completedCount += 1
                snapshot.attachments[idx].remoteURL = remoteURL
                if let liveDraft = fetchDraft(id: draftID, in: modelContext) {
                    liveDraft.attachments = snapshot.attachments
                    liveDraft.updatedAt = Date()
                    try? modelContext.save()
                }
            }

            // 2. Submit Micropub create or update.
            let postInput = snapshot.toPostDraftInput()
            let canonicalURL: URL
            if let existingURLString = snapshot.remoteURL,
               let existingURL = URL(string: existingURLString)
            {
                // Prefer the persisted baseline captured when editing began so offline updates accurately
                // emit `delete` keys even when `fetchPost` fails or the token lacks `read` scope.
                let original: MicropubPost?
                if let savedOriginal = snapshot.originalPost {
                    original = savedOriginal
                } else {
                    original = try? await micropubClient.fetchPost(
                        account: account,
                        token: token,
                        url: existingURL
                    )
                }
                canonicalURL = try await micropubClient.updatePost(
                    account: account,
                    token: token,
                    url: existingURL,
                    original: original,
                    updated: postInput
                )
            } else {
                canonicalURL = try await micropubClient.createPost(
                    account: account,
                    token: token,
                    draft: postInput
                )
            }

            // 3. Clean up staged files and remove synced LocalDraft.
            storage.cleanupDraftMedia(draftID: draftID)
            if let liveDraft = fetchDraft(id: draftID, in: modelContext) {
                modelContext.delete(liveDraft)
                try? modelContext.save()
            }
            return canonicalURL
        } catch {
            if let liveDraft = fetchDraft(id: draftID, in: modelContext) {
                let isOfflineError = Self.isTransientNetworkError(error)
                liveDraft.syncState = isOfflineError ? .queued : .failed
                liveDraft.lastError = error.localizedDescription
                liveDraft.updatedAt = Date()
                try? modelContext.save()
            }
            throw error
        }
    }

    @discardableResult
    public func syncAllQueued(
        modelContext: ModelContext,
        accounts: [Account],
        tokenStore: any TokenStore,
        siteID: SiteID? = nil,
        stripGPSMetadata: Bool = false
    ) async -> [UUID: Result<URL, Error>] {
        let queuedRaw = DraftSyncState.queued.rawValue
        let descriptor = FetchDescriptor<LocalDraft>(
            predicate: #Predicate { $0.syncStateRaw == queuedRaw },
            sortBy: [SortDescriptor(\.createdAt)]
        )
        let queuedDrafts = (try? modelContext.fetch(descriptor)) ?? []
        let ids = queuedDrafts.filter { siteID == nil || $0.siteID == siteID }.map(\.id)

        var results: [UUID: Result<URL, Error>] = [:]
        for id in ids {
            do {
                let url = try await syncDraft(
                    id: id,
                    modelContext: modelContext,
                    accounts: accounts,
                    tokenStore: tokenStore,
                    stripGPSMetadata: stripGPSMetadata
                )
                results[id] = .success(url)
            } catch {
                results[id] = .failure(error)
            }
        }
        return results
    }

    private func fetchDraft(id: UUID, in modelContext: ModelContext) -> LocalDraft? {
        let descriptor = FetchDescriptor<LocalDraft>(
            predicate: #Predicate { $0.id == id }
        )
        return (try? modelContext.fetch(descriptor))?.first
    }

    public static func isTransientNetworkError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet,
             .networkConnectionLost,
             .timedOut,
             .cannotFindHost,
             .cannotConnectToHost,
             .dnsLookupFailed,
             .dataNotAllowed,
             .internationalRoamingOff:
            return true
        default:
            return false
        }
    }
}
