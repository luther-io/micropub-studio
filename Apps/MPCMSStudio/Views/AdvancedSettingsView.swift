import MPCMSKit
import SwiftUI

struct AdvancedSettingsFormSections: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var state = appState

        Section {
            Toggle("Allow Localhost & HTTP Dev Servers", isOn: $state.allowLocalhostTesting)
                .onChange(of: state.allowLocalhostTesting) { _, _ in
                    state.persistSettings()
                }
        } header: {
            Text("Local Development Testing")
        } footer: {
            Text(verbatim: "Allows signing in to local development servers over http://localhost or http://127.0.0.1. On a physical iPhone, localhost refers to the phone itself — use an HTTPS tunnel or live site instead.")
        }

        Section("IndieAuth Callback") {
            Picker("Callback Mode", selection: $state.indieAuthConfig.mode) {
                ForEach(IndieAuthClientConfig.CallbackMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .onChange(of: state.indieAuthConfig.mode) { _, _ in
                state.persistSettings()
            }

            if state.indieAuthConfig.mode == .universalLink {
                TextField(
                    "Client ID",
                    text: $state.indieAuthConfig.universalLinkClientID,
                    prompt: Text(verbatim: "https://your-domain/")
                )
                .textContentType(.URL)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .onChange(of: state.indieAuthConfig.universalLinkClientID) { _, _ in
                    state.persistSettings()
                }

                TextField(
                    "Redirect URI",
                    text: $state.indieAuthConfig.universalLinkRedirectURI,
                    prompt: Text(verbatim: "https://your-domain/callback")
                )
                .textContentType(.URL)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .onChange(of: state.indieAuthConfig.universalLinkRedirectURI) { _, _ in
                    state.persistSettings()
                }

                if !state.indieAuthConfig.isUniversalLinkConfigured {
                    Label {
                        Text(verbatim: "Client ID and Redirect URI must both use https:// with the same origin and host an Apple App Site Association file.")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
            } else {
                Text(verbatim: "Uses a temporary 127.0.0.1 loopback callback on this device so sign-in works immediately with zero domain setup.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        Section("How Callback Mode Works") {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "Local Loopback (127.0.0.1) — Default")
                        .font(StudioTheme.friendlySubheadline)
                    Text(verbatim: "Micropub Studio opens a temporary local listener on this device to catch the browser sign-in redirect. It works with both live websites and local dev servers without domain setup. Because IndieAuth identifies apps by their callback URL, your server's consent screen and Active Tokens list will show 127.0.0.1 instead of an app name.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider()

                VStack(alignment: .leading, spacing: 3) {
                    Text("HTTPS Universal Link — Custom App Identity")
                        .font(StudioTheme.friendlySubheadline)
                    Text(verbatim: "If you host an Apple App Site Association file and an IndieAuth client metadata page on your own HTTPS domain (for example, studio.example.com), servers can verify and display your domain or app name on the consent screen and Active Tokens list instead of 127.0.0.1.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }

        Section {
            LabeledContent(
                "App Group Container",
                value: appState.storage.isUsingAppGroupContainer
                    ? "Shared (\(AppGroupStorage.appGroupIdentifier))"
                    : "App-Local Fallback"
            )
            LabeledContent(
                "Keychain Sharing",
                value: KeychainTokenStore.sharedAccessGroup ?? "App-Private Keychain"
            )
        } header: {
            Text("Share Extension & Storage Diagnostics")
        } footer: {
            Text("When both App Group Container and Keychain Sharing are active on a signed iOS build, the Share Sheet can read your connected sites and publish or queue posts from Safari, Photos, and other apps.")
        }
    }
}

struct AdvancedSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack {
                Text("Advanced Setup")
                    .font(StudioTheme.friendlyHeadline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(StudioTheme.card.opacity(0.75))
            Divider()
            Form {
                AdvancedSettingsFormSections()
            }
            .formStyle(.grouped)
        }
        .frame(minWidth: 500, minHeight: 520)
        #else
        NavigationStack {
            Form {
                AdvancedSettingsFormSections()
            }
            .formStyle(.grouped)
            .navigationTitle("Advanced Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #endif
    }
}
