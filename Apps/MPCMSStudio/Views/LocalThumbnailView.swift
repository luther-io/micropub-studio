import CoreGraphics
import MPCMSKit
import SwiftUI

/// Renders a low-memory downsampled thumbnail for either a remote uploaded attachment or a staged local file.
struct LocalThumbnailView: View {
    let attachment: DraftAttachment
    let storage: AppGroupStorage
    var maxPixelSize: Int = 160
    var contentMode: ContentMode = .fill

    @State private var cgImage: CGImage?

    var body: some View {
        Group {
            if let cgImage {
                Image(decorative: cgImage, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if let remoteURL = attachment.remoteURL,
                      attachment.kind == .photo,
                      AppState.isSafeWebURL(remoteURL)
            {
                AsyncImage(url: remoteURL) { phase in
                    if case .success(let image) = phase {
                        image
                            .resizable()
                            .aspectRatio(contentMode: contentMode)
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .accessibilityLabel(
            attachment.altText.isEmpty
                ? "\(attachment.kind == .video ? "Video" : "Photo"): \(attachment.filename)"
                : attachment.altText
        )
        .task(id: attachment.localRelativePath) {
            guard let relPath = attachment.localRelativePath,
                  let localURL = try? storage.safeFileURL(forRelativePath: relPath)
            else {
                cgImage = nil
                return
            }
            cgImage = await MediaTranscoder.makeThumbnail(
                forFileURL: localURL,
                maxPixelSize: maxPixelSize,
                isVideo: attachment.kind == .video
            )
        }
    }

    private var placeholder: some View {
        ZStack {
            Color.secondary.opacity(0.15)
            Image(systemName: attachment.kind == .video ? "film" : "photo")
                .foregroundStyle(.secondary)
        }
    }
}
