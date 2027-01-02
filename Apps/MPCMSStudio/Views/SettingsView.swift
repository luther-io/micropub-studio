import MPCMSKit
import SwiftData
import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Query private var allDrafts: [LocalDraft]

    @State private var reauthTarget: Account?
    @State private var accessTarget: Account?
    @State private var recoveryRoute: ComposerRoute?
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
                    serversSection
                }
                .formStyle(.grouped)
                .tabItem {
                    Label("Servers", systemImage: "server.rack")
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
                NavigationLink {
                    Form { serversSection }
                        .navigationTitle("Servers")
                } label: {
                    Label("Servers", systemImage: "server.rack")
                }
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
        .sheet(item: $recoveryRoute) { route in
            ComposerView(route: route)
                #if os(macOS)
                .frame(minWidth: 700, minHeight: 540)
                #endif
        }
        .sheet(item: $reauthTarget) { account in
            SignInView(
                initialURL: account.signInURL.absoluteString,
                reauthorizingAccountID: account.id
            )
        }
        .confirmationDialog(
            "Manage Site Access",
            isPresented: Binding(get: { accessTarget != nil }, set: { if !$0 { accessTarget = nil } }),
            titleVisibility: .visible,
            presenting: accessTarget
        ) { account in
            Button("Choose Sites on Server") { reauthTarget = account }
            Button("Refresh Sites") { Task { await appState.refreshConfig(for: account) } }
            Button("Cancel", role: .cancel) {}
        } message: { account in
            Text("Approve Sites on \(account.serverName) or refresh the current list. Existing drafts keep their original Site.")
        }
        .confirmationDialog(
            "Disconnect \(accountPendingSignOut?.serverName ?? "this server")?",
            isPresented: Binding(
                get: { accountPendingSignOut != nil },
                set: { if !$0 { accountPendingSignOut = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Disconnect Server", role: .destructive) {
                if let account = accountPendingSignOut {
                    Task { await appState.signOut(account: account) }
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
                    Text("\(count) local or queued draft\(count == 1 ? "" : "s") will stay on this device. They won’t sync through a new connection.")
                } else {
                    Text("Your access token will be revoked and removed from Keychain.")
                }
            }
        }
    }

    @ViewBuilder
    private var serversSection: some View {
        Section {
            Button(appState.accounts.isEmpty ? "Add Server" : "Add Another Server", systemImage: "plus") {
                isPresentingAddSite = true
            }
        } footer: {
            if !appState.accounts.isEmpty {
                Text("Aliases save automatically on this device. Clear an alias to use the original name.")
            }
        }
        ForEach(appState.accounts) { account in
            serverSection(account)
        }
        let unavailable = allDrafts.filter { appState.accounts.account(for: $0.siteID) == nil }
        if !unavailable.isEmpty {
            Section {
                DisclosureGroup("Drafts with unavailable Sites (\(unavailable.count))") {
                    ForEach(unavailable) { draft in
                        Button {
                            recoveryRoute = .editDraft(draftID: draft.id)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(verbatim: draft.toSnapshot().displayTitle)
                                Text(verbatim: draft.destinationUID ?? "Unknown Site")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } footer: {
                Text("You can open these drafts locally. They cannot sync until the original connection and Site are available.")
            }
        }
    }

    private func serverSection(_ account: Account) -> some View {
        Section {
            AliasField(account: account)
            ForEach(account.sites) { site in
                AliasField(account: account, site: site)
            }
            if account.sites.isEmpty {
                Text(account.needsReauthorization ? "Re-authorization required" : "No Sites authorized")
                    .foregroundStyle(.secondary)
            }
            Button("Manage Site Access", systemImage: "person.badge.key") { accessTarget = account }
            if account.needsReauthorization {
                Button("Re-authorize", systemImage: "key") { reauthTarget = account }
            }
            DisclosureGroup("Connection Details") {
                LabeledContent("Sign-in", value: account.signInURL.absoluteString)
                    .textSelection(.enabled)
                LabeledContent("Permissions", value: account.scopes.joined(separator: ", "))
                if !account.needsReauthorization {
                    Button("Re-authorize", systemImage: "key") { reauthTarget = account }
                }
                Button("Disconnect Server", systemImage: "minus.circle", role: .destructive) {
                    accountPendingSignOut = account
                }
            }
        }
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
                Text("Save as Draft on Server").tag(PostStatus.draft)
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

private struct AliasField: View {
    @Environment(AppState.self) private var appState
    let account: Account
    var site: Site? = nil

    @State private var unsavedText: String?
    @State private var didSave = false

    private var heading: String { site?.label ?? account.serverHost }
    private var label: String { site == nil ? "Server alias" : "Site alias" }
    private var alias: String {
        if let site { return account.siteAliases[site.id] ?? "" }
        return account.serverAlias ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(verbatim: heading)
                    .font(StudioTheme.friendlyHeadline)
            } icon: {
                Image(systemName: site == nil ? "server.rack" : "globe")
                    .foregroundStyle(StudioTheme.accent)
            }
            if let site, !alias.isEmpty, alias != site.name {
                Text("Original name: \(site.name)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let url = site?.url {
                Text(verbatim: url.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            HStack {
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                if didSave {
                    Label("Saved", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(StudioTheme.accent)
                }
            }
            TextField(label, text: Binding(get: { unsavedText ?? alias }, set: save),
                      prompt: Text("Optional"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .accessibilityLabel("\(label) for \(heading)")
            if let unsavedText {
                HStack {
                    Label("Alias not saved", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                    Spacer()
                    Button("Retry") { save(unsavedText) }
                        .buttonStyle(.borderless)
                }
                .font(.callout)
            }
        }
        .padding(.vertical, 4)
    }

    private func save(_ value: String) {
        do {
            try appState.setAlias(value, for: account.id, site: site?.id)
            unsavedText = nil
            didSave = true
        } catch {
            unsavedText = value
            didSave = false
        }
    }
}
