import MPCMSKit
import SwiftData
import SwiftUI

@main
struct MPCMSStudioApp: App {
    @State private var appState: AppState
    private let modelContainer: ModelContainer

    init() {
        let storage = AppGroupStorage()
        let state = AppState(storage: storage)
        let container: ModelContainer
        do {
            container = try storage.makeModelContainer()
        } catch {
            state.isUsingInMemoryDraftStore = true
            state.errorMessage = "Could not open persistent draft storage (\(error.localizedDescription)). Local drafts will not persist after quitting."
            container = try! storage.makeModelContainer(inMemory: true)
        }

        // Garbage-collect any orphaned staged media directories left behind by crashes or dismissed sheets.
        let context = ModelContext(container)
        let activeIDs = Set(((try? context.fetch(FetchDescriptor<LocalDraft>())) ?? []).map(\.id))
        storage.garbageCollectOrphanedMedia(activeDraftIDs: activeIDs)

        state.configureAutoSync(modelContainer: container)
        self._appState = State(initialValue: state)
        self.modelContainer = container
    }

    var body: some Scene {
        WindowGroup("Micropub Studio", id: "main") {
            RootView()
                .environment(appState)
                .modelContainer(modelContainer)
                .tint(StudioTheme.accent)
        }
        #if os(macOS)
        .commands {
            AppCommands(appState: appState)
        }
        #endif

        #if os(macOS)
        WindowGroup("Compose", id: "composer", for: ComposerRoute.self) { $route in
            if let route {
                ComposerView(route: route)
                    .environment(appState)
                    .modelContainer(modelContainer)
                    .tint(StudioTheme.accent)
                    .frame(minWidth: 700, minHeight: 540)
            }
        }
        .defaultSize(width: 980, height: 680)

        Settings {
            SettingsView()
                .environment(appState)
                .modelContainer(modelContainer)
                .tint(StudioTheme.accent)
                .frame(minWidth: 540, idealWidth: 600, minHeight: 400)
        }
        #endif
    }
}

#if os(macOS)
private struct AppCommands: Commands {
    let appState: AppState
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.pasteImageAction) private var pasteImageAction

    private var editableSelectedPost: MicropubPost? {
        switch appState.selectedSection {
        case .posts:
            appState.selectedPost
        case .readLater:
            appState.selectedReadLaterBookmark
        case .drafts, .media:
            nil
        }
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Post") {
                if let accountID = appState.selectedAccount?.id {
                    openWindow(id: "composer", value: ComposerRoute.new(accountID: accountID))
                }
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(appState.selectedAccount == nil)

            Divider()

            Button("Open Main Window") {
                openWindow(id: "main")
            }
            .keyboardShortcut("0", modifiers: .command)
        }

        CommandGroup(after: .pasteboard) {
            Button("Paste Image as Attachment") {
                pasteImageAction?()
            }
            .keyboardShortcut("v", modifiers: [.command, .option])
            .disabled(pasteImageAction == nil)
        }

        CommandMenu("Posts") {
            Button("Refresh") {
                Task {
                    switch appState.selectedSection {
                    case .posts:
                        await appState.refreshPosts()
                    case .readLater:
                        await appState.refreshReadLater(showToastOnSuccess: true)
                    case .media:
                        await appState.refreshMedia()
                    case .drafts:
                        break
                    }
                }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(appState.selectedAccount == nil)

            Button("Edit Selected Post") {
                if let accountID = appState.selectedAccount?.id,
                   let post = editableSelectedPost
                {
                    openWindow(id: "composer", value: ComposerRoute.editPost(accountID: accountID, post: post))
                }
            }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(editableSelectedPost == nil || appState.selectedAccount?.canUpdate != true)

            Divider()

            Button("Posts") { appState.selectedSection = .posts }
                .keyboardShortcut("1", modifiers: .command)
            Button("Read Later") { appState.selectedSection = .readLater }
                .keyboardShortcut("2", modifiers: .command)
            Button("Drafts & Queue") { appState.selectedSection = .drafts }
                .keyboardShortcut("3", modifiers: .command)
            Button("Media Library") { appState.selectedSection = .media }
                .keyboardShortcut("4", modifiers: .command)
        }
    }
}
#endif
