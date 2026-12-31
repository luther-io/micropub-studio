import MPCMSKit
import SwiftData
import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Query private var allDrafts: [LocalDraft]

    @State private var reauthTarget: Account?
    @State private var isPresentingAddSite = false
    @State private var accountPendingSignOut: Account?

    private var appVersionString: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "Version \(short) (\(build))"
    }

    private func draftCount(for account: Account) -> Int {
        allDrafts.filter { $0.accountID == account.id }.count
    }

    var body: some View {
        Group {
            #if os(macOS)
            TabView {
                Form {
                    sitesSection
                }
                .formStyle(.grouped)
                .tabItem {
                    Label("Sites", systemImage: "globe")
                }

                Form {
                    publishingSection
                    aboutSection
                }
                .formStyle(.grouped)
                .tabItem {
                    Label("General", systemImage: "gear")
                }

                Form {
                    AdvancedSettingsFormSections()
                }
                .formStyle(.grouped)
                .tabItem {
                    Label("Advanced", systemImage: "slider.horizontal.3")
                }
            }
            #else
            Form {
                sitesSection
                publishingSection
                Section {
                    NavigationLink {
                        Form {
                            AdvancedSettingsFormSections()
                        }
                        .formStyle(.grouped)
                        .navigationTitle("Advanced Setup")
                    } label: {
                        Label("Advanced Setup", systemImage: "slider.horizontal.3")
                    }
                } footer: {
                    Text("Local development testing, IndieAuth callback mode, and Share Extension diagnostics.")
                }
                aboutSection
            }
            .formStyle(.grouped)
            .navigationTitle("Settings")
            #endif
        }
        .sheet(isPresented: $isPresentingAddSite) {
            SignInView()
        }
        .sheet(item: $reauthTarget) { account in
            SignInView(
                initialURL: account.signInURL.absoluteString,
                reauthorizingAccountID: account.id
            )
        }
        .confirmationDialog(
            "Sign out of \(accountPendingSignOut?.siteName ?? "this site")?",
            isPresented: Binding(
                get: { accountPendingSignOut != nil },
                set: { if !$0 { accountPendingSignOut = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Sign Out", role: .destructive) {
                if let account = accountPendingSignOut {
                    Task { await appState.signOut(account: account, modelContext: modelContext) }
                }
                accountPendingSignOut = nil
            }
            Button("Cancel", role: .cancel) {
                accountPendingSignOut = nil
            }
        } message: {
            if let account = accountPendingSignOut {
                let count = draftCount(for: account)
                if count > 0 {
                    Text("Your access token will be revoked and \(count) local or queued draft\(count == 1 ? "" : "s") for this site will be permanently deleted.")
                } else {
                    Text("Your access token will be revoked and removed from Keychain.")
                }
            }
        }
    }

    @ViewBuilder
    private var sitesSection: some View {
        Section("Connected Sites") {
            if appState.accounts.isEmpty {
                Text("No connected sites yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(appState.accounts) { account in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(account.siteName)
                                .font(.headline)
                            Spacer()
                            if account.supportsVideo {
                                Label("Video", systemImage: "video.fill")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.green, in: Capsule())
                                    .foregroundStyle(.white)
                                    .accessibilityLabel("Supports video uploads")
                            }
                        }
                        if let siteURL = account.siteURL {
                            Text(siteURL.absoluteString)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text("Sign-in: \(account.signInURL.absoluteString)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if account.destinations.count > 1 {
                            DisclosureGroup("Authorized Sites (\(account.destinations.count))") {
                                ForEach(account.destinations) { site in
                                    VStack(alignment: .leading) {
                                        Text(site.name)
                                        if let url = site.displayURL {
                                            Text(url.absoluteString).foregroundStyle(.secondary)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .font(.caption)
                        }
                        Text("Scopes: \(account.scopes.joined(separator: ", "))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        WrappingFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                            accountActionButtons(for: account)
                        }
                        .padding(.top, 4)
                    }
                    .padding(.vertical, 4)
                }
            }

            Button {
                isPresentingAddSite = true
            } label: {
                Label("Connect Another Site…", systemImage: "plus")
            }
        }
    }

    @ViewBuilder
    private func accountActionButtons(for account: Account) -> some View {
        Button("Refresh Config") {
            Task { await appState.refreshConfig(for: account) }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .controlSize(.small)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)

        Button("Re-authorize") {
            reauthTarget = account
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .controlSize(.small)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)

        Button("Sign Out", role: .destructive) {
            accountPendingSignOut = account
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .controlSize(.small)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var publishingSection: some View {
        @Bindable var state = appState

        Section("Publishing & Sync") {
            Picker("Default Post Type", selection: $state.defaultPostType) {
                ForEach(
                    PostType.allCases.filter { type in
                        type != .video
                            || appState.selectedAccount?.supportsVideo == true
                            || state.defaultPostType == .video
                    }
                ) { type in
                    Label(type.displayName, systemImage: type.systemImage).tag(type)
                }
            }
            .onChange(of: state.defaultPostType) { _, _ in
                state.persistSettings()
            }

            Picker("Default Editor View", selection: $state.defaultEditorLayout) {
                Text("Split (Live Preview)").tag(EditorLayoutPreference.split)
                Text("Full Editor").tag(EditorLayoutPreference.full)
            }
            .onChange(of: state.defaultEditorLayout) { _, _ in
                state.persistSettings()
            }

            Picker("Default Action", selection: $state.defaultPostStatus) {
                Text("Publish Immediately").tag(PostStatus.published)
                Text("Save as Server Draft").tag(PostStatus.draft)
            }
            .onChange(of: state.defaultPostStatus) { _, _ in
                state.persistSettings()
            }

            Toggle("Automatically sync queued drafts when online", isOn: $state.autoSyncEnabled)
                .onChange(of: state.autoSyncEnabled) { _, _ in
                    state.persistSettings()
                }
        }

        Section {
            Toggle("Include GPS location metadata in uploaded photos", isOn: $state.includeGPSLocation)
                .onChange(of: state.includeGPSLocation) { _, _ in
                    state.persistSettings()
                }
        } header: {
            Text("Photo Privacy")
        } footer: {
            Text("When enabled, photo uploads keep GPS coordinates so your server can resolve place names while keeping originals private. Turn off to strip GPS metadata before uploading.")
        }
    }

    @ViewBuilder
    private var aboutSection: some View {
        Section("About") {
            LabeledContent("Micropub Studio", value: appVersionString)
        }
    }
}
