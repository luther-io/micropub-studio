import SwiftUI

/// Warm Editorial design tokens for MPCMS Studio.
/// Adapts automatically to macOS/iOS System Appearance (warm paper in Light Mode, soft charcoal in Dark Mode).
enum StudioTheme {
    static let accent = Color("AccentColor")
    static let amber = Color("WarmAmber")
    static let canvas = Color("CanvasBackground")
    static let card = Color("CardSurface")
    static let border = Color("CardBorder")

    static let brandGradient = LinearGradient(
        colors: [accent, amber],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let microBlogGradient = LinearGradient(
        colors: [Color("TypeBookmark"), amber],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    // Typography
    static let editorialTitle: Font = .system(.largeTitle, design: .serif, weight: .bold)
    static let editorialPreviewTitle: Font = .system(.title, design: .serif, weight: .bold)
    static let friendlyTitle: Font = .system(.title2, design: .rounded, weight: .bold)
    static let friendlyHeadline: Font = .system(.headline, design: .rounded, weight: .semibold)
    static let friendlySubheadline: Font = .system(.subheadline, design: .rounded, weight: .semibold)
}

extension View {
    /// Applies MPCMS Studio's warm card surface with a hairline border (optionally softly tinted).
    func studioCard(cornerRadius: CGFloat = 14, tint: Color? = nil) -> some View {
        self
            .background {
                if let tint {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(StudioTheme.card)
                        .overlay(
                            LinearGradient(
                                colors: [tint.opacity(0.12), tint.opacity(0.02)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                        )
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(StudioTheme.card)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(tint?.opacity(0.28) ?? StudioTheme.border, lineWidth: 1)
            )
    }
}
