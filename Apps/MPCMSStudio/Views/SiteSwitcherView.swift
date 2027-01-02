import MPCMSKit
import SwiftUI

struct SiteBadgePill: View {
    let account: Account
    var showChevron = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: account.isMicroBlog ? "bubble.left.and.text.bubble.right.fill" : "globe")
                .foregroundStyle(StudioTheme.accent)
                .accessibilityHidden(true)
            Text(verbatim: account.siteLabel)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if showChevron {
                Image(systemName: "chevron.up.chevron.down")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .font(.callout.weight(.semibold))
        .fontDesign(.rounded)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(StudioTheme.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(StudioTheme.border))
    }
}

struct SiteSwitcherView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        Menu {
            SiteMenuContent(accounts: appState.accounts, selected: appState.selectedSiteID) {
                appState.selectSite($0)
            }
            Divider()
            Button(appState.accounts.isEmpty ? "Add Server" : "Add Another Server", systemImage: "plus") {
                appState.isPresentingSignIn = true
            }
        } label: {
            if let account = appState.selectedAccount {
                SiteBadgePill(account: account, showChevron: true)
            } else {
                Label("Choose a Site", systemImage: "chevron.up.chevron.down")
            }
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .sensoryFeedback(.selection, trigger: appState.selectedSiteID)
        .padding(.vertical, 5)
        .accessibilityHint("Choose a Site or connect to a server")
        #if os(iOS)
        .padding(.horizontal)
        .frame(maxWidth: .infinity, alignment: .leading)
        #endif
    }
}
