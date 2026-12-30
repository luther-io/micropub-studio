import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct PreparedImageUpload: Sendable, Equatable {
    public let data: Data
    public let filename: String
    public let contentType: String
    public let wasTranscoded: Bool

    public init(data: Data, filename: String, contentType: String, wasTranscoded: Bool) {
        self.data = data
        self.filename = filename
        self.contentType = contentType
        self.wasTranscoded = wasTranscoded
    }
}

public struct PreparedVideoUpload: Sendable, Equatable {
    public let fileURL: URL
    public let filename: String
    public let contentType: String
    public let sizeBytes: Int64

    public init(fileURL: URL, filename: String, contentType: String, sizeBytes: Int64) {
        self.fileURL = fileURL
        self.filename = filename
        self.contentType = contentType
        self.sizeBytes = sizeBytes
    }
}

public enum MediaTranscoderError: LocalizedError, Sendable, Equatable {
    case unreadableImage
    case imageTooLarge(limitMB: Int)
    case encodingFailed
    case unreadableVideo
    case unsupportedVideoFormat
    case videoTooLarge(limitMB: Int)

    public var errorDescription: String? {
        switch self {
        case .unreadableImage:
            "Could not decode the selected image."
        case .imageTooLarge(let limit):
            "Image exceeds the \(limit) MB server or memory safety limit."
        case .encodingFailed:
            "Could not convert the image to JPEG."
        case .unreadableVideo:
            "Could not read the selected video file."
        case .unsupportedVideoFormat:
            "Unsupported video format. Please select an MP4 or MOV video."
        case .videoTooLarge(let limit):
            "Video exceeds the \(limit) MB server upload limit."
        }
    }
}

/// Prepares images and videos for `mpcms_server`:
/// - Guards against image decompression bombs before decoding pixels.
/// - Images already in JPEG, PNG, WebP, GIF, or AVIF (<= 20 MB) pass through untouched unless `stripGPSMetadata` is enabled and GPS is present.
/// - HEIC / HEIF / TIFF / large images convert to JPEG via ImageIO while preserving EXIF (and GPS unless `stripGPSMetadata` is true), downsampling straight from ImageIO for >16 MP images to stay within iOS Share Extension memory limits.
/// - Videos validate MP4/MOV `ftyp` magic bytes and the 90 MB server cap without loading bytes into RAM.
public enum MediaTranscoder {
    public static let maxImageBytes = 20 * 1024 * 1024
    public static let maxInputImageBytes: Int64 = 100 * 1024 * 1024
    public static let maxVideoBytes: Int64 = 90 * 1024 * 1024
    /// Images above 16 MP (e.g. 48 MP iPhone HEIC) use memory-safe ImageIO thumbnail decode rather than full-resolution RGBA allocation.
    public static let maxFullDecodePixels: Int64 = 16_000_000
    /// Reject extreme decompression bombs (> 100 MP).
    public static let maxAllowedPixels: Int64 = 100_000_000

    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let disallowedVideoBrands: Set<String> = [
        "avif", "avis", "avio",
        "heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs",
        "mif1", "msf1", "miaf", "jpeg", "crx ", "M4A ", "M4B ", "M4P ",
    ]

