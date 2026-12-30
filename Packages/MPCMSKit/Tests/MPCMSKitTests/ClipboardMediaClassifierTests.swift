import Foundation
import MPCMSKit
import Testing
import UniformTypeIdentifiers

@Suite("Clipboard Media Classifier")
struct ClipboardMediaClassifierTests {
    @Test("Prefers PNG over TIFF when macOS screenshot provides both")
    func prefersPNGOverTIFF() {
        let tiffData = Data([0x4D, 0x4D, 0x00, 0x2A, 0x01, 0x02])
        let pngData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])

        let resolved = ClipboardMediaClassifier.selectBestImage(
            from: [
                ClipboardImageCandidate(type: .tiff, data: tiffData),
                ClipboardImageCandidate(type: .png, data: pngData),
            ],
            idPrefix: "abc12345"
        )

        #expect(resolved?.data == pngData)
        #expect(resolved?.fileExtension == "png")
        #expect(resolved?.suggestedFilename == "pasted-image-abc12345.png")
    }

    @Test("Falls back to TIFF when only TIFF is on pasteboard")
    func fallsBackToTIFF() {
        let tiffData = Data([0x49, 0x49, 0x2A, 0x00, 0x08])

        let resolved = ClipboardMediaClassifier.selectBestImage(
            from: [ClipboardImageCandidate(type: .tiff, data: tiffData)],
            idPrefix: "deadbeef"
        )

        #expect(resolved?.data == tiffData)
        #expect(resolved?.fileExtension == "tiff")
        #expect(resolved?.suggestedFilename == "pasted-image-deadbeef.tiff")
    }

    @Test("Attaches raw screenshot even when focus is in a single-line field editor")
    func attachesRawScreenshotWithoutPlainText() {
        let img = ResolvedClipboardImage(
            data: Data([0x89, 0x50, 0x4E, 0x47]),
            fileExtension: "png",
            suggestedFilename: "pasted-image-1.png"
        )

        let decision = ClipboardMediaClassifier.decidePaste(
            rawImages: [img],
            fileURLs: [],
            hasPlainText: false,
            isSingleLineFieldEditor: true,
            supportsVideo: false
        )

        #expect(decision == .attachImages([img]))
    }

    @Test("Passes through plain text when clipboard has no images")
    func passesThroughPlainText() {
        let decision = ClipboardMediaClassifier.decidePaste(
            rawImages: [],
            fileURLs: [],
            hasPlainText: true,
            isSingleLineFieldEditor: false,
            supportsVideo: true
        )

        #expect(decision == .passThroughText)
    }

    @Test("Attaches Finder-copied image URLs in TextEditor but passes through in single-line TextField unless forced")
    func handlesFinderImageFileURLs() {
        let imageURL = URL(fileURLWithPath: "/tmp/screenshot.png")

        let editorDecision = ClipboardMediaClassifier.decidePaste(
            rawImages: [],
            fileURLs: [imageURL],
            hasPlainText: true,
            isSingleLineFieldEditor: false,
            supportsVideo: false
        )
        #expect(editorDecision == .attachFileURLs([imageURL]))

        let fieldDecision = ClipboardMediaClassifier.decidePaste(
            rawImages: [],
            fileURLs: [imageURL],
            hasPlainText: true,
            isSingleLineFieldEditor: true,
            supportsVideo: false
        )
        #expect(fieldDecision == .passThroughText)

        let forcedDecision = ClipboardMediaClassifier.decidePaste(
            rawImages: [],
            fileURLs: [imageURL],
            hasPlainText: true,
            isSingleLineFieldEditor: true,
            supportsVideo: false,
            forceAttach: true
        )
        #expect(forcedDecision == .attachFileURLs([imageURL]))
    }

    @Test("Filters out non-media files and gates videos on supportsVideo")
    func filtersNonMediaAndGatesVideo() {
        let txtURL = URL(fileURLWithPath: "/tmp/notes.txt")
        let pdfURL = URL(fileURLWithPath: "/tmp/doc.pdf")
        let videoURL = URL(fileURLWithPath: "/tmp/clip.mp4")

        let withoutVideoSupport = ClipboardMediaClassifier.decidePaste(
            rawImages: [],
            fileURLs: [txtURL, pdfURL, videoURL],
            hasPlainText: true,
            isSingleLineFieldEditor: false,
            supportsVideo: false
        )
        #expect(withoutVideoSupport == .passThroughText)

        let withVideoSupport = ClipboardMediaClassifier.decidePaste(
            rawImages: [],
            fileURLs: [txtURL, pdfURL, videoURL],
            hasPlainText: true,
            isSingleLineFieldEditor: false,
            supportsVideo: true
        )
        #expect(withVideoSupport == .attachFileURLs([videoURL]))
    }

    @Test("Force attach selects raw image even when clipboard also contains plain text")
    func forceAttachOverridesPlainText() {
        let img = ResolvedClipboardImage(
            data: Data([0xFF, 0xD8, 0xFF, 0xE0]),
            fileExtension: "jpg",
            suggestedFilename: "pasted-image-2.jpg"
        )

        let normalDecision = ClipboardMediaClassifier.decidePaste(
            rawImages: [img],
            fileURLs: [],
            hasPlainText: true,
            isSingleLineFieldEditor: false,
            supportsVideo: false,
            forceAttach: false
        )
        #expect(normalDecision == .passThroughText)

        let forcedDecision = ClipboardMediaClassifier.decidePaste(
            rawImages: [img],
            fileURLs: [],
            hasPlainText: true,
            isSingleLineFieldEditor: false,
            supportsVideo: false,
            forceAttach: true
        )
        #expect(forcedDecision == .attachImages([img]))
    }

    @Test("Prefers Finder file URLs over Finder icon TIFF previews even when forceAttach is true")
    func prefersFinderFileURLOverIconTIFF() {
        let finderIconTIFF = ResolvedClipboardImage(
            data: Data([0x4D, 0x4D, 0x00, 0x2A]),
            fileExtension: "tiff",
            suggestedFilename: "pasted-image-icon.tiff"
        )
        let imageURL = URL(fileURLWithPath: "/tmp/photo.png")
        let textURL = URL(fileURLWithPath: "/tmp/notes.txt")

        let imageDecision = ClipboardMediaClassifier.decidePaste(
            rawImages: [finderIconTIFF],
            fileURLs: [imageURL],
            hasPlainText: true,
            isSingleLineFieldEditor: false,
            supportsVideo: false,
            forceAttach: true
        )
        #expect(imageDecision == .attachFileURLs([imageURL]))

        let textFileDecision = ClipboardMediaClassifier.decidePaste(
            rawImages: [finderIconTIFF],
            fileURLs: [textURL],
            hasPlainText: true,
            isSingleLineFieldEditor: false,
            supportsVideo: false,
            forceAttach: true
        )
        #expect(textFileDecision == .passThroughText)
    }
}
