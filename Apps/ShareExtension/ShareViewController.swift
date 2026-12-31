import Foundation
import MPCMSKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct SharedPayload: Sendable {
    var draftID: UUID = UUID()
    var sharedURL: URL?
    var title: String = ""
    var text: String = ""
    var attachments: [DraftAttachment] = []
    var warnings: [String] = []
}

@MainActor
private enum SharePayloadExtractor {
    static func extract(from items: [NSExtensionItem], storage: AppGroupStorage) async -> SharedPayload {
        var payload = SharedPayload()

        for item in items {
            if let attrTitle = item.attributedTitle?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !attrTitle.isEmpty, payload.title.isEmpty
            {
                payload.title = attrTitle
            }
            if let attrContent = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !attrContent.isEmpty, payload.text.isEmpty
            {
                payload.text = attrContent
            }

            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                    switch await stageFile(
                        from: provider,
                        typeIdentifier: UTType.movie.identifier,
                        kind: .video,
                        defaultExt: "mov",
                        draftID: payload.draftID,
                        storage: storage
                    ) {
                    case .success(let att):
                        payload.attachments.append(att)
                    case .failure(let error):
                        payload.warnings.append("Could not attach video: \(error.localizedDescription)")
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    switch await stageImage(
                        from: provider,
                        draftID: payload.draftID,
                        storage: storage
                    ) {
                    case .success(let att):
                        payload.attachments.append(att)
                    case .failure(let error):
                        payload.warnings.append("Could not attach image: \(error.localizedDescription)")
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                          payload.sharedURL == nil
                {
                    if let url = await loadWebURL(from: provider) {
                        payload.sharedURL = url
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          payload.text.isEmpty
                {
                    if let text = await loadText(from: provider) {
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if payload.sharedURL == nil,
                           let directURL = URL(string: trimmed),
                           SecureRedirectPolicy.isHTTPOrHTTPS(directURL)
                        {
                            payload.sharedURL = directURL
                        } else {
                            payload.text = text
                        }
                    }
                }
            }
        }

        return payload
    }

    /// Only accepts `http://` or `https://` URLs so local `file://` paths from Finder/Files
    /// are never leaked into a public `bookmark-of` post.
    private static func loadWebURL(from provider: NSItemProvider) async -> URL? {
        if provider.canLoadObject(ofClass: URL.self) {
            let direct: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url, SecureRedirectPolicy.isHTTPOrHTTPS(url) {
                        continuation.resume(returning: url)
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
            if let direct {
                return direct
            }
        }

        if provider.canLoadObject(ofClass: NSURL.self) {
            let bridged: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                    if let url = object as? URL, SecureRedirectPolicy.isHTTPOrHTTPS(url) {
                        continuation.resume(returning: url)
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
            if let bridged {
                return bridged
            }
        }

        return await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.url.identifier) { data, _ in
                guard let data else {
                    continuation.resume(returning: nil)
                    return
                }
                let candidate: URL?
                if let raw = String(data: data, encoding: .utf8),
                   let parsed = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                   SecureRedirectPolicy.isHTTPOrHTTPS(parsed)
                {
                    candidate = parsed
                } else if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any],
                          let raw = plist.first as? String,
                          let parsed = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                          SecureRedirectPolicy.isHTTPOrHTTPS(parsed)
                {
                    candidate = parsed
                } else {
                    candidate = nil
                }
                continuation.resume(returning: candidate)
            }
        }
    }

    private static func stageImage(
        from provider: NSItemProvider,
        draftID: UUID,
        storage: AppGroupStorage
    ) async -> Result<DraftAttachment, Error> {
        let fileResult = await stageFile(
            from: provider,
            typeIdentifier: UTType.image.identifier,
            kind: .photo,
            defaultExt: "jpg",
            draftID: draftID,
            storage: storage
        )
        if case .success = fileResult {
            return fileResult
        }

        // Fallback 1: in-memory image data representation (common for iOS Screenshot sheet / Safari Share Image).
        let rawData: Data? = await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
        if let rawData, !rawData.isEmpty {
            return stageInMemoryImageData(rawData, draftID: draftID, storage: storage)
        }

        #if canImport(UIKit)
        // Fallback 2: UIImage object representation (convert to Data inside @Sendable closure for Swift 6 safety).
        if provider.canLoadObject(ofClass: UIImage.self) {
            let uiImageData: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: UIImage.self) { object, _ in
                    let encoded = (object as? UIImage).flatMap { image in
                        image.pngData() ?? image.jpegData(compressionQuality: 0.9)
                    }
                    continuation.resume(returning: encoded)
                }
            }
            if let uiImageData, !uiImageData.isEmpty {
                return stageInMemoryImageData(uiImageData, draftID: draftID, storage: storage)
            }
        }
        #endif

        return fileResult
    }

