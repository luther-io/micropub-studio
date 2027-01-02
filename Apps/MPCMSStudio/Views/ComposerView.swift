import MPCMSKit
import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct PickedVideoFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("mpcms-picked-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: dest)
            return Self(url: dest)
        }
    }
}

struct ComposerView: View {
    private enum SubmissionPhase: Equatable {
        case idle
        case uploadingMedia(Double)
        case submitting(PostStatus)
        case succeeded(String)
    }

    private struct ContentFingerprint: Equatable {
        var siteID: SiteID
        var postType: PostType
        var visibility: PostVisibility
        var title: String
        var summary: String
        var content: String
        var slug: String
        var bookmarkOf: String
        var inReplyTo: String
        var tags: [String]
        var useCustomPublishDate: Bool
        var attachments: [DraftAttachment]
    }

    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    let route: ComposerRoute

    @State private var draftID: UUID = UUID()
    @State private var siteID = SiteID(accountID: UUID(), uid: nil)
    @State private var remoteURL: URL?
    @State private var originalPost: MicropubPost?
    @State private var primaryAction: ComposerAction = .saveLocal
    @State private var existedInSwiftData = false

    @State private var postType: PostType = .note
    @State private var visibility: PostVisibility = .public
    @State private var title: String = ""
    @State private var summary: String = ""
    @State private var content: String = ""
    @State private var contentFormat: ContentFormat = .markdown
    @State private var slug: String = ""
    @State private var bookmarkOf: String = ""
    @State private var inReplyTo: String = ""
    @State private var tags: [String] = []
    @State private var tagInput: String = ""
    @State private var useCustomPublishDate: Bool = false
    @State private var publishDate: Date = Date()
    @State private var attachments: [DraftAttachment] = []
    @State private var editorSelection: TextSelection?

    @State private var previewLayout: EditorLayoutPreference = .split
    @State private var compactShowPreview = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var isShowingFileImporter = false
    @State private var isDropTargeted = false
    @State private var isSubmitting = false
    @State private var submissionPhase: SubmissionPhase = .idle
    @State private var composerError: String?
    @State private var composerNotice: String?
    @State private var noticeDismissTask: Task<Void, Never>?
    @State private var lastSavedAt: Date?
    @State private var localSaveTrigger: Int = 0
    @State private var showAllSuggestedTags = false
    @State private var showDiscardConfirmation = false
    @State private var savedFingerprint: ContentFingerprint?
    @State private var didInitialize = false
    @State private var titleLookup = PageTitleLookupController()
    @State private var alternateAccountCategories: [String]?
    @FocusState private var isEditorFocused: Bool

    private var account: Account? {
        appState.accounts.account(for: siteID)
    }

    private var isEditingExistingPost: Bool {
        remoteURL != nil
    }

    private var hasRemoteOnlyAttachment: Bool {
        attachments.contains { $0.remoteURL != nil && $0.localRelativePath == nil }
    }

    private var currentFingerprint: ContentFingerprint {
        ContentFingerprint(
            siteID: siteID,
            postType: postType,
            visibility: visibility,
            title: title,
            summary: summary,
            content: content,
            slug: slug,
            bookmarkOf: bookmarkOf,
            inReplyTo: inReplyTo,
            tags: tags,
            useCustomPublishDate: useCustomPublishDate,
            attachments: attachments
        )
    }

    private var hasUnsavedChanges: Bool {
        guard let savedFingerprint else { return false }
        return currentFingerprint != savedFingerprint
    }

