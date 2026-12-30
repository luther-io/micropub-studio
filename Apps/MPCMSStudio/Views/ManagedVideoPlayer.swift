import AVKit
import MPCMSKit
import SwiftUI

/// Maintains a stable `AVPlayer` instance across SwiftUI redraws and pauses cleanly on disappear.
struct ManagedVideoPlayer: View {
    let url: URL
    var accessibilityLabelText: String = "Video player"

    @State private var player: AVPlayer?

    var body: some View {
        Group {
            if AppState.isSafeWebURL(url) {
                if let player {
                    VideoPlayer(player: player)
                        .accessibilityLabel(accessibilityLabelText)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 240)
                }
            } else {
                ContentUnavailableView(
                    "Invalid Video URL",
                    systemImage: "video.slash",
                    description: Text("Only HTTP and HTTPS videos can be played.")
                )
            }
        }
        .task(id: url) {
            player?.pause()
            guard AppState.isSafeWebURL(url) else {
                player = nil
                return
            }
            player = AVPlayer(url: url)
        }
        .onDisappear {
            player?.pause()
        }
    }
}