    private static func stageInMemoryImageData(
        _ data: Data,
        draftID: UUID,
        storage: AppGroupStorage
    ) -> Result<DraftAttachment, Error> {
        guard Int64(data.count) <= MediaTranscoder.maxInputImageBytes else {
            return .failure(MediaTranscoderError.imageTooLarge(limitMB: Int(MediaTranscoder.maxInputImageBytes / (1024 * 1024))))
        }
        let detectedType = MediaTranscoder.detectImageContentType(data) ?? "image/png"
        let ext: String
        switch detectedType {
        case "image/jpeg": ext = "jpg"
        case "image/webp": ext = "webp"
        case "image/gif": ext = "gif"
        case "image/avif": ext = "avif"
        default: ext = "png"
        }
        let attID = UUID()
        let shortID = attID.uuidString.prefix(8).lowercased()
        let filename = "shared-image-\(shortID).\(ext)"
        do {
            let relPath = try storage.stageData(
                data,
                draftID: draftID,
                attachmentID: attID,
                fileExtension: ext
            )
            let attachment = DraftAttachment(
                id: attID,
                kind: .photo,
                filename: filename,
                contentType: detectedType,
                localRelativePath: relPath
            )
            return .success(attachment)
        } catch {
            return .failure(error)
        }
    }

    private static func loadText(from provider: NSItemProvider) async -> String? {
        guard provider.canLoadObject(ofClass: String.self) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: String.self) { text, _ in
                continuation.resume(returning: text)
            }
        }
    }

    /// Streams file representations directly onto disk in the shared DraftMedia container
    /// to keep Share Extension memory well under iOS's 120 MB limit.
    private static func stageFile(
        from provider: NSItemProvider,
        typeIdentifier: String,
        kind: DraftAttachment.Kind,
        defaultExt: String,
        draftID: UUID,
        storage: AppGroupStorage
    ) async -> Result<DraftAttachment, Error> {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { fileURL, error in
                if let error {
                    continuation.resume(returning: .failure(error))
                    return
                }
                guard let fileURL else {
                    continuation.resume(returning: .failure(MediaTranscoderError.unreadableImage))
                    return
                }
                let attID = UUID()
                let ext = fileURL.pathExtension.isEmpty ? defaultExt : fileURL.pathExtension
                let filename = fileURL.lastPathComponent.isEmpty ? "shared.\(ext)" : fileURL.lastPathComponent
                let contentType = UTType(filenameExtension: ext)?.preferredMIMEType
                    ?? (kind == .video ? "video/quicktime" : "image/jpeg")

                do {
                    if kind == .photo {
                        try MediaTranscoder.validateInputImageFileSize(at: fileURL)
                    } else {
                        _ = try MediaTranscoder.validateVideoForUpload(fileURL: fileURL, filename: filename)
                    }
                    let relPath = try storage.stageFile(
                        from: fileURL,
                        draftID: draftID,
                        attachmentID: attID,
                        fileExtension: ext
                    )
                    let attachment = DraftAttachment(
                        id: attID,
                        kind: kind,
                        filename: filename,
                        contentType: contentType,
                        localRelativePath: relPath
                    )
                    continuation.resume(returning: .success(attachment))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }
    }
}