    private var hasMeaningfulContent: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !bookmarkOf.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !inReplyTo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !tags.isEmpty
            || !attachments.isEmpty
    }

    private var availableVisibilities: [PostVisibility] {
        ComposerVisibilityPolicy.availableVisibilities(
            supportedVisibilities: account?.supportedVisibilities ?? [],
            currentVisibility: visibility,
            originalVisibility: originalPost?.visibility
        )
    }

    private var showsVisibilityPicker: Bool {
        !availableVisibilities.isEmpty
    }

    private var effectiveTargetVisibility: PostVisibility? {
        ComposerVisibilityPolicy.effectiveTargetVisibility(
            currentVisibility: visibility,
            originalVisibility: originalPost?.visibility,
            isEditingExistingPost: isEditingExistingPost,
            supportedVisibilities: account?.supportedVisibilities ?? []
        )
    }

    private var unsupportedVisibilityWarning: String? {
        guard let account else { return nil }
        return ComposerVisibilityPolicy.validationError(
            effectiveVisibility: effectiveTargetVisibility,
            supportedVisibilities: account.supportedVisibilities
        )
    }

    private var targetStatus: PostStatus { primaryAction.targetStatus }
    private var isReadLaterEdit: Bool { originalPost?.isReadLaterBookmark == true }

    private var publishLabel: String {
        switch visibility {
        case .private: "Save Privately"
        case .unlisted: "Publish Unlisted"
        case .public: "Publish Publicly"
        }
    }

    private var primaryActionLabel: String {
        if targetStatus == .draft { return "Save Draft" }
        if isEditingExistingPost, originalPost?.status != .draft { return "Update" }
        if visibility == .private { return "Save Private" }
        return "Publish"
    }

    private var submittingButtonLabel: String {
        switch submissionPhase {
        case .uploadingMedia:
            "Uploading…"
        case .submitting(let status):
            if isEditingExistingPost {
                "Updating…"
            } else {
                status == .draft ? "Saving…" : "Publishing…"
            }
        case .succeeded:
            "Done"
        case .idle:
            primaryActionLabel
        }
    }

    private var availablePostTypes: [PostType] {
        guard let account else { return [.article, .note, .photo, .bookmark, .reply] }
        return PostType.allCases.filter { type in
            type != .video || account.supportsVideo || postType == .video
        }
    }

    private var suggestedTags: [String] {
        let trimmed = tagInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceTags = (siteID == appState.selectedSiteID)
            ? appState.availableTags
            : (alternateAccountCategories ?? [])
        return sourceTags.filter { cat in
            !tags.contains(where: { $0.caseInsensitiveCompare(cat) == .orderedSame })
                && (trimmed.isEmpty || cat.localizedCaseInsensitiveContains(trimmed))
        }
    }

    private var supportsSplitPreview: Bool {
        #if os(macOS)
        return true
        #else
        return horizontalSizeClass == .regular
        #endif
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                topBar
                Divider()
                editorAndPreviewBody
                    .disabled(isSubmitting)
            }
            .background(StudioTheme.canvas)
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        .overlay {
                            Label("Drop photos or videos to attach", systemImage: "paperclip")
                                .font(.headline)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(.regularMaterial, in: Capsule())
                        }
                        .padding(12)
                        .allowsHitTesting(false)
                }
            }
            .navigationTitle(composerTitle)
            .navigationSubtitle(account?.siteLabel ?? "Site unavailable")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSubmitting)
            #endif
            .sensoryFeedback(.success, trigger: localSaveTrigger)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { requestClose() }
                        .disabled(isSubmitting)
                }

                ToolbarItem(placement: .automatic) {
                    Menu {
                        if targetStatus == .draft {
                            if showsVisibilityPicker {
                                visibilityPicker
                            }
                            Button {
                                submit(targetStatus: .published)
                            } label: {
                                Label(publishLabel, systemImage: "paperplane")
                            }
                            .disabled(account == nil)
                        }
                        if primaryAction != .submit(.draft), !isReadLaterEdit {
                            Button {
                                submit(targetStatus: .draft)
                            } label: {
                                Label("Save as Draft on Server", systemImage: "doc.badge.clock")
                            }
                            .disabled(account == nil)
                        }
                        Button {
                            if !tagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                addTagFromInput()
                            }
                            if let validationError = validateBeforeSubmit() {
                                composerError = validationError
                                return
                            }
                            guard saveLocalDraft(syncState: .queued, playHaptic: true) else { return }
                            appState.showInfoToast("Added to offline queue", systemImage: "tray.and.arrow.up")
                            dismiss()
                        } label: {
                            Label(targetStatus == .draft ? "Queue Server Draft" : "Add to Offline Queue",
                                  systemImage: "tray.and.arrow.up")
                        }
                        .disabled(account == nil)
                        Button {
                            if !tagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                addTagFromInput()
                            }
                            saveLocalDraft(syncState: .localDraft, playHaptic: true)
                        } label: {
                            Label("Save as Draft Locally", systemImage: "doc.text")
                        }
                        .keyboardShortcut("s", modifiers: .command)

                        Button {
                            togglePreview()
                        } label: {
                            Label(
                                supportsSplitPreview
                                    ? (previewLayout == .split ? "Hide Live Preview" : "Show Split Preview")
                                    : (compactShowPreview ? "Back to Editor" : "Preview Post"),
                                systemImage: "rectangle.split.2x1"
                            )
                        }
                        .keyboardShortcut("p", modifiers: [.command, .shift])

                        Divider()

                        Button(role: .destructive) {
                            if hasMeaningfulContent || existedInSwiftData {
                                showDiscardConfirmation = true
                            } else {
                                discardDraft()
                            }
                        } label: {
                            Label("Discard Draft", systemImage: "trash")
                        }
                    } label: {
                        Label("More Options", systemImage: "ellipsis.circle")
                    }
                    .help("Draft and editor options")
                    .disabled(isSubmitting)
                }

                #if os(iOS)
                ToolbarItemGroup(placement: .keyboard) {
                    if contentFormat == .markdown {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                keyboardFormatButton("Bold", icon: "bold") { wrapSelection(prefix: "**", suffix: "**", placeholder: "bold") }
                                keyboardFormatButton("Italic", icon: "italic") { wrapSelection(prefix: "*", suffix: "*", placeholder: "italic") }
                                keyboardFormatButton("Heading", icon: "number") { insertLinePrefix("## ") }
                                keyboardFormatButton("Link", icon: "link") { wrapSelection(prefix: "[", suffix: "](https://)", placeholder: "title") }
                                keyboardFormatButton("Quote", icon: "text.quote") { insertLinePrefix("> ") }
                                keyboardFormatButton("Code", icon: "chevron.left.forwardslash.chevron.right") { wrapSelection(prefix: "`", suffix: "`", placeholder: "code") }
                                keyboardFormatButton("List", icon: "list.bullet") { insertLinePrefix("- ") }
                                PasteButton(payloadType: PastedImageData.self) { items in
                                    importPastedImages(items)
                                }
                                .labelStyle(.iconOnly)
                            }
                        }
                    } else {
                        PasteButton(payloadType: PastedImageData.self) { items in
                            importPastedImages(items)
                        }
                        .labelStyle(.iconOnly)
                    }
                    Spacer()
                    Button("Done") { isEditorFocused = false }
                }
                #endif

                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        if primaryAction == .saveLocal {
                            saveAndCloseLocalDraft()
                        } else {
                            submit(targetStatus: targetStatus)
                        }
                    } label: {
                        if isSubmitting {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(submittingButtonLabel)
                                    .fontWeight(.semibold)
                                    .fixedSize()
                            }
                        } else {
                            Text(primaryActionLabel)
                                .fontWeight(.semibold)
                                .fixedSize()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .help("\(primaryActionLabel) (⌘↩)")
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(isSubmitting || (primaryAction == .saveLocal
                        ? !hasMeaningfulContent && tagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        : account == nil))
                }
            }
            .confirmationDialog(
                "Discard this draft?",
                isPresented: $showDiscardConfirmation,
                titleVisibility: .visible
            ) {
                Button("Discard Draft", role: .destructive) {
                    discardDraft()
                }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("This permanently deletes this local draft and any staged media attachments.")
            }
            .fileImporter(
                isPresented: $isShowingFileImporter,
                allowedContentTypes: account?.supportsVideo == true ? [.image, .movie] : [.image],
                allowsMultipleSelection: true
            ) { result in
                handleFileImport(result)
            }
            .onChange(of: selectedPhotoItems) { _, items in
                guard !items.isEmpty else { return }
                Task {
                    await importPhotosPickerItems(items)
                    selectedPhotoItems = []
                }
            }
            .task(id: siteID == appState.selectedSiteID ? nil : account) {
                alternateAccountCategories = nil
                guard let acct = account, siteID != appState.selectedSiteID,
                      let token = try? appState.tokenStore.loadToken(forAccountID: acct.id),
                      let fetched = try? await appState.micropubClient.fetchCategories(account: acct, token: token),
                      !Task.isCancelled, account == acct else { return }
                alternateAccountCategories = fetched.sorted {
                    $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                Task { await importDroppedURLs(urls) }
                return !urls.isEmpty
            } isTargeted: { targeted in
                isDropTargeted = targeted
            }
            .pasteDestination(for: PastedImageData.self) { items in
                importPastedImages(items)
            }
            #if os(macOS)
            .background(
                MacPasteInterceptorView(
                    isEnabled: !isSubmitting,
                    supportsVideo: account?.supportsVideo == true
                ) { decision in
                    handlePasteDecision(decision)
                }
            )
            .focusedSceneValue(\.pasteImageAction) {
                pasteMediaFromClipboard(showEmptyNotice: true)
            }
            #endif
            .onDisappear {
                noticeDismissTask?.cancel()
                titleLookup.cancel()
            }
            .onChange(of: postType) { _, newType in
                if newType != .bookmark {
                    titleLookup.cancel()
                } else if !bookmarkOf.isEmpty {
                    titleLookup.urlDidChange(
                        bookmarkOf,
                        getCurrentTitle: { title },
                        setTitle: { title = $0 }
                    )
                }
            }
            .onChange(of: bookmarkOf) { _, newURL in
                guard postType == .bookmark else { return }
                titleLookup.urlDidChange(
                    newURL,
                    getCurrentTitle: { title },
                    setTitle: { title = $0 }
                )
            }
            .onChange(of: title) { _, newTitle in
                titleLookup.noteTitleChanged(newTitle)
            }
            .onAppear {
                if !didInitialize {
                    loadInitialRoute()
                    savedFingerprint = currentFingerprint
                    didInitialize = true
                }
                if appState.categories.isEmpty {
                    Task { await appState.refreshCategories() }
                }
            }
            .task(id: currentFingerprint) {
                guard didInitialize, !isSubmitting, hasUnsavedChanges, hasMeaningfulContent else { return }
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled, !isSubmitting, hasUnsavedChanges, hasMeaningfulContent else { return }
                saveLocalDraft(syncState: .localDraft, playHaptic: false)
            }
        }
    }

    private var composerTitle: String {
        if case .editDraft = route, primaryAction == .saveLocal { return "Edit Draft" }
        return isEditingExistingPost ? "Edit \(postType.displayName)" : "New \(postType.displayName)"
    }

    private var topBar: some View {
        VStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    topBarPickers
                    Spacer()
                    autoSaveStatusLabel
                    previewModePicker
                }
                VStack(alignment: .leading, spacing: 8) {
                    WrappingFlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
                        topBarPickers
                    }
                    HStack(spacing: 12) {
                        previewModePicker
                        Spacer()
                        autoSaveStatusLabel
                    }
                }
            }
            .padding(.horizontal)
            .padding(.top, 10)

            submissionStatusBanner

            if let unsupportedVisibilityWarning {
                HStack(spacing: 8) {
                    Image(systemName: "lock.slash")
                        .foregroundStyle(.orange)
                    Text(unsupportedVisibilityWarning)
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                }
                .padding(.horizontal)
            }

            if let composerNotice {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.tint)
                    Text(composerNotice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Dismiss") { self.composerNotice = nil }
                        .font(.caption)
                }
                .padding(.horizontal)
            }

            if let composerError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(composerError)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer()
                    Button("Dismiss") { self.composerError = nil }
                        .font(.caption)
                }
                .padding(.horizontal)
            }
        }
        .padding(.bottom, 8)
        .background(StudioTheme.card.opacity(0.75))
    }

    @ViewBuilder
    private var topBarPickers: some View {
        if let acct = account {
            if appState.accounts.flatMap(\.sites).count > 1, !isEditingExistingPost, !hasRemoteOnlyAttachment {
                Menu {
                    SiteMenuContent(accounts: appState.accounts, selected: siteID) { target in
                        guard target != siteID, let next = appState.accounts.account(for: target) else { return }
                        alternateAccountCategories = nil
                        for index in attachments.indices { attachments[index].remoteURL = nil }
                        if postType == .video && !next.supportsVideo { postType = .note }
                        siteID = target
                    }
                } label: {
                    SiteBadgePill(account: acct, showChevron: true)
                }
                .buttonStyle(.plain)
                .disabled(isSubmitting)
                .accessibilityLabel("Destination site: \(acct.siteLabel)")
                .accessibilityHint("Choose the Site for this post")
                .help("Select destination site")
            } else {
                SiteBadgePill(account: acct, showChevron: false)
                    .accessibilityLabel("Site: \(acct.siteLabel)")
                    .help(
                        isEditingExistingPost
                            ? "Editing existing post on \(acct.siteLabel)"
                            : (hasRemoteOnlyAttachment
                                ? "Cannot change site after attaching remote media"
                                : "Site: \(acct.siteLabel)")
                    )
            }
        } else {
            Label("Original Site unavailable · Local draft only", systemImage: "exclamationmark.triangle")
                .foregroundStyle(StudioTheme.amber)
        }

        if isEditingExistingPost {
            PostTypeBadge(type: postType)
        } else {
            Picker("Post Type", selection: $postType) {
                ForEach(availablePostTypes) { type in
                    Label(type.displayName, systemImage: type.systemImage).tag(type)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Post type")
            .help("Select post type")
        }

        if targetStatus == .draft {
            Label(primaryAction == .saveLocal ? "Local Draft" : "Server Draft", systemImage: "doc")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else if isReadLaterEdit {
            Label("Private", systemImage: "lock.fill")
                .font(.subheadline)
                .help("Use Share Publicly in Read Later to share this bookmark.")
        } else if showsVisibilityPicker {
            visibilityPicker
                .labelsHidden()
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Post visibility")
                .help("Select who can see this post")
        }
    }

    private var visibilityPicker: some View {
        Picker("Visibility when published", selection: $visibility) {
            ForEach(availableVisibilities) { option in
                Label(option.displayName, systemImage: option.systemImage).tag(option)
            }
        }
        .pickerStyle(.menu)
    }

    @ViewBuilder
    private var autoSaveStatusLabel: some View {
        if isSubmitting {
            EmptyView()
        } else if hasUnsavedChanges && hasMeaningfulContent {
            Text("Saving locally…")
                .font(.caption)
                .foregroundStyle(.tertiary)
        } else if let lastSavedAt {
            Label("Saved locally \(lastSavedAt.formatted(date: .omitted, time: .shortened))", systemImage: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var submissionStatusBanner: some View {
        switch submissionPhase {
        case .idle:
            EmptyView()
        case .uploadingMedia(let progress):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Uploading media to \(account?.siteLabel ?? "site")… \(Int(progress * 100))%")
                        .font(.caption.weight(.medium))
                    Spacer()
                }
                ProgressView(value: progress)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(StudioTheme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal)
        case .submitting(let status):
            let siteName = account?.siteLabel ?? "site"
            let label = isEditingExistingPost
                ? "Updating post on \(siteName)…"
                : (status == .draft ? "Saving server draft to \(siteName)…" : "Publishing to \(siteName)…")
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(label)
                    .font(.caption.weight(.medium))
                    .fontDesign(.rounded)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(StudioTheme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal)
        case .succeeded(let message):
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color("TypeReply"))
                Text(message)
                    .font(.caption.weight(.semibold))
                    .fontDesign(.rounded)
                    .foregroundStyle(Color("TypeReply"))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color("TypeReply").opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal)
        }
    }

    @ViewBuilder
    private var previewModePicker: some View {
        if supportsSplitPreview {
            Picker("Layout", selection: $previewLayout) {
                Label("Split", systemImage: "rectangle.split.2x1")
                    .tag(EditorLayoutPreference.split)
                Label("Full", systemImage: "rectangle")
                    .tag(EditorLayoutPreference.full)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel("Editor layout")
            .help("Switch between Split live preview and Full editor (⌘⇧P)")
        } else {
            Picker("Layout", selection: $compactShowPreview) {
                Text("Write").tag(false)
                Text("Preview").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel("Editor mode")
        }
    }

    @ViewBuilder
    private var editorAndPreviewBody: some View {
        if supportsSplitPreview {
            switch previewLayout {
            case .full:
                editorColumn
            case .split:
                #if os(macOS)
                HSplitView {
                    editorColumn
                        .frame(minWidth: 320, idealWidth: 480)
                    previewColumn
                        .frame(minWidth: 280, idealWidth: 420)
                }
                #else
                HStack(spacing: 0) {
                    editorColumn
                    Divider()
                    previewColumn
                }
                #endif
            }
        } else if compactShowPreview {
            previewColumn
        } else {
            editorColumn
        }
    }

    private var editorColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                contextualFields

                if contentFormat == .markdown {
                    markdownToolbar
                } else {
                    Label("Editing HTML post", systemImage: "chevron.left.forwardslash.chevron.right")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.quaternary, in: Capsule())
                }

                TextEditor(text: $content, selection: $editorSelection)
                    .focused($isEditorFocused)
                    .scrollContentBackground(.hidden)
                    .font(contentFormat == .html ? .system(.body, design: .monospaced) : .body)
                    .frame(minHeight: 220)
                    .padding(10)
                    .studioCard(cornerRadius: 12)
                    .accessibilityLabel("Post body")
                    .overlay(alignment: .topLeading) {
                        if content.isEmpty {
                            Text(contentFormat == .html ? "Edit HTML content…" : "Write your post in Markdown…")
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 18)
                                .allowsHitTesting(false)
                        }
                    }

                attachmentsSection
                tagsSection
                advancedSection
            }
            .padding()
        }
        .background(StudioTheme.canvas)
        .scrollDismissesKeyboard(.interactively)
    }

    private var previewColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if showsVisibilityPicker && visibility != .public {
                    Label(visibility.displayName, systemImage: visibility.systemImage)
                        .font(.caption.weight(.semibold))
                        .fontDesign(.rounded)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            (visibility == .private ? Color("TypeBookmark") : StudioTheme.amber).opacity(0.18),
                            in: Capsule()
                        )
                        .foregroundStyle(visibility == .private ? Color("TypeBookmark") : StudioTheme.amber)
                }
                if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(title)
                        .font(postType == .article ? StudioTheme.editorialPreviewTitle : StudioTheme.friendlyTitle)
                }
                if postType == .bookmark, !bookmarkOf.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Label(bookmarkOf, systemImage: "bookmark.fill")
                        .font(.callout)
                        .foregroundStyle(PostType.bookmark.accentColor)
                }
                if postType == .reply, !inReplyTo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Label(inReplyTo, systemImage: "arrowshape.turn.up.left.fill")
                        .font(.callout)
                        .foregroundStyle(PostType.reply.accentColor)
                }
                if !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .italic()
                }
                if !attachments.isEmpty, postType == .photo || postType == .video {
                    previewAttachmentsSection
                }
                if contentFormat == .html {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("HTML Content")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Text(content.isEmpty ? "Nothing to preview yet." : content)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .studioCard(cornerRadius: 12)
                } else {
                    MarkdownPreviewView(markdown: content)
                }
                if !attachments.isEmpty, postType != .photo && postType != .video {
                    previewAttachmentsSection
                }
                if !tags.isEmpty {
                    FlowTagsView(tags: tags)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(StudioTheme.canvas)
    }

    @ViewBuilder
    private var previewAttachmentsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(attachments) { attachment in
                VStack(alignment: .leading, spacing: 6) {
                    LocalThumbnailView(
                        attachment: attachment,
                        storage: appState.storage,
                        maxPixelSize: 900,
                        contentMode: .fit
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .bottomLeading) {
                        if attachment.kind == .video {
                            Label("Video", systemImage: "video.fill")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.72), in: Capsule())
                                .foregroundStyle(.white)
                                .padding(8)
                        }
                    }
                    .padding(8)
                    .studioCard(cornerRadius: 12)

                    if !attachment.altText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(attachment.altText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var contextualFields: some View {
        if postType == .bookmark {
            TextField(
                "Bookmark URL",
                text: $bookmarkOf,
                prompt: Text(verbatim: "https://example.com/article")
            )
            .textFieldStyle(.roundedBorder)
            .textContentType(.URL)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            #endif
        }

        if postType == .reply {
            TextField(
                "In Reply To URL",
                text: $inReplyTo,
                prompt: Text(verbatim: "https://example.com/post")
            )
            .textFieldStyle(.roundedBorder)
            .textContentType(.URL)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            #endif
        }

        if postType == .article || postType == .bookmark || !title.isEmpty {
            HStack(spacing: 8) {
                TextField(
                    "Title",
                    text: $title,
                    prompt: Text(
                        postType == .bookmark && titleLookup.isLookingUp
                            ? "Looking up page title…"
                            : "Title"
                    )
                )
                .font(.title3.weight(.semibold))
                .textFieldStyle(.roundedBorder)

                if postType == .bookmark {
                    if titleLookup.isLookingUp {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Looking up page title")
                    } else if PageTitleLookupController.parseLookupURL(bookmarkOf) != nil {
                        Button {
                            fetchBookmarkTitleManually()
                        } label: {
                            Label("Fetch Title", systemImage: "text.magnifyingglass")
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: 10))
                        .controlSize(.small)
                        #if os(iOS)
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("Fetch page title")
                        #endif
                        .fixedSize(horizontal: true, vertical: false)
                        .help("Pull page title from bookmark URL")
                        .disabled(isSubmitting)
                    }
                }
            }
        }

        if postType == .article || !summary.isEmpty {
            TextField("Summary (optional)", text: $summary)
                .textFieldStyle(.roundedBorder)
        }
    }

    private var markdownToolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                formatButton("Bold", icon: "bold") { wrapSelection(prefix: "**", suffix: "**", placeholder: "bold") }
                formatButton("Italic", icon: "italic") { wrapSelection(prefix: "*", suffix: "*", placeholder: "italic") }
                formatButton("Heading", icon: "number") { insertLinePrefix("## ") }
                formatButton("Link", icon: "link") { wrapSelection(prefix: "[", suffix: "](https://)", placeholder: "title") }
                formatButton("Quote", icon: "text.quote") { insertLinePrefix("> ") }
                formatButton("Code", icon: "chevron.left.forwardslash.chevron.right") { wrapSelection(prefix: "`", suffix: "`", placeholder: "code") }
                formatButton("List", icon: "list.bullet") { insertLinePrefix("- ") }
            }
        }
    }

    private func formatButton(_ label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                #if os(iOS)
                .frame(minWidth: 28, minHeight: 26)
                #else
                .frame(minWidth: 28, minHeight: 24)
                #endif
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .controlSize(.small)
        .help(label)
        .accessibilityLabel(label)
    }

    #if os(iOS)
    private func keyboardFormatButton(_ label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(minWidth: 36, minHeight: 36)
        }
        .accessibilityLabel(label)
    }
    #endif

    private var attachmentsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text("Media Attachments")
                        .font(StudioTheme.friendlySubheadline)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer()
                    attachmentActionButtons
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Media Attachments")
                        .font(StudioTheme.friendlySubheadline)
                    WrappingFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                        attachmentActionButtons
                    }
                }
            }

            if !attachments.isEmpty {
                ForEach($attachments) { $attachment in
                    HStack(alignment: .top, spacing: 10) {
                        LocalThumbnailView(attachment: attachment, storage: appState.storage)
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 8))

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: attachment.kind == .video ? "video.fill" : "photo.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                                Text(attachment.filename)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                if attachment.remoteURL != nil {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.green)
                                        .accessibilityLabel("Uploaded")
                                        .help("Uploaded to server")
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    removeAttachment(attachment)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                        #if os(iOS)
                                        .frame(minWidth: 44, minHeight: 44)
                                        #endif
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(attachment.filename)")
                                .help("Remove attachment")
                            }
                            TextField("Alt text for \(attachment.filename)", text: $attachment.altText)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                                .accessibilityLabel("Alt text for \(attachment.filename)")
                        }
                    }
                    .padding(8)
                    .studioCard(cornerRadius: 12)
                }
            } else if postType == .photo || postType == .video {
                #if os(macOS)
                Text(
                    postType == .video
                        ? "Attach an MP4 or MOV video (up to 90 MB). Paste (⌘V), drop files here, or pick from Photos/Files."
                        : "Attach photos (HEIC converts to JPEG with EXIF preserved). Paste a screenshot (⌘V), drop files here, or pick from Photos/Files."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                #else
                Text(
                    postType == .video
                        ? "Attach an MP4 or MOV video (up to 90 MB). Drop files here or pick from Photos/Files."
                        : "Attach photos (HEIC converts to JPEG with EXIF preserved). Paste an image, drop files here, or pick from Photos/Files."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                #endif
            }
        }
    }

    @ViewBuilder
    private var attachmentActionButtons: some View {
        #if os(macOS)
        Button {
            pasteMediaFromClipboard(showEmptyNotice: true)
        } label: {
            Label("Paste", systemImage: "doc.on.clipboard")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .help("Paste image from clipboard (⌘V)")
        #else
        PasteButton(payloadType: PastedImageData.self) { items in
            importPastedImages(items)
        }
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .controlSize(.small)
        .labelStyle(.titleAndIcon)
        .fixedSize(horizontal: true, vertical: false)
        #endif

        PhotosPicker(
            selection: $selectedPhotoItems,
            maxSelectionCount: 10,
            matching: account?.supportsVideo == true ? .any(of: [.images, .videos]) : .images,
            photoLibrary: .shared()
        ) {
            Label("Photos", systemImage: "photo.badge.plus")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)

        Button {
            isShowingFileImporter = true
        } label: {
            Label("Files", systemImage: "folder.badge.plus")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var tagsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tags")
                .font(StudioTheme.friendlySubheadline)

            HStack {
                TextField("Add tag…", text: $tagInput)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onSubmit { addTagFromInput() }
                Button("Add") { addTagFromInput() }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: 10))
                    .controlSize(.small)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(tagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !tags.isEmpty {
                WrappingFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        HStack(spacing: 4) {
                            Text("#\(tag)")
                                .font(.caption.weight(.medium))
                            Button {
                                tags.removeAll { $0 == tag }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.bold))
                                    #if os(iOS)
                                    .frame(minWidth: 28, minHeight: 28)
                                    #endif
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove tag \(tag)")
                        }
                        .padding(.leading, 10)
                        .padding(.trailing, 6)
                        .padding(.vertical, 4)
                        .fontDesign(.rounded)
                        .foregroundStyle(StudioTheme.accent)
                        .background(StudioTheme.accent.opacity(0.15), in: Capsule())
                    }
                }
            }

            if !suggestedTags.isEmpty {
                let displayed = showAllSuggestedTags ? suggestedTags : Array(suggestedTags.prefix(12))
                VStack(alignment: .leading, spacing: 6) {
                    Text("Tags on \(account?.siteLabel ?? "site")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    WrappingFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(displayed, id: \.self) { suggestion in
                            Button("+ \(suggestion)") {
                                tags.append(suggestion)
                                tagInput = ""
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .accessibilityLabel("Add tag \(suggestion)")
                        }
                        if !showAllSuggestedTags && suggestedTags.count > 12 {
                            Button("Show all (\(suggestedTags.count))") {
                                showAllSuggestedTags = true
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                    }
                }
            }
        }
    }

    private var advancedSection: some View {
        DisclosureGroup("Post Options") {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Custom slug (mp-slug)", text: $slug)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .disabled(isEditingExistingPost)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                if isEditingExistingPost {
                    Text("Slugs and canonical URLs cannot be changed after creation.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Toggle("Custom publish date", isOn: $useCustomPublishDate)
                if useCustomPublishDate {
                    DatePicker("Published", selection: $publishDate)
                }
            }
            .padding(.top, 6)
        }
        .font(.subheadline)
    }

    // MARK: - Actions

    private func saveAndCloseLocalDraft() {
        if !tagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addTagFromInput()
        }
        guard hasMeaningfulContent, saveLocalDraft(syncState: .localDraft) else { return }
        appState.showInfoToast("Saved to Drafts & Queue", systemImage: "doc.text")
        dismiss()
    }

    private func requestClose() {
        guard !isSubmitting else { return }
        if !tagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addTagFromInput()
        }
        if hasUnsavedChanges && hasMeaningfulContent {
            guard saveLocalDraft(syncState: .localDraft, playHaptic: false) else { return }
            appState.showInfoToast("Saved to Drafts & Queue", systemImage: "doc.text")
        }
        dismiss()
    }

    private func discardDraft() {
        if existedInSwiftData {
            let targetID = draftID
            let descriptor = FetchDescriptor<LocalDraft>(predicate: #Predicate { $0.id == targetID })
            if let existing = (try? modelContext.fetch(descriptor))?.first {
                modelContext.delete(existing)
                try? modelContext.save()
            }
        }
        appState.storage.cleanupDraftMedia(draftID: draftID)
        dismiss()
    }

    private func removeAttachment(_ attachment: DraftAttachment) {
        if let relPath = attachment.localRelativePath {
            appState.storage.removeStagedFile(relativePath: relPath)
        }
        attachments.removeAll { $0.id == attachment.id }
    }

    private func loadInitialRoute() {
        self.previewLayout = appState.defaultEditorLayout
        self.compactShowPreview = false

        switch route {
        case .new(let newDraftID, let target, let action, let initialType, let initialMediaURL, let initialMediaIsVideo):
            self.draftID = newDraftID
            self.siteID = target
            self.primaryAction = action ?? .submit(appState.defaultPostStatus)
            self.existedInSwiftData = false
            self.visibility = .public
            if let initialType {
                self.postType = initialType
            } else {
                self.postType = availablePostTypes.contains(appState.defaultPostType)
                    ? appState.defaultPostType
                    : (availablePostTypes.first ?? .note)
            }
            if let mediaURL = initialMediaURL {
                let kind: DraftAttachment.Kind = initialMediaIsVideo ? .video : .photo
                self.postType = initialMediaIsVideo ? .video : .photo
                self.attachments = [
                    DraftAttachment(
                        kind: kind,
                        filename: mediaURL.lastPathComponent,
                        contentType: initialMediaIsVideo ? "video/mp4" : "image/webp",
                        localRelativePath: nil,
                        remoteURL: mediaURL,
                        altText: ""
                    ),
                ]
            }

        case .editPost(let target, let post):
            self.siteID = target
            self.remoteURL = post.url
            self.originalPost = post
            self.primaryAction = .submit(post.status)
            self.existedInSwiftData = false
            self.postType = post.type
            self.visibility = post.visibility ?? .public
            self.title = post.title ?? ""
            self.summary = post.summary ?? ""
            self.content = post.content
            self.contentFormat = post.contentFormat
            self.slug = post.slug ?? ""
            self.bookmarkOf = post.bookmarkOf?.absoluteString ?? ""
            self.inReplyTo = post.inReplyTo?.absoluteString ?? ""
            self.tags = post.tags
            self.publishDate = post.published
            self.attachments =
                post.photos.map {
                    DraftAttachment(
                        kind: .photo,
                        filename: $0.value.lastPathComponent,
                        contentType: "image/webp",
                        remoteURL: $0.value,
                        altText: $0.alt ?? ""
                    )
                }
                + post.videos.map {
                    DraftAttachment(
                        kind: .video,
                        filename: $0.value.lastPathComponent,
                        contentType: "video/mp4",
                        remoteURL: $0.value,
                        altText: $0.alt ?? ""
                    )
                }
            titleLookup.seedInitialURL(self.bookmarkOf)

        case .editDraft(let id):
            let descriptor = FetchDescriptor<LocalDraft>(predicate: #Predicate { $0.id == id })
            if let existing = (try? modelContext.fetch(descriptor))?.first {
                let saved = existing.toSnapshot()
                let snap = saved.forEditing
                self.draftID = snap.id
                self.siteID = snap.siteID
                self.primaryAction = snap.primaryAction
                if saved.postType != snap.postType {
                    composerNotice = "Restored the original post type. Review your changes before updating."
                }
                self.remoteURL = snap.remoteURL.flatMap(URL.init(string:))
                self.originalPost = snap.originalPost
                self.existedInSwiftData = true
                self.postType = snap.postType
                self.visibility = snap.targetVisibility ?? .public
                self.title = snap.title
                self.summary = snap.summary
                self.content = snap.content
                self.contentFormat = snap.contentFormat
                self.slug = snap.slug
                self.bookmarkOf = snap.bookmarkOf
                self.inReplyTo = snap.inReplyTo
                self.tags = snap.tags
                self.attachments = snap.attachments
                if let pub = snap.publishedAt {
                    self.useCustomPublishDate = true
                    self.publishDate = pub
                }
                titleLookup.seedInitialURL(self.bookmarkOf)
            }
        }
        if !self.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            titleLookup.seedExistingTitle(self.title)
        }
    }

    private func fetchBookmarkTitleManually() {
        guard postType == .bookmark,
              let parsed = PageTitleLookupController.parseLookupURL(bookmarkOf)
        else {
            return
        }
        let targetRaw = bookmarkOf
        let host = parsed.host ?? targetRaw
        Task {
            let outcome = await titleLookup.fetchNow(
                for: targetRaw,
                getCurrentTitle: { title },
                setTitle: { title = $0 }
            )
            switch outcome {
            case .found, .cancelled:
                break
            case .siteNameOnly(let raw):
                showTransientNotice("Only got the site name “\(raw)” from \(host) — enter a title manually.")
            case .unavailable:
                showTransientNotice("Couldn't fetch a page title from \(host) — enter one manually.")
            }
        }
    }

    private func togglePreview() {
        if supportsSplitPreview {
            previewLayout = (previewLayout == .split) ? .full : .split
        } else {
            compactShowPreview.toggle()
        }
    }

    /// Wraps selected text (or inserts at cursor) using `TextSelection` so formatting never blindly jumps to the end.
    private func wrapSelection(prefix: String, suffix: String, placeholder: String) {
        if let selection = editorSelection,
           case .selection(let range) = selection.indices,
           range.lowerBound >= content.startIndex,
           range.upperBound <= content.endIndex
        {
            let selected = String(content[range])
            let body = selected.isEmpty ? placeholder : selected
            let replacement = prefix + body + suffix
            content.replaceSubrange(range, with: replacement)
            if let newStart = content.index(range.lowerBound, offsetBy: prefix.count, limitedBy: content.endIndex),
               let newEnd = content.index(newStart, offsetBy: body.count, limitedBy: content.endIndex)
            {
                editorSelection = TextSelection(range: newStart..<newEnd)
            }
            return
        }
        if !content.isEmpty, !content.hasSuffix(" "), !content.hasSuffix("\n") {
            content.append(" ")
        }
        content.append(prefix + placeholder + suffix)
    }

    private func insertLinePrefix(_ prefix: String) {
        if let selection = editorSelection,
           case .selection(let range) = selection.indices,
           range.lowerBound >= content.startIndex,
           range.lowerBound <= content.endIndex
        {
            let lineStart = content[..<range.lowerBound].lastIndex(of: "\n").map { content.index(after: $0) } ?? content.startIndex
            content.insert(contentsOf: prefix, at: lineStart)
            return
        }
        if !content.isEmpty, !content.hasSuffix("\n") {
            content.append("\n")
        }
        content.append(prefix)
    }

    private func addTagFromInput() {
        let parts = tagInput
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for part in parts where !tags.contains(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) {
            tags.append(part)
        }
        tagInput = ""
    }

    private func validateBeforeSubmit() -> String? {
        if postType == .bookmark {
            let trimmed = bookmarkOf.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed), AppState.isSafeWebURL(url) else {
                return "Enter a valid http:// or https:// bookmark URL."
            }
        }
        if postType == .reply {
            let trimmed = inReplyTo.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed), AppState.isSafeWebURL(url) else {
                return "Enter a valid http:// or https:// reply target URL."
            }
        }
        if isEditingExistingPost,
           let error = makeSnapshot(targetStatus: targetStatus, syncState: .localDraft).editValidationMessage {
            return error
        }
        if postType == .note,
           content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           attachments.isEmpty
        {
            return isEditingExistingPost ? "Write some content before updating." : "Write some content or attach media first."
        }
        if let visibilityError = ComposerVisibilityPolicy.validationError(
            effectiveVisibility: effectiveTargetVisibility,
            supportedVisibilities: account?.supportedVisibilities ?? []
        ) {
            return visibilityError
        }
        return nil
    }

    private func makeSnapshot(targetStatus: PostStatus, syncState: DraftSyncState) -> DraftSnapshot {
        DraftSnapshot(
            id: draftID,
            accountID: siteID.accountID,
            destinationUID: siteID.uid,
            remoteURL: remoteURL?.absoluteString,
            postType: postType,
            title: title,
            summary: summary,
            content: content,
            contentFormat: contentFormat,
            slug: slug,
            bookmarkOf: postType == .bookmark ? bookmarkOf : "",
            inReplyTo: postType == .reply ? inReplyTo : "",
            tags: tags,
            targetStatus: targetStatus,
            targetVisibility: effectiveTargetVisibility,
            publishedAt: useCustomPublishDate ? publishDate : nil,
            attachments: attachments,
            syncState: syncState,
            originalPost: originalPost,
            updatedAt: Date()
        )
    }

    private func upsertLocalDraft(snapshot: DraftSnapshot) -> Bool {
        do {
            try LocalDraft.save(snapshot, in: modelContext)
            existedInSwiftData = true
            return true
        } catch {
            composerError = "Could not save local draft: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    private func saveLocalDraft(syncState: DraftSyncState, playHaptic: Bool = true) -> Bool {
        composerError = nil
        let snapshot = makeSnapshot(targetStatus: targetStatus, syncState: syncState)
        if upsertLocalDraft(snapshot: snapshot) {
            savedFingerprint = currentFingerprint
            lastSavedAt = Date()
            if playHaptic {
                localSaveTrigger += 1
            }
            return true
        }
        return false
    }

    private func submit(targetStatus: PostStatus) {
        guard !isSubmitting, let destination = account else { return }
        // A validation or delivery failure must never promote the next retry to Publish.
        if targetStatus == .draft { primaryAction = .submit(.draft) }
        titleLookup.cancel()
        composerError = nil
        composerNotice = nil

        if !tagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addTagFromInput()
        }

        if let validationError = validateBeforeSubmit() {
            composerError = validationError
            return
        }

        let online = appState.syncEngine.isOnline
        let snapshot = makeSnapshot(targetStatus: targetStatus, syncState: online ? .localDraft : .queued)
        guard upsertLocalDraft(snapshot: snapshot) else { return }
        savedFingerprint = currentFingerprint

        if !online {
            appState.showInfoToast("Offline — queued to sync automatically", systemImage: "tray.and.arrow.up")
            dismiss()
            return
        }

        isSubmitting = true
        let hasPendingMedia = attachments.contains(where: { $0.remoteURL == nil })
        submissionPhase = hasPendingMedia ? .uploadingMedia(0) : .submitting(targetStatus)

        Task {
            do {
                _ = try await appState.syncEngine.syncDraft(
                    id: draftID,
                    modelContext: modelContext,
                    accounts: appState.accounts,
                    tokenStore: appState.tokenStore,
                    stripGPSMetadata: !appState.includeGPSLocation,
                    onUploadProgress: { progress in
                        Task { @MainActor in
                            if progress >= 1.0 {
                                submissionPhase = .submitting(targetStatus)
                            } else {
                                submissionPhase = .uploadingMedia(progress)
                            }
                        }
                    }
                )
                let siteName = destination.siteLabel
                let successMessage: String
                if targetStatus == .draft {
                    successMessage = "Saved server draft to \(siteName)"
                } else if isEditingExistingPost, originalPost?.status != .draft {
                    successMessage = "Post updated on \(siteName)"
                } else {
                    successMessage = effectiveTargetVisibility == .private
                        ? "Saved privately to \(siteName)" : "Published to \(siteName)"
                }
                submissionPhase = .succeeded(successMessage)
                await appState.refreshPosts()
                await appState.refreshCategories()
                if account?.supportsPrivateVisibility == true,
                   effectiveTargetVisibility == .private || originalPost?.visibility == .private
                {
                    await appState.refreshReadLater()
                }
                appState.showInfoToast(successMessage)
                try? await Task.sleep(for: .milliseconds(450))
                isSubmitting = false
                dismiss()
            } catch {
                isSubmitting = false
                submissionPhase = .idle
                if DraftSyncEngine.isTransientNetworkError(error) {
                    appState.showInfoToast("Saved to Drafts & Queue", systemImage: "tray.and.arrow.up")
                    dismiss()
                } else {
                    composerError = error.localizedDescription
                }
            }
        }
    }

    private func importPhotosPickerItems(_ items: [PhotosPickerItem]) async {
        for item in items {
            let isMovie = item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) })
            do {
                if isMovie {
                    guard account?.supportsVideo == true else {
                        composerError = "Video uploads are disabled on this server."
                        continue
                    }
                    if let video = try await item.loadTransferable(type: PickedVideoFile.self) {
                        defer { try? FileManager.default.removeItem(at: video.url) }
                        let prepared = try MediaTranscoder.validateVideoForUpload(fileURL: video.url)
                        let attID = UUID()
                        let ext = video.url.pathExtension.isEmpty ? "mov" : video.url.pathExtension
                        let relPath = try appState.storage.stageFile(
                            from: video.url,
                            draftID: draftID,
                            attachmentID: attID,
                            fileExtension: ext
                        )
                        attachments.append(
                            DraftAttachment(
                                id: attID,
                                kind: .video,
                                filename: prepared.filename,
                                contentType: prepared.contentType,
                                localRelativePath: relPath
                            )
                        )
                        if !isEditingExistingPost, postType == .note { postType = .video }
                    }
                } else if let data = try await item.loadTransferable(type: Data.self) {
                    let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                    let shortID = UUID().uuidString.prefix(8).lowercased()
                    let filename = "photo-\(shortID).\(ext)"
                    try stageImageData(data, filename: filename)
                }
            } catch {
                composerError = error.localizedDescription
            }
        }
    }

    private func stageImageData(_ data: Data, filename: String) throws {
        let prepared = try MediaTranscoder.prepareImageForUpload(
            data: data,
            filename: filename,
            stripGPSMetadata: !appState.includeGPSLocation
        )
        let attID = UUID()
        let relPath = try appState.storage.stageData(
            prepared.data,
            draftID: draftID,
            attachmentID: attID,
            fileExtension: URL(fileURLWithPath: prepared.filename).pathExtension
        )
        attachments.append(
            DraftAttachment(
                id: attID,
                kind: .photo,
                filename: prepared.filename,
                contentType: prepared.contentType,
                localRelativePath: relPath
            )
        )
        if !isEditingExistingPost, postType == .note { postType = .photo }
    }

    private func showTransientNotice(_ message: String) {
        noticeDismissTask?.cancel()
        composerNotice = message
        noticeDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            if composerNotice == message {
                composerNotice = nil
            }
        }
    }

    private func importPastedImages(_ items: [PastedImageData]) {
        guard !isSubmitting, !items.isEmpty else { return }
        composerError = nil
        var attachedCount = 0
        for item in items where !item.data.isEmpty {
            let shortID = UUID().uuidString.prefix(8).lowercased()
            let ext = item.fileExtension.isEmpty ? "png" : item.fileExtension
            do {
                try stageImageData(item.data, filename: "pasted-image-\(shortID).\(ext)")
                attachedCount += 1
            } catch {
                composerError = error.localizedDescription
            }
        }
        if attachedCount > 0 {
            showTransientNotice(
                attachedCount == 1
                    ? "Attached pasted image"
                    : "Attached \(attachedCount) pasted images"
            )
        }
    }

    private func handlePasteDecision(_ decision: ClipboardPasteDecision) {
        guard !isSubmitting else { return }
        switch decision {
        case .passThroughText:
            break
        case .attachImages(let images):
            composerError = nil
            var attachedCount = 0
            for image in images {
                do {
                    try stageImageData(image.data, filename: image.suggestedFilename)
                    attachedCount += 1
                } catch {
                    composerError = error.localizedDescription
                }
            }
            if attachedCount > 0 {
                showTransientNotice(
                    attachedCount == 1
                        ? "Attached pasted image"
                        : "Attached \(attachedCount) pasted images"
                )
            }
        case .attachFileURLs(let urls):
            composerError = nil
            Task {
                let beforeCount = attachments.count
                await importDroppedURLs(urls)
                let added = attachments.count - beforeCount
                if added > 0 {
                    showTransientNotice(
                        added == 1
                            ? "Attached pasted media"
                            : "Attached \(added) pasted media items"
                    )
                }
            }
        }
    }

    #if os(macOS)
    private func pasteMediaFromClipboard(showEmptyNotice: Bool) {
        guard !isSubmitting else { return }
        let decision = MacPasteboardReader.inspectGeneralPasteboard(
            isSingleLineFieldEditor: false,
            supportsVideo: account?.supportsVideo == true,
            forceAttach: true
        )
        if case .passThroughText = decision {
            if showEmptyNotice {
                showTransientNotice("Clipboard does not contain an image.")
            }
            return
        }
        handlePasteDecision(decision)
    }
    #endif

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            Task { await importDroppedURLs(urls) }
        case .failure(let error):
            composerError = error.localizedDescription
        }
    }

    private func importDroppedURLs(_ urls: [URL]) async {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let utType = UTType(filenameExtension: url.pathExtension)
                if utType?.conforms(to: .movie) == true {
                    guard account?.supportsVideo == true else {
                        composerError = "Video uploads are disabled on this server."
                        continue
                    }
                    let prepared = try MediaTranscoder.validateVideoForUpload(fileURL: url)
                    let attID = UUID()
                    let relPath = try appState.storage.stageFile(
                        from: url,
                        draftID: draftID,
                        attachmentID: attID,
                        fileExtension: url.pathExtension.isEmpty ? "mp4" : url.pathExtension
                    )
                    attachments.append(
                        DraftAttachment(
                            id: attID,
                            kind: .video,
                            filename: prepared.filename,
                            contentType: prepared.contentType,
                            localRelativePath: relPath
                        )
                    )
                    if !isEditingExistingPost, postType == .note { postType = .video }
                } else {
                    try MediaTranscoder.validateInputImageFileSize(at: url)
                    let data = try Data(contentsOf: url)
                    try stageImageData(data, filename: url.lastPathComponent)
                }
            } catch {
                composerError = error.localizedDescription
            }
        }
    }
}
