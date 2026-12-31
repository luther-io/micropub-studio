import MPCMSKit
import SwiftData
import SwiftUI

struct SidebarView: View {
    @Environment(AppState.self) private var appState
    @Query private var localDrafts: [LocalDraft]

    let onOpenComposer: (ComposerRoute) -> Void

    private var activeAccountDrafts: [LocalDraft] {
        guard let accountID = appState.selectedAccount?.id else { return localDrafts }
        return localDrafts.filter { $0.accountID == accountID }
    }

    private var hasFailedDrafts: Bool {
        activeAccountDrafts.contains { $0.syncState == .failed }
    }

    var body: some View {
        let selectionBinding = Binding<SidebarSection?>(
            get: { appState.selectedSection },
            set: { if let next = $0 { appState.selectedSection = next } }
        )

        List(selection: selectionBinding) {
            Section("Site") {
                if let current = appState.selectedAccount {
                    Menu {
                        ForEach(appState.accounts) { account in
                            Button {
                                appState.selectAccount(account)
                            } label: {
                                Label(account.siteName, systemImage: account.id == current.id ? "checkmark" : "globe")
                            }
                        }
                        Divider()
                        Button {
                            appState.isPresentingSignIn = true
                        } label: {
                            Label("Connect Another Site…", systemImage: "plus")
                        }
                    } label: {
                        let host = current.siteURL?.host ?? current.signInURL.host ?? current.siteName
                        let showsStatus = host.caseInsensitiveCompare(current.siteName) == .orderedSame
                        let subtitle = showsStatus
                            ? (current.isReadOnly ? "Read-only" : "Connected")
                            : host
                        HStack(spacing: 10) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(current.isMicroBlog ? StudioTheme.microBlogGradient : StudioTheme.brandGradient)
                                    .frame(width: 28, height: 28)
                                Image(systemName: current.isMicroBlog ? "bubble.left.and.text.bubble.right.fill" : "globe")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                            }
                            .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(current.siteName)
                                    .font(StudioTheme.friendlyHeadline)
                                    .lineLimit(1)
                                HStack(spacing: 5) {
                                    if showsStatus {
                                        Circle()
                                            .fill(current.isReadOnly ? StudioTheme.amber : Color("TypeReply"))
                                            .frame(width: 6, height: 6)
                                            .accessibilityHidden(true)
                                    }
                                    Text(verbatim: subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Switch site, current: \(current.siteName)")
                    .accessibilityHint("Choose another connected site or connect a new site")
                    .help("Switch connected site")
                }
            }

            Section("Workspace") {
                ForEach(SidebarSection.allCases) { section in
                    NavigationLink(value: section) {
                        HStack(spacing: 6) {
                            Label(section.title, systemImage: section.systemImage)
                                .fontDesign(.rounded)
                            Spacer()
                            if section == .readLater, !appState.readLaterBookmarks.isEmpty {
                                Text("\(appState.readLaterBookmarks.count)")
                                    .font(.caption2.bold())
                                    .fontDesign(.rounded)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color("TypeBookmark").opacity(0.18), in: Capsule())
                                    .accessibilityLabel(
                                        "\(appState.readLaterBookmarks.count) saved link\(appState.readLaterBookmarks.count == 1 ? "" : "s")"
                                    )
                            }
                            if section == .drafts, !activeAccountDrafts.isEmpty {
                                if hasFailedDrafts {
                                    Image(systemName: "exclamationmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                        .accessibilityLabel("Has failed sync items")
                                }
                                Text("\(activeAccountDrafts.count)")
                                    .font(.caption2.bold())
                                    .fontDesign(.rounded)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(
                                        (hasFailedDrafts ? Color.red : StudioTheme.accent).opacity(0.18),
                                        in: Capsule()
                                    )
                                    .accessibilityLabel(
                                        "\(activeAccountDrafts.count) draft\(activeAccountDrafts.count == 1 ? "" : "s")"
                                    )
                            }
                        }
                    }
                }
            }

            if !appState.syncEngine.isOnline {
                Section {
                    Label("Offline — posts will queue", systemImage: "wifi.slash")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Micropub Studio")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                #if os(macOS)
                SettingsLink {
                    HStack(spacing: 8) {
                        Image(systemName: "gearshape")
                            .foregroundStyle(StudioTheme.accent)
                            .accessibilityHidden(true)
                        Text("Settings…")
                            .font(.callout)
                            .fontDesign(.rounded)
                        Spacer()
                        Text("⌘,")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open client settings (⌘,)")
                #else
                Button {
                    appState.isPresentingSettings = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "gearshape")
                            .foregroundStyle(StudioTheme.accent)
                            .accessibilityHidden(true)
                        Text("Settings")
                            .font(.callout)
                            .fontDesign(.rounded)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #endif
            }
            .background(.bar)
        }
    }
}
