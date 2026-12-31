import MPCMSKit
import SwiftUI

struct SignInView: View {
    private enum SignInProvider {
        case indieAuth
        case microBlog
    }

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let initialURL: String
    let reauthorizingAccountID: UUID?
    let isPresentedModally: Bool

    @State private var siteAddress: String
    @State private var signingInProvider: SignInProvider?
    @State private var localError: String?
    @State private var showAdvancedShortcutInError = false
    @State private var isPresentingAdvancedSetup = false
    @FocusState private var isAddressFocused: Bool

    private var isSigningIn: Bool {
        signingInProvider != nil
    }

    init(
        initialURL: String = "",
        reauthorizingAccountID: UUID? = nil,
        isPresentedModally: Bool = true
    ) {
        self.initialURL = initialURL
        self.reauthorizingAccountID = reauthorizingAccountID
        self.isPresentedModally = isPresentedModally
        self._siteAddress = State(initialValue: initialURL)
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            if isPresentedModally {
                HStack {
                    Text(reauthorizingAccountID == nil ? "Connect Site" : "Re-authorize Site")
                        .font(StudioTheme.friendlyHeadline)
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(isSigningIn)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(StudioTheme.card.opacity(0.75))
                Divider()
            }
            signInFormScroll
        }
        .background(StudioTheme.canvas)
        .frame(minWidth: 500, minHeight: isPresentedModally ? 560 : 500)
        #else
        NavigationStack {
            signInFormScroll
                .navigationTitle(reauthorizingAccountID == nil ? "Connect Site" : "Re-authorize Site")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if isPresentedModally {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { dismiss() }
                                .disabled(isSigningIn)
                        }
                    }
                }
        }
        #endif
    }

    private var signInFormScroll: some View {
        @Bindable var state = appState

        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection

                VStack(alignment: .leading, spacing: 8) {
                    Text("Sign-in Address (IndieAuth)")
                        .font(StudioTheme.friendlySubheadline)

                    TextField(
                        "Sign-in Address",
                        text: $siteAddress,
                        prompt: Text(verbatim: "https://cms.example.com/sites/your-site/")
                    )
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    .focused($isAddressFocused)
                    .disabled(reauthorizingAccountID != nil || isSigningIn)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .onSubmit { startIndieAuthSignIn() }

                    Text(verbatim: "Works with Micropub CMS (copy your site's Sign-in Address from Edit site details) and any site that supports IndieAuth.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let localError {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(localError, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.callout)
                        if showAdvancedShortcutInError {
                            Button {
                                isPresentingAdvancedSetup = true
                            } label: {
                                Label("Open Advanced Setup", systemImage: "slider.horizontal.3")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            #if os(macOS)
                            .controlSize(.small)
                            #endif
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                Button {
                    startIndieAuthSignIn()
                } label: {
                    HStack(spacing: 8) {
                        Spacer()
                        if signingInProvider == .indieAuth {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(signingInProvider == .indieAuth ? "Signing In…" : "Continue with IndieAuth")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                    #if os(iOS)
                    .frame(minHeight: 36)
                    #endif
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(siteAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSigningIn)

                if reauthorizingAccountID == nil {
                    HStack(spacing: 12) {
                        VStack { Divider() }
                        Text("or connect directly")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        VStack { Divider() }
                    }

                    Button {
                        startMicroBlogSignIn()
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 9)
                                    .fill(StudioTheme.microBlogGradient)
                                    .frame(width: 34, height: 34)
                                Image(systemName: "bubble.left.and.text.bubble.right.fill")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.white)
                            }
                            .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(signingInProvider == .microBlog ? "Connecting to Micro.blog…" : "Sign in with Micro.blog")
                                    .font(.callout.weight(.semibold))
                                    .fontDesign(.rounded)
                                    .foregroundStyle(.primary)
                                Text(verbatim: "Opens micro.blog directly — no sign-in URL needed.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if signingInProvider == .microBlog {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "arrow.up.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .studioCard(cornerRadius: 14)
                    }
                    .buttonStyle(.plain)
                    .disabled(isSigningIn)
                }

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(StudioTheme.accent)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    Text("On the consent screen, select **Read-write** so Micropub Studio can publish posts, upload media, and manage drafts.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .studioCard(cornerRadius: 12)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        advancedSetupButton
                        Spacer()
                        localhostBadgeButton
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        advancedSetupButton
                        localhostBadgeButton
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 480, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(StudioTheme.canvas)
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $isPresentingAdvancedSetup) {
            AdvancedSettingsSheet()
        }
        .onAppear {
            if reauthorizingAccountID == nil {
                isAddressFocused = true
            }
        }
    }

    private var advancedSetupButton: some View {
        Button {
            isPresentingAdvancedSetup = true
        } label: {
            Label("Advanced Setup…", systemImage: "slider.horizontal.3")
                .font(.callout)
                .lineLimit(1)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var localhostBadgeButton: some View {
        if appState.allowLocalhostTesting {
            Button {
                isPresentingAdvancedSetup = true
            } label: {
                Label("Localhost dev testing enabled", systemImage: "wrench.and.screwdriver")
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(StudioTheme.accent.opacity(0.15), in: Capsule())
                    .foregroundStyle(StudioTheme.accent)
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var headerSection: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(StudioTheme.brandGradient)
                    .frame(width: 50, height: 50)
                Image(systemName: "globe")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(reauthorizingAccountID == nil ? "Connect a Site" : "Re-authorize Site")
                    .font(StudioTheme.friendlyTitle)
                Text(verbatim: "Sign in with IndieAuth or Micro.blog to compose, edit, and publish.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func startIndieAuthSignIn() {
        guard !isSigningIn else { return }
        localError = nil
        showAdvancedShortcutInError = false
        signingInProvider = .indieAuth
        Task {
            defer { signingInProvider = nil }
            do {
                _ = try await appState.signIn(rawMeURL: siteAddress, reauthorizing: reauthorizingAccountID)
                if isPresentedModally {
                    dismiss()
                }
            } catch let authError as IndieAuthError where authError == .cancelled {
                // User dismissed the sheet intentionally.
            } catch let authError as IndieAuthError where authError == .localhostTestingDisabled {
                localError = authError.localizedDescription
                showAdvancedShortcutInError = true
            } catch {
                localError = error.localizedDescription
            }
        }
    }

    private func startMicroBlogSignIn() {
        guard !isSigningIn else { return }
        localError = nil
        showAdvancedShortcutInError = false
        signingInProvider = .microBlog
        Task {
            defer { signingInProvider = nil }
            do {
                _ = try await appState.signInWithMicroBlog()
                if isPresentedModally {
                    dismiss()
                }
            } catch let authError as IndieAuthError where authError == .cancelled {
                // User dismissed the sheet intentionally.
            } catch {
                localError = error.localizedDescription
            }
        }
    }
}
