import MPCMSKit
import SwiftData
import SwiftUI

struct SidebarView: View {
    @Environment(AppState.self) private var appState
    @Query private var localDrafts: [LocalDraft]

    let onOpenComposer: (ComposerRoute) -> Void

    private var activeAccountDrafts: [LocalDraft] {
        guard let siteID = appState.selectedSiteID else { return [] }
        return localDrafts.filter { $0.siteID == siteID }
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
            #if os(macOS)
            Section("Site") {
                SiteSwitcherView()
            }
            #endif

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
