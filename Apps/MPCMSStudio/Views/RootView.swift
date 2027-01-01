import MPCMSKit
import SwiftData
import SwiftUI

struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @Query private var drafts: [LocalDraft]
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .content

    var body: some View {
        @Bindable var state = appState

        Group {
            if appState.accounts.isEmpty && drafts.isEmpty {
                SignInView(isPresentedModally: false)
            } else {
                NavigationSplitView(
                    columnVisibility: $columnVisibility,
                    preferredCompactColumn: $preferredCompactColumn
                ) {
                    SidebarView(onOpenComposer: openComposer)
                        .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 300)
                } content: {
                    contentColumn
                        .id(appState.session.id)
                        .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 460)
                } detail: {
                    detailColumn
                        .id(appState.session.id)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    toastStack
                }
                .animation(reduceMotion ? .default : .snappy, value: appState.undoBanner)
                .animation(reduceMotion ? .default : .snappy, value: appState.infoToast)
            }
        }
        .sheet(isPresented: $state.isPresentingSignIn) {
            SignInView()
        }
        .sheet(item: $state.reauthorizingAccount) { account in
            SignInView(
                initialURL: account.signInURL.absoluteString,
                reauthorizingAccountID: account.id
            )
        }
        .sheet(item: $state.activeComposerSheet) { route in
            ComposerView(route: route)
        }
        #if os(iOS)
        .sheet(isPresented: $state.isPresentingSettings) {
            NavigationStack {
                SettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { state.isPresentingSettings = false }
                        }
                    }
            }
        }
        #endif
        .alert(
            appState.errorRequiresReauth ? "Authorization Required" : "Action Failed",
            isPresented: Binding(
                get: { appState.errorMessage != nil },
                set: {
                    if !$0 {
                        appState.errorMessage = nil
                        appState.errorRequiresReauth = false
                    }
                }
            )
        ) {
            if appState.errorRequiresReauth, let account = appState.selectedAccount {
                Button("Re-authorize") {
                    appState.errorMessage = nil
                    appState.errorRequiresReauth = false
                    appState.reauthorizingAccount = account
                }
            }
            Button("OK", role: .cancel) {
                appState.errorMessage = nil
                appState.errorRequiresReauth = false
            }
        } message: {
            Text(appState.errorMessage ?? "")
        }
        .task(id: appState.session.id) {
            guard appState.selectedAccount != nil else { return }
            async let postsLoad: Void = appState.refreshPosts()
            async let categoriesLoad: Void = appState.refreshCategories()
            _ = await (postsLoad, categoriesLoad)
            if !Task.isCancelled, appState.selectedAccount?.supportsPrivateVisibility == true {
                await appState.refreshReadLater()
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            do {
                try appState.syncEngine.recoverInterruptedDrafts(in: modelContext)
            } catch {
                appState.presentError(error)
            }
            await appState.refreshConnections()
            guard !Task.isCancelled else { return }
            await appState.syncQueuedDraftsIfNeeded(modelContext: modelContext)
        }
    }

    @ViewBuilder
    private var contentColumn: some View {
        if appState.selectedSiteID == nil, appState.selectedSection != .drafts {
            ContentUnavailableView {
                Label("Choose a Site", systemImage: "globe")
            } description: {
                Text("Select a Site to start working, or manage access in Settings → Servers.")
            } actions: {
                SiteSwitcherView()
                #if os(iOS)
                Button("Settings") { appState.isPresentingSettings = true }
                #else
                SettingsLink { Text("Settings") }
                #endif
            }
        } else {
            workspace
        }
    }

    @ViewBuilder
    private var workspace: some View {
        switch appState.selectedSection {
        case .posts:
            PostsListView(onOpenComposer: openComposer)
        case .readLater:
            ReadLaterListView(onOpenComposer: openComposer)
        case .drafts:
            DraftQueueView(onOpenComposer: openComposer)
        case .media:
            MediaLibraryView(onOpenComposer: openComposer)
        }
    }

    @ViewBuilder
    private var detailColumn: some View {
        switch appState.selectedSection {
        case .posts:
            if let post = appState.selectedPost, let siteID = appState.selectedSiteID {
                PostDetailView(siteID: siteID, post: post, onOpenComposer: openComposer)
            } else {
                ContentUnavailableView(
                    "Select a Post",
                    systemImage: "doc.text",
                    description: Text("Choose a post from the list or compose a new one.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(StudioTheme.canvas)
            }
        case .readLater:
            if let bookmark = appState.selectedReadLaterBookmark, let siteID = appState.selectedSiteID {
                ReadLaterDetailView(siteID: siteID, bookmark: bookmark, onOpenComposer: openComposer)
            } else {
                ContentUnavailableView(
                    "Select a Saved Link",
                    systemImage: "bookmark.circle",
                    description: Text("Choose a private bookmark to read, share with a note, reply to, or delete.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(StudioTheme.canvas)
            }
        case .drafts:
            if let draftID = appState.selectedDraftID {
                DraftDetailView(draftID: draftID, onOpenComposer: openComposer)
            } else {
                ContentUnavailableView(
                    "Offline Queue & Local Drafts",
                    systemImage: "tray.and.arrow.up",
                    description: Text("Select any draft to inspect or continue editing.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(StudioTheme.canvas)
            }
        case .media:
            if let asset = appState.selectedMediaAsset, let siteID = appState.selectedSiteID {
                MediaDetailView(siteID: siteID, asset: asset, onOpenComposer: openComposer)
            } else {
                ContentUnavailableView(
                    "Select Media",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("Inspect EXIF, location, variants, or start a new post with any uploaded asset.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(StudioTheme.canvas)
            }
        }
    }

    @ViewBuilder
    private var toastStack: some View {
        VStack(spacing: 8) {
            if let banner = appState.undoBanner {
                undoToast(banner)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
            if let info = appState.infoToast {
                infoToastView(info)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private func openComposer(_ route: ComposerRoute) {
        #if os(macOS)
        openWindow(id: "composer", value: route)
        #else
        appState.activeComposerSheet = route
        #endif
    }

    private func undoToast(_ banner: UndoDeleteBanner) -> some View {
        let shape = RoundedRectangle(cornerRadius: dynamicTypeSize.isAccessibilitySize ? 16 : 28)
        return HStack(spacing: 12) {
            Image(systemName: "trash")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Deleted “\(banner.title)”")
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            Spacer(minLength: 8)
            Button("Undo") {
                Task { await appState.undoLastDelete() }
            }
            .buttonStyle(.borderedProminent)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            #if os(macOS)
            .controlSize(.small)
            #endif
            Button {
                appState.dismissUndoBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .frame(minWidth: 28, minHeight: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss undo banner")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .fontDesign(.rounded)
        .glassEffect(in: shape)
        .frame(maxWidth: 480)
    }

    private func infoToastView(_ toast: InfoToastBanner) -> some View {
        let shape = RoundedRectangle(cornerRadius: dynamicTypeSize.isAccessibilitySize ? 16 : 24)
        return HStack(spacing: 8) {
            Image(systemName: toast.systemImage)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(toast.message)
                .font(.callout.weight(.medium))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .fontDesign(.rounded)
        .glassEffect(in: shape)
    }
}