    /// Matches `mpcms_server/apps/server/src/media/media-service.ts#detectMediaContentType`.
    public static func detectImageContentType(_ data: Data) -> String? {
        guard data.count >= 12 else { return nil }
        let bytes = [UInt8](data.prefix(64))

        if bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return "image/jpeg"
        }
        if bytes.prefix(8).elementsEqual(pngSignature) {
            return "image/png"
        }
        if let gif = String(bytes: bytes[0..<6], encoding: .ascii),
           gif == "GIF87a" || gif == "GIF89a"
        {
            return "image/gif"
        }
        if let riff = String(bytes: bytes[0..<4], encoding: .ascii),
           let webp = String(bytes: bytes[8..<12], encoding: .ascii),
           riff == "RIFF", webp == "WEBP"
        {
            return "image/webp"
        }
        if let ftyp = String(bytes: bytes[4..<8], encoding: .ascii), ftyp == "ftyp" {
            let boxSize =
                (UInt32(bytes[0]) << 24)
                | (UInt32(bytes[1]) << 16)
                | (UInt32(bytes[2]) << 8)
                | UInt32(bytes[3])
            if boxSize >= 16, boxSize % 4 == 0, Int(boxSize) <= data.count {
                let boxEnd = min(Int(boxSize), bytes.count)
                var offset = 8
                while offset + 4 <= boxEnd {
                    if offset != 12,
                       let brand = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii),
                       brand == "avif" || brand == "avis"
                    {
                        return "image/avif"
                    }
                    offset += 4
                }
            }
        }
        return nil
    }

    /// Matches `mpcms_server/apps/server/src/media/video.ts#detectVideoContentType`.
    public static func detectVideoContentType(_ head: Data) -> String? {
        guard head.count >= 12 else { return nil }
        let bytes = [UInt8](head.prefix(12))
        guard let boxType = String(bytes: bytes[4..<8], encoding: .ascii), boxType == "ftyp" else {
            return nil
        }
        guard let brand = String(bytes: bytes[8..<12], encoding: .ascii) else {
            return nil
        }
        if brand == "qt  " {
            return "video/quicktime"
        }
        if disallowedVideoBrands.contains(brand) {
            return nil
        }
        return "video/mp4"
    }

    public static func validateInputImageFileSize(at fileURL: URL) throws {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size > 0
        else {
            throw MediaTranscoderError.unreadableImage
        }
        guard size <= maxInputImageBytes else {
            throw MediaTranscoderError.imageTooLarge(limitMB: Int(maxInputImageBytes / (1024 * 1024)))
        }
    }

    public static func prepareImageForUpload(
        data: Data,
        filename: String,
        maxBytes: Int = maxImageBytes,
        stripGPSMetadata: Bool = false
    ) throws -> PreparedImageUpload {
        guard Int64(data.count) <= maxInputImageBytes else {
            throw MediaTranscoderError.imageTooLarge(limitMB: Int(maxInputImageBytes / (1024 * 1024)))
        }

        let detected = detectImageContentType(data)
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        let sourceProperties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]

        // Check pixel dimensions BEFORE any pixel decode to defend against decompression bombs.
        let pixelWidth = (sourceProperties[kCGImagePropertyPixelWidth] as? NSNumber)?.int64Value ?? 0
        let pixelHeight = (sourceProperties[kCGImagePropertyPixelHeight] as? NSNumber)?.int64Value ?? 0
        let totalPixels = pixelWidth * pixelHeight
        if totalPixels > maxAllowedPixels {
            throw MediaTranscoderError.imageTooLarge(limitMB: maxBytes / (1024 * 1024))
        }

        let hasGPS = sourceProperties[kCGImagePropertyGPSDictionary] != nil
        let needsStrip = stripGPSMetadata && hasGPS

        if let detected, data.count <= maxBytes, !needsStrip {
            return PreparedImageUpload(
                data: data,
                filename: filename,
                contentType: detected,
                wasTranscoded: false
            )
        }

        guard let source, CGImageSourceGetCount(source) > 0 else {
            throw MediaTranscoderError.unreadableImage
        }

        var metadata = sourceProperties
        if stripGPSMetadata {
            metadata.removeValue(forKey: kCGImagePropertyGPSDictionary)
        }
        let jpegFilename = replaceExtension(of: filename, with: "jpg")

        // Only full-decode images <= 16 MP; larger images (e.g. 48 MP HEIC) go directly to thumbnail decode
        // so peak memory stays well below iOS Share Extension's 120 MB cap.
        if totalPixels <= maxFullDecodePixels {
            let decodeOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            for quality in [0.92, 0.85, 0.75] {
                let encoded: Data? = autoreleasepool {
                    guard let fullImage = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary) else {
                        return nil
                    }
                    return encodeJPEG(image: fullImage, metadata: metadata, quality: quality)
                }
                if let encoded, encoded.count <= maxBytes {
                    return PreparedImageUpload(
                        data: encoded,
                        filename: jpegFilename,
                        contentType: "image/jpeg",
                        wasTranscoded: true
                    )
                }
            }
        }

        // Memory-safe downsampling path keeping EXIF/TIFF (and GPS unless stripped) intact.
        for maxPixelSize in [4096, 3000, 2400, 1920] {
            let encoded: Data? = autoreleasepool {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCache: false,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                ]
                guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                    return nil
                }
                var adjustedMeta = metadata
                adjustedMeta[kCGImagePropertyOrientation] = 1
                if var tiff = adjustedMeta[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                    tiff[kCGImagePropertyTIFFOrientation] = 1
                    adjustedMeta[kCGImagePropertyTIFFDictionary] = tiff
                }
                return encodeJPEG(image: thumb, metadata: adjustedMeta, quality: 0.85)
            }
            if let encoded, encoded.count <= maxBytes {
                return PreparedImageUpload(
                    data: encoded,
                    filename: jpegFilename,
                    contentType: "image/jpeg",
                    wasTranscoded: true
                )
            }
        }

        throw MediaTranscoderError.imageTooLarge(limitMB: maxBytes / (1024 * 1024))
    }

    public static func validateVideoForUpload(
        fileURL: URL,
        filename: String? = nil,
        maxBytes: Int64 = maxVideoBytes
    ) throws -> PreparedVideoUpload {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        } catch {
            throw MediaTranscoderError.unreadableVideo
        }

        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            throw MediaTranscoderError.unreadableVideo
        }
        guard size <= maxBytes else {
            throw MediaTranscoderError.videoTooLarge(limitMB: Int(maxBytes / (1024 * 1024)))
        }

        let head: Data
        do {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            head = (try handle.read(upToCount: 16)) ?? Data()
        } catch {
            throw MediaTranscoderError.unreadableVideo
        }

        guard let contentType = detectVideoContentType(head) else {
            throw MediaTranscoderError.unsupportedVideoFormat
        }

        let resolvedName = filename?.isEmpty == false ? filename! : fileURL.lastPathComponent
        return PreparedVideoUpload(
            fileURL: fileURL,
            filename: resolvedName,
            contentType: contentType,
            sizeBytes: size
        )
    }

    /// Generates a low-memory downsampled `CGImage` thumbnail from a local photo or video file.
    public static func makeThumbnail(
        forFileURL url: URL,
        maxPixelSize: Int = 200,
        isVideo: Bool = false
    ) async -> CGImage? {
        if isVideo {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
            return try? await generator.image(at: .zero).image
        }

        return autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCache: false,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
    }

    private static func encodeJPEG(
        image: CGImage,
        metadata: [CFString: Any],
        quality: Double
    ) -> Data? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            out as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        var props = metadata
        props[kCGImageDestinationLossyCompressionQuality] = quality
        CGImageDestinationAddImage(destination, image, props as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return out as Data
    }

    private static func replaceExtension(of filename: String, with newExt: String) -> String {
        let url = URL(fileURLWithPath: filename)
        let stem = url.deletingPathExtension().lastPathComponent
        return (stem.isEmpty ? "photo" : stem) + "." + newExt
    }
}
