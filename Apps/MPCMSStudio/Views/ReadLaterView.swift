import Foundation
import MPCMSKit
import SwiftUI

struct ReadLaterListView: View {
    @Environment(AppState.self) private var appState

    let onOpenComposer: (ComposerRoute) -> Void

    @State private var searchText: String = ""
    @State private var isPresentingSaveSheet = false
    @State private var bookmarkPendingDelete: MicropubPost?

    private var account: Account? {
        appState.selectedAccount
    }

    private var filteredBookmarks: [MicropubPost] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return appState.readLaterBookmarks }
        return appState.readLaterBookmarks.filter { item in
            let haystack = [
                item.title ?? "",
                item.bookmarkOf?.absoluteString ?? "",
                item.bookmarkOf?.host ?? "",
                item.content,
            ].joined(separator: " ")
            return haystack.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            #if os(iOS)
            SiteSwitcherView()
            #endif

            if appState.isLoadingReadLater && appState.hasLoadedReadLater {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Refreshing Read Later…")
                        .font(.caption)
                        .fontDesign(.rounded)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(StudioTheme.card)
            }

            Group {
                if let account, !account.supportsPrivateVisibility {
                ContentUnavailableView {
                    Label("Private Bookmarks Unavailable", systemImage: "lock.slash")
                } description: {
                    Text("This site's Micropub config (q=config) does not advertise private visibility. Saving privately is disabled so links are never published publicly by mistake.")
                } actions: {
                    Button {
                        Task {
                            await appState.refreshConfig(for: account)
                            await appState.refreshReadLater()
                        }
                    } label: {
                        Label("Refresh Site Config", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(StudioTheme.canvas)
            } else if let account, !account.canReadPrivatePosts {
                ContentUnavailableView {
                    Label("Permission Required", systemImage: "key.slash")
                } description: {
                    Text("Read Later requires create or update scope to read private bookmarks.")
                } actions: {
                    Button("Re-authorize Site") {
                        appState.reauthorizingAccount = account
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(StudioTheme.canvas)
            } else if !appState.hasLoadedReadLater && appState.isLoadingReadLater {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("Loading Read Later…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(StudioTheme.canvas)
            } else if filteredBookmarks.isEmpty {
                VStack(spacing: 0) {
                    if let readLaterError = appState.readLaterError {
                        errorBanner(readLaterError)
                    }
                    ContentUnavailableView {
                        Label(
                            searchText.isEmpty ? "Nothing Saved Yet" : "No Matching Bookmarks",
                            systemImage: "bookmark.circle"
                        )
                    } description: {
                        Text(
                            searchText.isEmpty
                                ? "Save links privately here or from the Share Sheet, then share, reply, keep, or delete them later."
                                : "Try a different search query."
                        )
                    } actions: {
                        if searchText.isEmpty {
                            Button {
                                isPresentingSaveSheet = true
                            } label: {
                                Label("Save Link…", systemImage: "plus")
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(StudioTheme.canvas)
            } else {
                List(selection: $state.selectedReadLaterBookmark) {
                    if let readLaterError = appState.readLaterError {
                        Section {
                            errorBanner(readLaterError)
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Color.clear)
                        }
                    }

                    ForEach(filteredBookmarks) { bookmark in
                        ReadLaterRowView(bookmark: bookmark)
                            .contentShape(Rectangle())
                            .tag(bookmark)
                            #if os(macOS)
                            .simultaneousGesture(
                                TapGesture(count: 2).onEnded {
                                    if let siteID = appState.selectedSiteID,
                                       appState.selectedAccount?.canUpdate == true
                                    {
                                        onOpenComposer(.editPost(siteID: siteID, post: bookmark))
                                    }
                                }
                            )
                            #endif
                            .contextMenu {
                                if account?.canUpdate == true, let siteID = appState.selectedSiteID {
                                    Button {
                                        onOpenComposer(.editPost(siteID: siteID, post: bookmark))
                                    } label: {
                                        Label("Edit Bookmark", systemImage: "pencil")
                                    }
                                }
                                if let target = bookmark.bookmarkOf, AppState.isSafeWebURL(target) {
                                    Link(destination: target) {
                                        Label("Open Original Page", systemImage: "safari")
                                    }
                                }
                                if account?.canDelete == true {
                                    Divider()
                                    Button(role: .destructive) {
                                        bookmarkPendingDelete = bookmark
                                    } label: {
                                        Label("Delete Bookmark…", systemImage: "trash")
                                    }
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if account?.canDelete == true {
                                    Button(role: .destructive) {
                                        bookmarkPendingDelete = bookmark
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                                if account?.canUpdate == true, let siteID = appState.selectedSiteID {
                                    Button {
                                        onOpenComposer(.editPost(siteID: siteID, post: bookmark))
                                    } label: {
                                        Label("Edit", systemImage: "pencil")
                                    }
                                    .tint(.accentColor)
                                }
                            }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .background(StudioTheme.canvas)
            }
            }
        }
        .background(StudioTheme.canvas)
        .navigationTitle("Read Later")
        .navigationSubtitle(appState.selectedAccount?.siteLabel ?? "")
        .searchable(text: $searchText, prompt: "Search saved bookmarks…")
        .refreshable {
            await appState.refreshReadLater()
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    Task { await appState.refreshReadLater(showToastOnSuccess: true) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Refresh Read Later bookmarks (⌘R)")
                .disabled(appState.isLoadingReadLater)
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    isPresentingSaveSheet = true
                } label: {
                    Label("Save Link", systemImage: "plus")
                }
                .help("Save a page privately to Read Later")
                .disabled(account == nil)
            }
        }
        .sheet(isPresented: $isPresentingSaveSheet) {
            if let siteID = appState.selectedSiteID {
                SaveReadLaterSheet(siteID: siteID)
            }
        }
        .confirmationDialog(
            "Delete saved bookmark?",
            isPresented: Binding(
                get: { bookmarkPendingDelete != nil },
                set: { if !$0 { bookmarkPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Bookmark", role: .destructive) {
                if let target = bookmarkPendingDelete {
                    Task { [siteID = appState.selectedSiteID] in
                        guard let siteID else { return }
                        do {
                            try await appState.deleteReadLaterBookmark(siteID: siteID, target)
                        } catch {
                            guard siteID == appState.selectedSiteID else { return }
                            appState.readLaterError = error.localizedDescription
                        }
                    }
                }
                bookmarkPendingDelete = nil
            }
            Button("Cancel", role: .cancel) {
                bookmarkPendingDelete = nil
            }
        } message: {
            if let target = bookmarkPendingDelete {
                Text("“\(target.displayTitle)” will be removed from Read Later. You can undo right after deleting.")
            }
        }
        .task(id: appState.session.id) {
            await appState.refreshReadLater()
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
            Spacer()
            Button("Retry") {
                Task { await appState.refreshReadLater() }
            }
            .font(.caption.weight(.semibold))
        }
        .padding(10)
        .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal)
        .padding(.top, 8)
    }
}

private struct ReadLaterRowView: View {
    let bookmark: MicropubPost

    private var primaryHeading: String {
        if let title = bookmark.title, !title.isEmpty {
            return title
        }
        return bookmark.bookmarkOf?.absoluteString ?? bookmark.displayTitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label("Private", systemImage: "lock.fill")
                    .font(.caption2.weight(.semibold))
                    .fontDesign(.rounded)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color("TypeBookmark").opacity(0.16), in: Capsule())
                    .foregroundStyle(Color("TypeBookmark"))

                if let host = bookmark.bookmarkOf?.host {
                    Text(verbatim: host)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Text(bookmark.published, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Text(primaryHeading)
                .font(StudioTheme.friendlySubheadline)
                .lineLimit(2)

            if bookmark.title != nil, let target = bookmark.bookmarkOf {
                Text(verbatim: target.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 4)
    }
}

struct ReadLaterDetailView: View {
    @Environment(AppState.self) private var appState

    let siteID: SiteID
    let bookmark: MicropubPost
    let onOpenComposer: (ComposerRoute) -> Void

    @State private var isSharing = false
    @State private var isReplying = false
    @State private var isDeleting = false
    @State private var showDeleteConfirmation = false
    @State private var actionError: String?

    // Inline title editing & on-demand lookup
    @State private var titleLookup = PageTitleLookupController()
    @State private var isEditingTitle = false
    @State private var draftTitle: String = ""
    @State private var isSavingTitle = false
    @State private var titleLookupMessage: String?
    @State private var titleSaveError: String?
    @FocusState private var isTitleFieldFocused: Bool

    private var account: Account? {
        appState.accounts.account(for: siteID)
    }

    private var isBusy: Bool {
        isSharing || isReplying || isDeleting || isSavingTitle
    }

    private var needsBetterTitle: Bool {
        guard let title = bookmark.title, !title.isEmpty else { return true }
        guard let target = bookmark.bookmarkOf else { return false }
        return PageTitleFilter.usableTitle(title, for: target) == nil
    }

    private var hasExistingPrivateContent: Bool {
        !bookmark.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var shareNoteBinding: Binding<String> {
        Binding(
            get: { appState.readLaterShareNotes[siteID]?[bookmark.url] ?? bookmark.content },
            set: { appState.readLaterShareNotes[siteID, default: [:]][bookmark.url] = $0 }
        )
    }

    private var replyDraftBinding: Binding<String> {
        Binding(
            get: { appState.readLaterReplyDrafts[siteID]?[bookmark.url] ?? "" },
            set: { appState.readLaterReplyDrafts[siteID, default: [:]][bookmark.url] = $0 }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerCard

                if let actionError {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .padding(.top, 2)
                        Text(actionError)
                            .font(.callout)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                        Spacer()
                        Button("Dismiss") { self.actionError = nil }
                            .font(.caption)
                    }
                    .padding(12)
                    .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                }

                shareCard
                replyCard

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        privateFootnoteLabel
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer()
                        deleteBookmarkButton
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        privateFootnoteLabel
                        deleteBookmarkButton
                    }
                }
                .padding(.top, 4)
            }
            #if os(iOS)
            .padding(16)
            #else
            .padding(20)
            #endif
            .frame(maxWidth: 740, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(StudioTheme.canvas)
        .navigationTitle("Saved Link")
        .navigationSubtitle(appState.selectedAccount?.siteLabel ?? "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if account?.canUpdate == true {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        onOpenComposer(.editPost(siteID: siteID, post: bookmark))
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    .help("Edit bookmark in composer (⌘E)")
                    .disabled(isBusy)
                }
            }
            if let target = bookmark.bookmarkOf, AppState.isSafeWebURL(target) {
                ToolbarItem(placement: .automatic) {
                    Link(destination: target) {
                        Label("Open Page", systemImage: "safari")
                    }
                    .help("Open bookmarked page in browser")
                }
            }
            ToolbarItem(placement: .destructiveAction) {
                Button(role: .destructive) {
                    showDeleteConfirmation = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(isBusy || account?.canDelete != true)
            }
        }
        .confirmationDialog(
            "Delete saved bookmark?",
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Bookmark", role: .destructive) {
                performDelete()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("“\(bookmark.displayTitle)” will be removed from Read Later. You can undo right after deleting.")
        }
        .onChange(of: bookmark.url) { _, _ in
            resetInlineTitleState()
            actionError = nil
        }
        .onChange(of: draftTitle) { _, newValue in
            titleLookup.noteTitleChanged(newValue)
        }
        .onDisappear {
            titleLookup.cancel()
        }
    }

    private var privateFootnoteLabel: some View {
        Label(
            "Leaving this bookmark here keeps it private.",
            systemImage: "lock.fill"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var deleteBookmarkButton: some View {
        Button(role: .destructive) {
            showDeleteConfirmation = true
        } label: {
            if isDeleting {
                ProgressView().controlSize(.small)
            } else {
                Label("Delete Bookmark", systemImage: "trash")
                    .lineLimit(1)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isBusy || account?.canDelete != true)
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    readLaterPrivacyBadge
                    Spacer()
                    savedTimestampLabel
                }
                VStack(alignment: .leading, spacing: 4) {
                    readLaterPrivacyBadge
                    savedTimestampLabel
                }
            }

            if isEditingTitle {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("Page title…", text: $draftTitle)
                            .textFieldStyle(.roundedBorder)
                            .focused($isTitleFieldFocused)
                            .disabled(isSavingTitle)
                            .onSubmit { saveInlineTitle() }

                        if bookmark.bookmarkOf != nil {
                            Button {
                                fetchBookmarkTitle()
                            } label: {
                                if titleLookup.isLookingUp {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Label("Fetch Title", systemImage: "text.magnifyingglass")
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle(radius: 10))
                            .controlSize(.small)
                            #if os(iOS)
                            .labelStyle(.iconOnly)
                            .accessibilityLabel("Fetch page title")
                            #endif
                            .fixedSize(horizontal: true, vertical: false)
                            .help("Pull page title from bookmarked URL")
                            .disabled(titleLookup.isLookingUp || isSavingTitle)
                        }
                    }

                    if let titleLookupMessage {
                        Text(titleLookupMessage)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if let titleSaveError {
                        Label(titleSaveError, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            Text("Updates only the title; bookmark stays private.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer()
                            inlineTitleSaveButtons
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Updates only the title; bookmark stays private.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Spacer()
                                inlineTitleSaveButtons
                            }
                        }
                    }
                }
                .padding(10)
                .background(StudioTheme.canvas.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(StudioTheme.border, lineWidth: 1)
                )

                if let target = bookmark.bookmarkOf, AppState.isSafeWebURL(target) {
                    bookmarkLinkView(target, prominent: false)
                }
            } else {
                if let title = bookmark.title, !title.isEmpty {
                    Text(title)
                        .font(StudioTheme.friendlyTitle)
                        .textSelection(.enabled)

                    if let target = bookmark.bookmarkOf, AppState.isSafeWebURL(target) {
                        bookmarkLinkView(target, prominent: false)
                    }
                } else if let target = bookmark.bookmarkOf, AppState.isSafeWebURL(target) {
                    bookmarkLinkView(target, prominent: true)
                } else {
                    Text(bookmark.displayTitle)
                        .font(StudioTheme.friendlyTitle)
                        .textSelection(.enabled)
                }

                if account?.canUpdate == true {
                    WrappingFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                        if bookmark.bookmarkOf != nil {
                            Button {
                                fetchBookmarkTitle()
                            } label: {
                                if titleLookup.isLookingUp {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text("Fetching title…")
                                            .lineLimit(1)
                                    }
                                } else {
                                    Label("Fetch Page Title", systemImage: "text.magnifyingglass")
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle(radius: 10))
                            .tint(needsBetterTitle ? StudioTheme.accent : nil)
                            .controlSize(.small)
                            .fixedSize(horizontal: true, vertical: false)
                            .help("Fetch the page title on-device from the bookmarked URL")
                            .disabled(titleLookup.isLookingUp || isBusy)
                        }

                        Button {
                            beginEditingTitle()
                        } label: {
                            Label(
                                bookmark.title == nil ? "Add Title" : "Edit Title",
                                systemImage: "pencil"
                            )
                            .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: 10))
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)
                        .help("Edit this bookmark's title inline")
                        .disabled(isBusy)
                    }
                    .padding(.top, 2)
                }
            }

            if !bookmark.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Divider()
                Text(bookmark.content)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 14)
    }

    private var readLaterPrivacyBadge: some View {
        Label("Read Later · Private", systemImage: "lock.fill")
            .font(.caption.weight(.semibold))
            .fontDesign(.rounded)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color("TypeBookmark").opacity(0.16), in: Capsule())
            .foregroundStyle(Color("TypeBookmark"))
    }

    private var savedTimestampLabel: some View {
        Text("Saved \(bookmark.published.formatted(date: .abbreviated, time: .shortened))")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var inlineTitleSaveButtons: some View {
        Button("Cancel") {
            resetInlineTitleState()
        }
        .controlSize(.small)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isSavingTitle)

        Button {
            saveInlineTitle()
        } label: {
            if isSavingTitle {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Saving…")
                        .lineLimit(1)
                }
            } else {
                Text("Save")
                    .lineLimit(1)
            }
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isSavingTitle)
    }

    private func bookmarkLinkView(_ target: URL, prominent: Bool) -> some View {
        Link(destination: target) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "arrow.up.right.square")
                    .padding(.top, prominent ? 3 : 1)
                Text(verbatim: target.absoluteString)
                    .lineLimit(prominent ? 3 : 2)
                    .multilineTextAlignment(.leading)
            }
            .font(prominent ? StudioTheme.friendlyTitle : .callout)
            .foregroundStyle(StudioTheme.accent)
        }
    }

    private var shareCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Share Publicly", systemImage: "paperplane.fill")
                .font(StudioTheme.friendlyHeadline)

            Text("Publish this bookmark to your site with the current time. It stays private until you choose Share.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if hasExistingPrivateContent {
                if !shareNoteBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Label(
                                "Pre-filled with this bookmark's existing private note — edit or clear it before sharing.",
                                systemImage: "exclamationmark.circle.fill"
                            )
                            .font(.caption)
                            .foregroundStyle(.orange)
                            Spacer(minLength: 8)
                            Button("Clear Note") {
                                shareNoteBinding.wrappedValue = ""
                            }
                            .buttonStyle(.borderless)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .disabled(isBusy)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Label(
                                "Pre-filled with this bookmark's existing private note — edit or clear it before sharing.",
                                systemImage: "exclamationmark.circle.fill"
                            )
                            .font(.caption)
                            .foregroundStyle(.orange)
                            Button("Clear Note") {
                                shareNoteBinding.wrappedValue = ""
                            }
                            .buttonStyle(.borderless)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .disabled(isBusy)
                        }
                    }
                } else {
                    Label(
                        "Existing private note will be removed when shared publicly.",
                        systemImage: "checkmark.circle"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: shareNoteBinding)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 88, maxHeight: 160)
                    .padding(8)
                    .background(StudioTheme.canvas, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(StudioTheme.border, lineWidth: 1)
                    )
                    .disabled(isBusy)
                    .accessibilityLabel("Optional note for sharing")

                if shareNoteBinding.wrappedValue.isEmpty {
                    Text("Optional note about why this is worth reading…")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                        .allowsHitTesting(false)
                }
            }

            HStack {
                if account?.canUpdate != true {
                    Text("Requires update scope.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button {
                    performShare()
                } label: {
                    if isSharing {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Sharing…")
                        }
                    } else {
                        Label("Share Now", systemImage: "paperplane.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isBusy || account?.canUpdate != true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 14)
    }

    private var replyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Reply to Page", systemImage: "arrowshape.turn.up.left.fill")
                .font(StudioTheme.friendlyHeadline)

            Text("Publishes a public reply to the original page, then removes this saved bookmark. If the reply fails, the bookmark stays.")
                .font(.caption)
                .foregroundStyle(.secondary)

            ZStack(alignment: .topLeading) {
                TextEditor(text: replyDraftBinding)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 88, maxHeight: 160)
                    .padding(8)
                    .background(StudioTheme.canvas, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(StudioTheme.border, lineWidth: 1)
                    )
                    .disabled(isBusy)
                    .accessibilityLabel("Public reply text")

                if replyDraftBinding.wrappedValue.isEmpty {
                    Text("Write a public reply to this page…")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                        .allowsHitTesting(false)
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    if account?.canCreate != true || account?.canDelete != true {
                        Text("Requires create and delete scopes.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Spacer()
                    replyActionButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    if account?.canCreate != true || account?.canDelete != true {
                        Text("Requires create and delete scopes.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    HStack {
                        Spacer()
                        replyActionButton
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 14)
    }

    private var replyActionButton: some View {
        Button {
            performReply()
        } label: {
            if isReplying {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Replying…")
                        .lineLimit(1)
                }
            } else {
                Label("Post Reply & Remove", systemImage: "arrowshape.turn.up.left.fill")
                    .lineLimit(1)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .fixedSize(horizontal: true, vertical: false)
        .disabled(
            isBusy
                || replyDraftBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || bookmark.bookmarkOf == nil
                || account?.canCreate != true
                || account?.canDelete != true
        )
    }

    private func resetInlineTitleState() {
        titleLookup.cancel()
        isEditingTitle = false
        draftTitle = ""
        titleLookupMessage = nil
        titleSaveError = nil
    }

    private func beginEditingTitle() {
        titleLookup.cancel()
        titleSaveError = nil
        titleLookupMessage = nil
        draftTitle = bookmark.title ?? ""
        isEditingTitle = true
        isTitleFieldFocused = true
    }

    private func fetchBookmarkTitle() {
        guard let target = bookmark.bookmarkOf else { return }
        titleSaveError = nil
        titleLookupMessage = nil
        let targetURLString = target.absoluteString
        let host = target.host ?? targetURLString
        let existingBookmarkURL = bookmark.url

        Task {
            let outcome = await titleLookup.fetchNow(
                for: targetURLString,
                getCurrentTitle: { draftTitle },
                setTitle: { draftTitle = $0 }
            )
            guard bookmark.url == existingBookmarkURL else { return }
            switch outcome {
            case .found:
                titleLookupMessage = nil
                isEditingTitle = true
                isTitleFieldFocused = true
            case .siteNameOnly(let raw):
                if !isEditingTitle {
                    draftTitle = bookmark.title ?? ""
                }
                titleLookupMessage = "Only got the site name “\(raw)” from \(host) — enter a title manually."
                isEditingTitle = true
                isTitleFieldFocused = true
            case .unavailable:
                if !isEditingTitle {
                    draftTitle = bookmark.title ?? ""
                }
                titleLookupMessage = "Couldn't fetch a page title from \(host) — enter one manually."
                isEditingTitle = true
                isTitleFieldFocused = true
            case .cancelled:
                break
            }
        }
    }

    private func saveInlineTitle() {
        guard !isSavingTitle else { return }
        let trimmedDraft = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingTrimmed = (bookmark.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedDraft == existingTrimmed {
            resetInlineTitleState()
            return
        }

        titleLookup.cancel()
        titleSaveError = nil
        isSavingTitle = true
        let nextTitle = trimmedDraft
        Task {
            defer { isSavingTitle = false }
            do {
                _ = try await appState.updateReadLaterBookmarkTitle(siteID: siteID, bookmark, newTitle: nextTitle)
                resetInlineTitleState()
            } catch {
                titleSaveError = error.localizedDescription
            }
        }
    }

    private func performShare() {
        guard !isBusy else { return }
        titleLookup.cancel()
        actionError = nil
        isSharing = true
        let note = shareNoteBinding.wrappedValue
        let pendingTitle: String? = {
            guard isEditingTitle else { return nil }
            let trimmedDraft = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let existingTrimmed = (bookmark.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedDraft.isEmpty, trimmedDraft != existingTrimmed else { return nil }
            return trimmedDraft
        }()
        Task {
            defer { isSharing = false }
            do {
                try await appState.shareReadLaterBookmark(siteID: siteID, bookmark, note: note, title: pendingTitle)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func performReply() {
        guard !isBusy else { return }
        actionError = nil
        isReplying = true
        let replyText = replyDraftBinding.wrappedValue
        Task {
            defer { isReplying = false }
            do {
                try await appState.replyToReadLaterBookmark(siteID: siteID, bookmark, replyText: replyText)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func performDelete() {
        guard !isBusy else { return }
        actionError = nil
        isDeleting = true
        Task {
            defer { isDeleting = false }
            do {
                try await appState.deleteReadLaterBookmark(siteID: siteID, bookmark)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }
}

struct SaveReadLaterSheet: View {
    let siteID: SiteID
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var urlText: String = ""
    @State private var titleText: String = ""
    @State private var titleLookup = PageTitleLookupController()
    @State private var titleLookupHint: String?
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var account: Account? {
        appState.accounts.account(for: siteID)
    }

    private var supportsPrivate: Bool {
        account?.supportsPrivateVisibility == true
    }

    private var canSave: Bool {
        !isSaving
            && supportsPrivate
            && account?.canCreate == true
            && !urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack {
                Text("Save to Read Later")
                    .font(StudioTheme.friendlyHeadline)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(StudioTheme.card.opacity(0.75))
            Divider()
            formBody
        }
        .frame(minWidth: 460, minHeight: 300)
        #else
        NavigationStack {
            formBody
                .navigationTitle("Save to Read Later")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .disabled(isSaving)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        saveButton
                    }
                }
        }
        #endif
    }

    private var formBody: some View {
        Form {
            if let account {
                LabeledContent("Site", value: account.siteLabel)
            }
            if !supportsPrivate {
                Section {
                    Label(
                        "This site does not advertise private visibility in q=config. Saving is disabled so the link won't be published publicly.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
            }

            Section {
                TextField(
                    "Page URL",
                    text: $urlText,
                    prompt: Text(verbatim: "https://example.org/essay")
                )
                .textContentType(.URL)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .disabled(isSaving)
                .onChange(of: urlText) { _, newValue in
                    titleLookupHint = nil
                    titleLookup.urlDidChange(
                        newValue,
                        getCurrentTitle: { titleText },
                        setTitle: { titleText = $0 }
                    )
                }

                HStack(spacing: 8) {
                    TextField(
                        "Title (optional)",
                        text: $titleText,
                        prompt: Text(titleLookup.isLookingUp ? "Looking up page title…" : "Page title")
                    )
                    .disabled(isSaving)
                    .onChange(of: titleText) { _, newValue in
                        if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            titleLookupHint = nil
                        }
                        titleLookup.noteTitleChanged(newValue)
                    }

                    if titleLookup.isLookingUp {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Looking up page title")
                    } else if PageTitleLookupController.parseLookupURL(urlText) != nil {
                        Button {
                            fetchTitleNow()
                        } label: {
                            Image(systemName: "text.magnifyingglass")
                        }
                        .buttonStyle(.borderless)
                        .help("Fetch page title from URL")
                        .accessibilityLabel("Fetch page title")
                        .disabled(isSaving)
                    }
                }

                if let titleLookupHint {
                    Text(titleLookupHint)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } footer: {
                Text("Saved privately on your site. You can save immediately without waiting for the title lookup.")
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            #if os(macOS)
            Section {
                HStack {
                    Spacer()
                    saveButton
                }
            }
            #endif
        }
        .formStyle(.grouped)
        .onDisappear {
            titleLookup.cancel()
        }
    }

    private var saveButton: some View {
        Button {
            performSave()
        } label: {
            if isSaving {
                ProgressView().controlSize(.small)
            } else {
                Text("Save Privately")
                    .fontWeight(.semibold)
            }
        }
        #if os(macOS)
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        #endif
        .disabled(!canSave)
    }

    private func fetchTitleNow() {
        guard !isSaving, let parsed = PageTitleLookupController.parseLookupURL(urlText) else { return }
        titleLookupHint = nil
        let targetRaw = urlText
        let host = parsed.host ?? targetRaw
        Task {
            let outcome = await titleLookup.fetchNow(
                for: targetRaw,
                getCurrentTitle: { titleText },
                setTitle: { titleText = $0 }
            )
            switch outcome {
            case .found:
                titleLookupHint = nil
            case .siteNameOnly(let raw):
                titleLookupHint = "Only got the site name “\(raw)” from \(host) — you can still save without a title or enter one."
            case .unavailable:
                titleLookupHint = "Couldn't fetch a page title from \(host) — you can still save without a title or enter one."
            case .cancelled:
                break
            }
        }
    }

    private func performSave() {
        guard canSave else { return }
        titleLookup.cancel()
        errorMessage = nil
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                _ = try await appState.saveToReadLater(siteID: siteID, rawURL: urlText, title: titleText)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
