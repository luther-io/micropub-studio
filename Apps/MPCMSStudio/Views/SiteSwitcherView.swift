import MPCMSKit
import SwiftUI

/// Compact pill identifying a connected site (used in the Composer top bar and switcher controls).
struct SiteBadgePill: View {
    let account: Account
    var showChevron: Bool = false

    private var iconName: String {
        account.isMicroBlog ? "bubble.left.and.text.bubble.right.fill" : "globe"
    }

    private var iconGradient: LinearGradient {
        account.isMicroBlog ? StudioTheme.microBlogGradient : StudioTheme.brandGradient
    }

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(iconGradient)
                    .frame(width: 18, height: 18)
                Image(systemName: iconName)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)

            Text(verbatim: account.siteName)
                .font(.caption.weight(.semibold))
                .fontDesign(.rounded)
                .foregroundStyle(.primary)
                .lineLimit(1)

            if showChevron {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, 5)
        .padding(.trailing, showChevron ? 8 : 10)
        .padding(.vertical, 4)
        .background(StudioTheme.card, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(StudioTheme.border, lineWidth: 1)
        )
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// 1-tap horizontal site switcher strip shown at the top of browsing lists on iOS when multiple sites are connected.
struct SiteQuickSwitcherBar: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if appState.accounts.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(appState.accounts) { account in
                        let isSelected = account.id == appState.selectedAccount?.id
                        Button {
                            if !isSelected {
                                appState.selectAccount(account)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(
                                    systemName: account.isMicroBlog
                                        ? "bubble.left.and.text.bubble.right.fill"
                                        : "globe"
                                )
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(
                                    isSelected
                                        ? AnyShapeStyle(.white)
                                        : AnyShapeStyle(account.isMicroBlog ? Color.indigo : StudioTheme.accent)
                                )
                                .accessibilityHidden(true)

                                Text(verbatim: account.siteName)
                                    .font(.caption.weight(.semibold))
                                    .fontDesign(.rounded)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .foregroundStyle(isSelected ? .white : .primary)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(account.isMicroBlog ? StudioTheme.microBlogGradient : StudioTheme.brandGradient)
                                } else {
                                    Capsule()
                                        .fill(StudioTheme.card)
                                }
                            }
                            .overlay(
                                Capsule()
                                    .strokeBorder(isSelected ? Color.clear : StudioTheme.border, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityLabel(account.siteName)
                        .accessibilityHint(isSelected ? "Current site" : "Switch to \(account.siteName)")
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
            }
            .sensoryFeedback(.selection, trigger: appState.selectedAccountID)
        }
    }
}

/// Shared `.toolbarTitleMenu` content allowing 1-tap site switching from the navigation title on iOS and macOS.
struct SiteTitleMenuContent: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ForEach(appState.accounts) { account in
            let isSelected = account.id == appState.selectedAccount?.id
            Button {
                if !isSelected {
                    appState.selectAccount(account)
                }
            } label: {
                Label(
                    account.siteName,
                    systemImage: isSelected
                        ? "checkmark"
                        : (account.isMicroBlog ? "bubble.left.and.text.bubble.right.fill" : "globe")
                )
            }
        }
        Divider()
        Button {
            appState.isPresentingSignIn = true
        } label: {
            Label("Connect Another Site…", systemImage: "plus")
        }
    }
}