private struct ShareLoadingView: View {
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                ProgressView()
                Text("Preparing shared item…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Share to Micropub Studio")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }
}

@MainActor
private func cleanupAbandonedDraft(draftID: UUID, storage: AppGroupStorage) {
    storage.cleanupDraftMedia(draftID: draftID)
    if let container = try? storage.makeModelContainer() {
        let context = ModelContext(container)
        let targetID = draftID
        let descriptor = FetchDescriptor<LocalDraft>(predicate: #Predicate { $0.id == targetID })
        if let drafts = try? context.fetch(descriptor) {
            for draft in drafts {
                context.delete(draft)
            }
            try? context.save()
        }
    }
}

#if canImport(UIKit)
final class ShareViewController: UIViewController {
    private let storage = AppGroupStorage()
    private var currentHost: UIViewController?
    private var extractionTask: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        embed(
            UIHostingController(
                rootView: ShareLoadingView(onCancel: { [weak self] in
                    self?.extractionTask?.cancel()
                    self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
                })
            )
        )

        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        extractionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let payload = await SharePayloadExtractor.extract(from: items, storage: self.storage)
            guard !Task.isCancelled else {
                cleanupAbandonedDraft(draftID: payload.draftID, storage: self.storage)
                return
            }
            self.embedComposer(payload: payload)
        }
    }

    private func embedComposer(payload: SharedPayload) {
        let rootView = ShareComposerView(
            initialPayload: payload,
            storage: storage,
            onFinish: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            },
            onCancel: { [weak self] in
                if let self {
                    cleanupAbandonedDraft(draftID: payload.draftID, storage: self.storage)
                }
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
        )
        embed(UIHostingController(rootView: rootView))
    }

    private func embed(_ child: UIViewController) {
        if let existing = currentHost {
            existing.willMove(toParent: nil)
            existing.view.removeFromSuperview()
            existing.removeFromParent()
        }
        addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child.view)
        NSLayoutConstraint.activate([
            child.view.topAnchor.constraint(equalTo: view.topAnchor),
            child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        child.didMove(toParent: self)
        currentHost = child
    }
}
#elseif canImport(AppKit)
final class ShareViewController: NSViewController {
    private let storage = AppGroupStorage()
    private var currentHost: NSViewController?
    private var extractionTask: Task<Void, Never>?

    override func loadView() {
        self.view = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 540))
        self.preferredContentSize = NSSize(width: 480, height: 540)
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        let loadingHost = NSHostingController(
            rootView: ShareLoadingView(onCancel: { [weak self] in
                self?.extractionTask?.cancel()
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            })
        )
        loadingHost.sizingOptions = .preferredContentSize
        embed(loadingHost)

        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        extractionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let payload = await SharePayloadExtractor.extract(from: items, storage: self.storage)
            guard !Task.isCancelled else {
                cleanupAbandonedDraft(draftID: payload.draftID, storage: self.storage)
                return
            }
            self.embedComposer(payload: payload)
        }
    }

    private func embedComposer(payload: SharedPayload) {
        let rootView = ShareComposerView(
            initialPayload: payload,
            storage: storage,
            onFinish: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            },
            onCancel: { [weak self] in
                if let self {
                    cleanupAbandonedDraft(draftID: payload.draftID, storage: self.storage)
                }
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = .preferredContentSize
        embed(hosting)
    }

    private func embed(_ child: NSViewController) {
        if let existing = currentHost {
            existing.view.removeFromSuperview()
            existing.removeFromParent()
        }
        addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child.view)
        NSLayoutConstraint.activate([
            child.view.topAnchor.constraint(equalTo: view.topAnchor),
            child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        currentHost = child
    }
}
#endif
