import MPCMSKit
import SwiftUI

extension PostType {
    var accentColor: Color {
        switch self {
        case .article: StudioTheme.accent
        case .note: Color("TypeNote")
        case .photo: Color("TypePhoto")
        case .video: Color("TypeVideo")
        case .bookmark: Color("TypeBookmark")
        case .reply: Color("TypeReply")
        }
    }

    var detailedName: String {
        switch self {
        case .article: "Article"
        case .note: "Note"
        case .photo: "Photo Post"
        case .video: "Video Post"
        case .bookmark: "Bookmark"
        case .reply: "Reply"
        }
    }
}

struct PostTypeBadge: View {
    let type: PostType
    var detailText: String? = nil
    var prominent: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: type.systemImage)
                .font(prominent ? .caption.weight(.semibold) : .caption2.weight(.semibold))
                .accessibilityHidden(true)
            Text(prominent ? type.detailedName : type.displayName)
                .font(prominent ? .caption.weight(.semibold) : .caption2.weight(.semibold))
                .lineLimit(1)
            if let detailText, !detailText.isEmpty {
                Text("· \(detailText)")
                    .font(prominent ? .caption : .caption2)
                    .foregroundStyle(type.accentColor.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .fontDesign(.rounded)
        .foregroundStyle(type.accentColor)
        .padding(.horizontal, prominent ? 11 : 8)
        .padding(.vertical, prominent ? 4.5 : 2.5)
        .background(type.accentColor.opacity(prominent ? 0.16 : 0.14), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}
