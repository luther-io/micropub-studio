import Darwin
import Foundation
import SwiftData

public enum EditorLayoutPreference: String, CaseIterable, Codable, Sendable, Identifiable {
    case split
    case full

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .split: "Split"
        case .full: "Full"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self))?.lowercased() ?? "split"
        switch raw {
        case "full", "write":
            self = .full
        default:
            self = .split
        }
    }
}

public struct StoredAppSettings: Sendable, Codable, Equatable {
    public var accounts: [Account]
    public var selectedAccountID: UUID?
    public var selectedDestinationUID: String?
    public var selectedSiteID: SiteID? {
        accounts.selection(restoring: selectedAccountID.map { SiteID(accountID: $0, uid: selectedDestinationUID) })
    }
    public var indieAuthConfig: IndieAuthClientConfig
    public var defaultPostStatus: PostStatus
    public var defaultPostType: PostType
    public var defaultEditorLayout: EditorLayoutPreference
    public var autoSyncEnabled: Bool
    public var includeGPSLocation: Bool
    public var allowLocalhostTesting: Bool

    public init(
        accounts: [Account] = [],
        selectedAccountID: UUID? = nil,
        selectedDestinationUID: String? = nil,
        indieAuthConfig: IndieAuthClientConfig = IndieAuthClientConfig(),
        defaultPostStatus: PostStatus = .published,
        defaultPostType: PostType = .note,
        defaultEditorLayout: EditorLayoutPreference = .split,
        autoSyncEnabled: Bool = true,
        includeGPSLocation: Bool = true,
        allowLocalhostTesting: Bool = false
    ) {
        self.accounts = accounts
        self.selectedAccountID = selectedAccountID
        self.selectedDestinationUID = selectedDestinationUID
        self.indieAuthConfig = indieAuthConfig
        self.defaultPostStatus = defaultPostStatus
        self.defaultPostType = defaultPostType
        self.defaultEditorLayout = defaultEditorLayout
        self.autoSyncEnabled = autoSyncEnabled
        self.includeGPSLocation = includeGPSLocation
        self.allowLocalhostTesting = allowLocalhostTesting
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.accounts = try c.decodeIfPresent([Account].self, forKey: .accounts) ?? []
        self.selectedAccountID = try c.decodeIfPresent(UUID.self, forKey: .selectedAccountID)
        self.selectedDestinationUID = try c.decodeIfPresent(String.self, forKey: .selectedDestinationUID)
        self.indieAuthConfig = try c.decodeIfPresent(IndieAuthClientConfig.self, forKey: .indieAuthConfig) ?? IndieAuthClientConfig()
        self.defaultPostStatus = try c.decodeIfPresent(PostStatus.self, forKey: .defaultPostStatus) ?? .published
        self.defaultPostType = try c.decodeIfPresent(PostType.self, forKey: .defaultPostType) ?? .note
        self.defaultEditorLayout = try c.decodeIfPresent(EditorLayoutPreference.self, forKey: .defaultEditorLayout) ?? .split
        self.autoSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSyncEnabled) ?? true
        self.includeGPSLocation = try c.decodeIfPresent(Bool.self, forKey: .includeGPSLocation) ?? true
        self.allowLocalhostTesting = try c.decodeIfPresent(Bool.self, forKey: .allowLocalhostTesting) ?? false
    }
}

/// Manages shared file storage and SwiftData container across MPCMS Studio and its Share Extension.
public struct AppGroupStorage: Sendable {
    public static let appGroupIdentifier = "group.io.luther.mpcms-studio"

    public let baseDirectoryURL: URL
    public let isUsingAppGroupContainer: Bool

