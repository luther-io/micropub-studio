import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import MPCMSKit

@Suite("Media Transcoder")
struct MediaTranscoderTests {
    private func makeSyntheticImage(type: UTType, withExifAndGPS: Bool) throws -> Data {
        let width = 32
        let height = 32
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try #require(context.makeImage())

        let out = NSMutableData()
        let dest = try #require(
            CGImageDestinationCreateWithData(out as CFMutableData, type.identifier as CFString, 1, nil)
        )
        var props: [CFString: Any] = [:]
        if withExifAndGPS {
            props[kCGImagePropertyTIFFDictionary] = [
                kCGImagePropertyTIFFMake: "FUJIFILM",
                kCGImagePropertyTIFFModel: "X-T5",
            ]
            props[kCGImagePropertyExifDictionary] = [
                kCGImagePropertyExifISOSpeedRatings: [400],
                kCGImagePropertyExifFNumber: 2.8,
            ]
            props[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 12.9716,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 77.5946,
                kCGImagePropertyGPSLongitudeRef: "E",
            ]
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    @Test("Passes supported PNG/JPEG bytes through untouched")
    func passthroughSupportedFormats() throws {
        let png = try makeSyntheticImage(type: .png, withExifAndGPS: false)
        let result = try MediaTranscoder.prepareImageForUpload(data: png, filename: "diagram.png")
        #expect(result.wasTranscoded == false)
        #expect(result.contentType == "image/png")
        #expect(result.filename == "diagram.png")
        #expect(result.data == png)
    }

    @Test("Converts TIFF/HEIC to JPEG while preserving EXIF camera and GPS metadata")
    func preservesExifAndGPSOnTranscode() throws {
        let tiff = try makeSyntheticImage(type: .tiff, withExifAndGPS: true)
        #expect(MediaTranscoder.detectImageContentType(tiff) == nil)

        let prepared = try MediaTranscoder.prepareImageForUpload(data: tiff, filename: "IMG_1024.HEIC")
        #expect(prepared.wasTranscoded == true)
        #expect(prepared.contentType == "image/jpeg")
        #expect(prepared.filename == "IMG_1024.jpg")
        #expect(MediaTranscoder.detectImageContentType(prepared.data) == "image/jpeg")

        // Verify EXIF & GPS survived JPEG transcoding.
        let source = try #require(CGImageSourceCreateWithData(prepared.data as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let tiffDict = try #require(props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        let gpsDict = try #require(props[kCGImagePropertyGPSDictionary] as? [CFString: Any])

        #expect(tiffDict[kCGImagePropertyTIFFMake] as? String == "FUJIFILM")
        #expect(tiffDict[kCGImagePropertyTIFFModel] as? String == "X-T5")
        let lat = try #require(gpsDict[kCGImagePropertyGPSLatitude] as? Double)
        let lon = try #require(gpsDict[kCGImagePropertyGPSLongitude] as? Double)
        #expect(abs(lat - 12.9716) < 0.001)
        #expect(abs(lon - 77.5946) < 0.001)
    }

    @Test("Validates MP4 and MOV magic bytes and rejects HEIC or oversized video")
    func validateVideoFiles() throws {
        let movURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).mov")
        var movBytes = Data([0x00, 0x00, 0x00, 0x14])
        movBytes.append(Data("ftypqt  ".utf8))
        movBytes.append(Data(repeating: 0x01, count: 64))
        try movBytes.write(to: movURL)
        defer { try? FileManager.default.removeItem(at: movURL) }

        let preparedMov = try MediaTranscoder.validateVideoForUpload(fileURL: movURL, filename: "clip.mov")
        #expect(preparedMov.contentType == "video/quicktime")

        // Reject HEIC disguised as .mp4
        let fakeURL = FileManager.default.temporaryDirectory.appendingPathComponent("fake-\(UUID().uuidString).mp4")
        var heicBytes = Data([0x00, 0x00, 0x00, 0x18])
        heicBytes.append(Data("ftypheic".utf8))
        heicBytes.append(Data(repeating: 0x00, count: 32))
        try heicBytes.write(to: fakeURL)
        defer { try? FileManager.default.removeItem(at: fakeURL) }

        #expect(throws: MediaTranscoderError.unsupportedVideoFormat) {
            _ = try MediaTranscoder.validateVideoForUpload(fileURL: fakeURL)
        }

        // Enforce maxBytes limit
        #expect(throws: MediaTranscoderError.videoTooLarge(limitMB: 0)) {
            _ = try MediaTranscoder.validateVideoForUpload(fileURL: movURL, maxBytes: 16)
        }
    }

    @Test("Strips GPS metadata when requested while keeping camera EXIF, and generates local thumbnail")
    func stripsGPSWhenRequestedAndMakesThumbnail() async throws {
        let tiff = try makeSyntheticImage(type: .tiff, withExifAndGPS: true)
        let stripped = try MediaTranscoder.prepareImageForUpload(
            data: tiff,
            filename: "private.HEIC",
            stripGPSMetadata: true
        )
        #expect(stripped.wasTranscoded)
        let source = try #require(CGImageSourceCreateWithData(stripped.data as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyGPSDictionary] == nil)
        let tiffDict = try #require(props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        #expect(tiffDict[kCGImagePropertyTIFFMake] as? String == "FUJIFILM")

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("thumb-test-\(UUID().uuidString).jpg")
        try stripped.data.write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let thumb = await MediaTranscoder.makeThumbnail(forFileURL: tempFile, maxPixelSize: 64, isVideo: false)
        #expect(thumb != nil)
    }
}
