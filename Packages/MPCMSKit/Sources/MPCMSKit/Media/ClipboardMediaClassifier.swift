import Foundation
import UniformTypeIdentifiers

public struct ClipboardImageCandidate: Sendable, Equatable {
    public let type: UTType
    public let data: Data

    public init(type: UTType, data: Data) {
        self.type = type
        self.data = data
    }
}

public struct ResolvedClipboardImage: Sendable, Equatable {
    public let data: Data
    public let fileExtension: String
    public let suggestedFilename: String

    public init(data: Data, fileExtension: String, suggestedFilename: String) {
        self.data = data
        self.fileExtension = fileExtension
        self.suggestedFilename = suggestedFilename
    }
}

public enum ClipboardPasteDecision: Sendable, Equatable {
    case attachImages([ResolvedClipboardImage])
    case attachFileURLs([URL])
    case passThroughText
}

/// Platform-independent clipboard media selection and paste-intent classification.
public enum ClipboardMediaClassifier {
    /// Prefer lossless/compressed web formats before uncompressed TIFF so macOS screenshots
    /// (which expose both `public.png` and `public.tiff`) stay sharp PNGs without re-encoding.
    public static let preferredImageTypes: [UTType] = [
        .png,
        .jpeg,
        .webP,
        .gif,
        .heic,
        .tiff,
    ]

    private static let knownImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "tif", "tiff", "bmp", "avif",
    ]
    private static let knownVideoExtensions: Set<String> = [
        "mp4", "m4v", "mov",
    ]
    private static let knownImageTypes: Set<UTType> = [
        .png, .jpeg, .webP, .gif, .heic, .heif, .tiff, .bmp,
    ]

    public static func selectBestImage(
        from candidates: [ClipboardImageCandidate],
        idPrefix: String? = nil
    ) -> ResolvedClipboardImage? {
        let nonEmpty = candidates.filter { !$0.data.isEmpty }
        guard !nonEmpty.isEmpty else { return nil }

        var chosen: ClipboardImageCandidate?
        for preferred in preferredImageTypes {
            if let match = nonEmpty.first(where: { $0.type == preferred || $0.type.conforms(to: preferred) }) {
                chosen = match
                break
            }
        }
        if chosen == nil {
            chosen = nonEmpty.first(where: {
                knownImageTypes.contains($0.type) || $0.type.conforms(to: .image)
            })
        }
        guard let chosen else { return nil }

        let ext = fileExtension(for: chosen.type)
        let prefix = idPrefix ?? String(UUID().uuidString.prefix(8).lowercased())
        return ResolvedClipboardImage(
            data: chosen.data,
            fileExtension: ext,
            suggestedFilename: "pasted-image-\(prefix).\(ext)"
        )
    }

    public static func decidePaste(
        rawImages: [ResolvedClipboardImage],
        fileURLs: [URL],
        hasPlainText: Bool,
        isSingleLineFieldEditor: Bool,
        supportsVideo: Bool,
        forceAttach: Bool = false
    ) -> ClipboardPasteDecision {
        let localFileURLs = fileURLs.filter(\.isFileURL)
        if !localFileURLs.isEmpty {
            let mediaFileURLs = localFileURLs.filter { url in
                isImageFileURL(url) || (supportsVideo && isVideoFileURL(url))
            }
            if !mediaFileURLs.isEmpty && (!isSingleLineFieldEditor || forceAttach) {
                return .attachFileURLs(mediaFileURLs)
            }
            return .passThroughText
        }

        if !rawImages.isEmpty && (!hasPlainText || forceAttach) {
            return .attachImages(rawImages)
        }

        return .passThroughText
    }

    private static func isImageFileURL(_ url: URL) -> Bool {
        guard url.isFileURL, !url.pathExtension.isEmpty else { return false }
        let ext = url.pathExtension.lowercased()
        if knownImageExtensions.contains(ext) {
            return true
        }
        if let utType = UTType(filenameExtension: ext), !utType.isDynamic {
            return utType.conforms(to: .image)
        }
        return false
    }

    private static func isVideoFileURL(_ url: URL) -> Bool {
        guard url.isFileURL, !url.pathExtension.isEmpty else { return false }
        let ext = url.pathExtension.lowercased()
        if knownVideoExtensions.contains(ext) {
            return true
        }
        if let utType = UTType(filenameExtension: ext), !utType.isDynamic {
            return utType.conforms(to: .movie)
        }
        return false
    }

    private static func fileExtension(for type: UTType) -> String {
        if type == .png || type.conforms(to: .png) { return "png" }
        if type == .jpeg || type.conforms(to: .jpeg) { return "jpg" }
        if type == .webP || type.conforms(to: .webP) { return "webp" }
        if type == .gif || type.conforms(to: .gif) { return "gif" }
        if type == .heic || type.conforms(to: .heic) { return "heic" }
        if type == .tiff || type.conforms(to: .tiff) { return "tiff" }
        return type.preferredFilenameExtension ?? "png"
    }
}