    /// Verifies that a directory can actually be created and written to inside the current sandbox.
    /// On sandboxed macOS builds without the App Groups entitlement, `containerURL(forSecurityApplicationGroupIdentifier:)`
    /// can still return a non-nil path in `~/Library/Group Containers/` that rejects writes with EACCES/Code 513.
    public static func isDirectoryWritable(_ directoryURL: URL) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let probeURL = directoryURL.appendingPathComponent(".mpcms-write-probe-\(UUID().uuidString)")
            try Data().write(to: probeURL, options: [.atomic])
            try? fm.removeItem(at: probeURL)
            return true
        } catch {
            return false
        }
    }

    public init(baseDirectoryURL: URL? = nil) {
        if let baseDirectoryURL {
            self.baseDirectoryURL = baseDirectoryURL
            self.isUsingAppGroupContainer = false
        } else if let groupURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier
        ), Self.isDirectoryWritable(groupURL) {
            self.baseDirectoryURL = groupURL
            self.isUsingAppGroupContainer = true
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDirectoryURL = appSupport.appendingPathComponent("MPCMSStudio", isDirectory: true)
            self.isUsingAppGroupContainer = false
        }
        try? FileManager.default.createDirectory(at: self.baseDirectoryURL, withIntermediateDirectories: true)
    }

    public var settingsFileURL: URL {
        baseDirectoryURL.appendingPathComponent("settings.json")
    }

    public var draftMediaDirectoryURL: URL {
        let dir = baseDirectoryURL.appendingPathComponent("DraftMedia", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public var swiftDataStoreURL: URL {
        baseDirectoryURL.appendingPathComponent("LocalDrafts.store")
    }

    public func loadSettings() -> StoredAppSettings {
        guard let data = try? Data(contentsOf: settingsFileURL),
              let decoded = try? JSONDecoder().decode(StoredAppSettings.self, from: data)
        else {
            return StoredAppSettings()
        }
        return decoded
    }

    public func saveSettings(_ settings: StoredAppSettings) throws {
        try FileManager.default.createDirectory(at: baseDirectoryURL, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(settings)
        try writeProtectedData(data, to: settingsFileURL)
    }

    public func stageFile(
        from sourceURL: URL,
        draftID: UUID,
        attachmentID: UUID,
        fileExtension: String
    ) throws -> String {
        let ext = Self.sanitizeFileExtension(fileExtension)
        let relativePath = "\(draftID.uuidString)/\(attachmentID.uuidString).\(ext)"
        let destinationURL = try safeFileURL(forRelativePath: relativePath)
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
        applyFileProtection(to: destinationURL)
        return relativePath
    }

    public func stageData(
        _ data: Data,
        draftID: UUID,
        attachmentID: UUID,
        fileExtension: String
    ) throws -> String {
        let ext = Self.sanitizeFileExtension(fileExtension)
        let relativePath = "\(draftID.uuidString)/\(attachmentID.uuidString).\(ext)"
        let destinationURL = try safeFileURL(forRelativePath: relativePath)
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeProtectedData(data, to: destinationURL)
        return relativePath
    }

    /// Resolves a staged attachment path strictly inside `draftMediaDirectoryURL`, rejecting path traversal.
    public func safeFileURL(forRelativePath relativePath: String) throws -> URL {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/") else {
            throw DraftSyncError.missingStagedAttachment(relativePath)
        }
        let base = draftMediaDirectoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = base.appendingPathComponent(trimmed).standardizedFileURL.resolvingSymlinksInPath()
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard candidate.path.hasPrefix(prefix) else {
            throw DraftSyncError.missingStagedAttachment(relativePath)
        }
        return candidate
    }

    public func fileURL(forRelativePath relativePath: String) -> URL? {
        try? safeFileURL(forRelativePath: relativePath)
    }

    public func removeStagedFile(relativePath: String) {
        if let url = try? safeFileURL(forRelativePath: relativePath) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func cleanupDraftMedia(draftID: UUID) {
        let folder = draftMediaDirectoryURL.appendingPathComponent(draftID.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
    }

    /// The app and Share extension are separate processes. The OS releases the lock on exit.
    func lockDraft(_ id: UUID) throws -> FileHandle {
        let directory = draftMediaDirectoryURL.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent(".sync").path
        let fd = open(path, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            if errno == EWOULDBLOCK { throw MicropubError.conflict("This draft is already syncing.") }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// The extension stages attachments before it inserts a draft. Give open shares a day to finish.
    public func garbageCollectOrphanedMedia(activeDraftIDs: Set<UUID>) {
        let fm = FileManager.default
        let cutoff = Date.now.addingTimeInterval(-86_400)
        guard let entries = try? fm.contentsOfDirectory(
            at: draftMediaDirectoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for entry in entries {
            guard let id = UUID(uuidString: entry.lastPathComponent), !activeDraftIDs.contains(id),
                  let modified = try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  modified < cutoff else { continue }
            try? fm.removeItem(at: entry)
        }
    }

    public func makeModelContainer(inMemory: Bool = false) throws -> ModelContainer {
        let schema = Schema([LocalDraft.self])
        let configuration: ModelConfiguration
        if inMemory {
            configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        } else {
            try FileManager.default.createDirectory(at: baseDirectoryURL, withIntermediateDirectories: true)
            configuration = ModelConfiguration(schema: schema, url: swiftDataStoreURL)
        }
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private static func sanitizeFileExtension(_ raw: String) -> String {
        let filtered = raw.unicodeScalars.filter { scalar in
            let v = scalar.value
            return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57)
        }
        let cleaned = String(String.UnicodeScalarView(filtered)).lowercased()
        return cleaned.isEmpty ? "bin" : String(cleaned.prefix(12))
    }

    private func writeProtectedData(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func applyFileProtection(to url: URL) {
        var attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #if os(iOS)
        attrs[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try? FileManager.default.setAttributes(attrs, ofItemAtPath: url.path)
    }
}
