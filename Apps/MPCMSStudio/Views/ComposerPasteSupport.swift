import Foundation
import MPCMSKit
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

struct PastedImageData: Transferable, Sendable {
    let data: Data
    let fileExtension: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .png) { Self(data: $0, fileExtension: "png") }
        DataRepresentation(importedContentType: .jpeg) { Self(data: $0, fileExtension: "jpg") }
        DataRepresentation(importedContentType: .webP) { Self(data: $0, fileExtension: "webp") }
        DataRepresentation(importedContentType: .gif) { Self(data: $0, fileExtension: "gif") }
        DataRepresentation(importedContentType: .heic) { Self(data: $0, fileExtension: "heic") }
        DataRepresentation(importedContentType: .tiff) { Self(data: $0, fileExtension: "tiff") }
        DataRepresentation(importedContentType: .image) { Self(data: $0, fileExtension: "png") }
    }
}

private struct PasteImageActionKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

extension FocusedValues {
    var pasteImageAction: (@MainActor () -> Void)? {
        get { self[PasteImageActionKey.self] }
        set { self[PasteImageActionKey.self] = newValue }
    }
}

#if os(macOS)
enum MacPasteboardReader {
    @MainActor
    static func inspectGeneralPasteboard(
        isSingleLineFieldEditor: Bool,
        supportsVideo: Bool,
        forceAttach: Bool
    ) -> ClipboardPasteDecision {
        let pasteboard = NSPasteboard.general
        let hasPlainText = pasteboard.string(forType: .string)?.isEmpty == false
        let fileURLs = (pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []

        var rawImages: [ResolvedClipboardImage] = []
        for item in pasteboard.pasteboardItems ?? [] {
            var candidates: [ClipboardImageCandidate] = []
            for utType in ClipboardMediaClassifier.preferredImageTypes {
                let pbType = NSPasteboard.PasteboardType(utType.identifier)
                if let data = item.data(forType: pbType), !data.isEmpty {
                    candidates.append(ClipboardImageCandidate(type: utType, data: data))
                }
            }
            if let resolved = ClipboardMediaClassifier.selectBestImage(from: candidates) {
                rawImages.append(resolved)
            }
        }

        return ClipboardMediaClassifier.decidePaste(
            rawImages: rawImages,
            fileURLs: fileURLs,
            hasPlainText: hasPlainText,
            isSingleLineFieldEditor: isSingleLineFieldEditor,
            supportsVideo: supportsVideo,
            forceAttach: forceAttach
        )
    }
}

/// Intercepts `⌘V` inside the owning Composer window on macOS so pasting screenshots or copied
/// image files attaches them directly even while focus is inside SwiftUI's `TextEditor`.
/// Plain-text pastes are returned untouched to native AppKit text handling.
struct MacPasteInterceptorView: NSViewRepresentable {
    let isEnabled: Bool
    let supportsVideo: Bool
    let onPasteDecision: @MainActor (ClipboardPasteDecision) -> Void

    func makeNSView(context: Context) -> PasteInterceptorNSView {
        let view = PasteInterceptorNSView()
        view.isEnabled = isEnabled
        view.supportsVideo = supportsVideo
        view.onPasteDecision = onPasteDecision
        return view
    }

    func updateNSView(_ nsView: PasteInterceptorNSView, context: Context) {
        nsView.isEnabled = isEnabled
        nsView.supportsVideo = supportsVideo
        nsView.onPasteDecision = onPasteDecision
    }

    final class PasteInterceptorNSView: NSView {
        var isEnabled: Bool = true
        var supportsVideo: Bool = false
        var onPasteDecision: (@MainActor (ClipboardPasteDecision) -> Void)?

        private var keyDownMonitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                installMonitorIfNeeded()
            } else {
                removeMonitor()
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                removeMonitor()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        isolated deinit {
            removeMonitor()
        }

        private func installMonitorIfNeeded() {
            guard keyDownMonitor == nil else { return }
            keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handleKeyDown(event)
            }
        }

        private func removeMonitor() {
            if let monitor = keyDownMonitor {
                NSEvent.removeMonitor(monitor)
                keyDownMonitor = nil
            }
        }

        private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
            guard isEnabled,
                  !event.isARepeat,
                  let window = self.window,
                  event.window === window
            else {
                return event
            }

            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard modifiers == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "v"
            else {
                return event
            }

            let isFieldEditor = (window.firstResponder as? NSTextView)?.isFieldEditor == true
            let decision = MacPasteboardReader.inspectGeneralPasteboard(
                isSingleLineFieldEditor: isFieldEditor,
                supportsVideo: supportsVideo,
                forceAttach: false
            )

            switch decision {
            case .passThroughText:
                return event
            case .attachImages, .attachFileURLs:
                onPasteDecision?(decision)
                return nil
            }
        }
    }
}
#endif
