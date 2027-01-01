import CoreGraphics
import MPCMSKit
import SwiftData
import SwiftUI

struct ShareComposerView: View {
    let initialPayload: SharedPayload
    let storage: AppGroupStorage
    let onFinish: () -> Void
    let onCancel: () -> Void

    @State private var accounts: [Account] = []
    @State private var selectedSiteID: SiteID?
    @State private var postType: PostType = .note
    @State private var deliveryMode: ShareAction = .publishNow
    @State private var title: String = ""
    @State private var targetURL: String = ""
    @State private var commentary: String = ""
    @State private var tagsText: String = ""
    @State private var attachments: [DraftAttachment] = []
    @State private var warnings: [String] = []
    @State private var isSubmitting = false
    @State private var savedForRecovery = false
    @State private var uploadProgress: Double?
    @State private var errorMessage: String?
    @State private var titleLookup = PageTitleLookupController()
    @State private var didBootstrap = false

    private let tokenStore = KeychainTokenStore(accessGroup: KeychainTokenStore.sharedAccessGroup)

    private var isReadLaterMode: Bool {
        deliveryMode == .readLater
    }

    private var hasOmittedReadLaterFields: Bool {
        !commentary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !attachments.isEmpty
            || !parsedTags().isEmpty
    }

    private var selectedAccount: Account? {
        accounts.account(for: selectedSiteID)
    }

    private var availableDeliveryModes: [ShareAction] {
        if postType == .bookmark {
            return [.readLater, .publishNow, .serverDraft, .offlineQueue]
        }
        return [.publishNow, .serverDraft, .offlineQueue]
    }

    private var canSubmit: Bool {
        guard let account = selectedAccount, !isSubmitting else { return false }
        if deliveryMode == .readLater {
            return account.supportsPrivateVisibility && account.canCreate
        }
        if deliveryMode == .offlineQueue { return true }
        return account.canCreate
    }

    private var confirmButtonTitle: String {
        switch deliveryMode {
        case .readLater: "Save"
        case .offlineQueue: "Queue"
        case .publishNow: "Post"
        case .serverDraft: "Save Draft"
        }
    }

    private var availableTypes: [PostType] {
        var types: [PostType] = [.bookmark, .reply, .note, .photo]
        if selectedAccount?.supportsVideo == true || attachments.contains(where: { $0.kind == .video }) {
            types.append(.video)
        }
        return types
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            content
            Divider()
            HStack {
                cancelButton
                Spacer()
                confirmButton
            }
            .padding()
        }
        .onAppear { bootstrap() }
        #else
        NavigationStack {
            content
                .navigationTitle("Share to Micropub Studio")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { cancelButton }
                    ToolbarItem(placement: .confirmationAction) { confirmButton }
                }
                .onAppear { bootstrap() }
        }
        #endif
    }

    @ViewBuilder
    private var content: some View {
        if accounts.flatMap(\.sites).isEmpty {
            ContentUnavailableView(
                "No Connected Sites",
                systemImage: "person.crop.circle.badge.exclamationmark",
                description: Text("Connect to Server or manage Site access in Micropub Studio → Settings → Servers.")
            )
            .padding()
        } else {
            composerForm.disabled(isSubmitting)
        }
    }

    private var cancelButton: some View {
        Button(savedForRecovery ? "Close" : "Cancel", action: savedForRecovery ? onFinish : onCancel)
            .keyboardShortcut(.cancelAction)
            .disabled(isSubmitting)
    }

    @ViewBuilder
    private var confirmButton: some View {
        if !accounts.isEmpty {
            Button(action: submit) {
                if isSubmitting {
                    ProgressView().controlSize(.small)
                } else {
                    Text(confirmButtonTitle).fontWeight(.semibold)
                }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canSubmit)
        }
    }

    private var composerForm: some View {
        Form {
            if let account = selectedAccount, !account.canCreate {
                Section {
                    Label(
                        "This site is signed in with read-only scopes. Re-authorize in Micropub Studio to publish, or choose Queue Offline.",
                        systemImage: "lock.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
            }

            if !warnings.isEmpty {
                Section {
                    ForEach(warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section {
                if accounts.flatMap(\.sites).count > 1 || selectedAccount == nil {
                    Menu {
                        SiteMenuContent(accounts: accounts, selected: selectedSiteID) { selectedSiteID = $0 }
                    } label: {
                        Label(selectedAccount?.siteLabel ?? "Choose a Site", systemImage: "globe")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if let account = selectedAccount {
                    LabeledContent("Site", value: account.siteLabel)
                }

                Picker("Post Type", selection: $postType) {
                    ForEach(availableTypes) { type in
                        Label(type.displayName, systemImage: type.systemImage).tag(type)
                    }
                }

                Picker("Action", selection: $deliveryMode) {
                    ForEach(availableDeliveryModes) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
            }

            if deliveryMode == .readLater, selectedAccount?.supportsPrivateVisibility != true {
                Section {
                    Label(
                        "This Site does not advertise private visibility. Refresh Sites in Micropub Studio → Settings → Servers → Manage Site Access if your server was recently updated.",
                        systemImage: "lock.slash"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
            }

            if postType == .bookmark || postType == .reply {
                Section(postType == .bookmark ? "Bookmark URL" : "In Reply To") {
                    TextField(
                        "URL",
                        text: $targetURL,
                        prompt: Text(verbatim: "https://example.com")
                    )
                    .labelsHidden()
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                }
            }

            if postType == .bookmark || !title.isEmpty {
                Section {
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
                        if postType == .bookmark && titleLookup.isLookingUp {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityLabel("Looking up page title")
                        }
                    }
                } header: {
                    Text("Title")
                } footer: {
                    if isReadLaterMode {
                        Text("Saved privately to Read Later with URL and title only.")
                    }
                }
            }

            if isReadLaterMode, hasOmittedReadLaterFields {
                Section {
                    Label(
                        "Read Later saves only the URL and title privately. Switch Action to Publish Now, Server Draft, or Queue Offline to include commentary, tags, or attachments.",
                        systemImage: "info.circle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
            }

            if !isReadLaterMode {
                Section("Content") {
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $commentary)
                            .frame(minHeight: 110)
                            .accessibilityLabel("Post commentary")
                        if commentary.isEmpty {
                            Text("Add commentary or notes…")
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 4)
                                .allowsHitTesting(false)
                        }
                    }
                }

                if !attachments.isEmpty {
                    Section("Attachments (\(attachments.count))") {
                        ForEach($attachments) { $att in
                            HStack(alignment: .top, spacing: 10) {
                                ShareThumbnailView(attachment: att, storage: storage)
                                    .frame(width: 52, height: 52)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 4) {
                                    Label(att.filename, systemImage: att.kind == .video ? "video" : "photo")
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                    TextField("Alt text for \(att.filename)", text: $att.altText)
                                        .font(.caption)
                                        .accessibilityLabel("Alt text for \(att.filename)")
                                }
                            }
                        }
                    }
                }

                Section("Tags") {
                    TextField("comma-separated tags", text: $tagsText)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }
            }

            if let uploadProgress {
                Section {
                    ProgressView(value: uploadProgress) {
                        Text("Uploading… \(Int(uploadProgress * 100))%")
                            .font(.caption)
                    }
                }
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.caption)
                }
            }
        }
        .formStyle(.grouped)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: postType) { oldValue, newValue in
            if newValue != .bookmark {
                titleLookup.cancel()
                if deliveryMode == .readLater {
                    deliveryMode = .publishNow
                }
            } else if !targetURL.isEmpty {
                titleLookup.urlDidChange(
                    targetURL,
                    getCurrentTitle: { title },
                    setTitle: { title = $0 }
                )
            }
            // Make URL visible in commentary immediately when switching a shared URL to Note.
            if newValue == .note, (oldValue == .bookmark || oldValue == .reply),
               !targetURL.isEmpty, !commentary.contains(targetURL)
            {
                commentary = commentary.isEmpty ? targetURL : "\(commentary)\n\n\(targetURL)"
            }
        }
        .onChange(of: targetURL) { _, newURL in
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
        .onDisappear {
            titleLookup.cancel()
        }
    }

    private func bootstrap() {
        guard !didBootstrap else { return }
        didBootstrap = true

        let settings = storage.loadSettings()
        accounts = settings.accounts
        selectedSiteID = settings.selectedSiteID
        deliveryMode = settings.defaultPostStatus == .draft ? .serverDraft : .publishNow

        commentary = initialPayload.text
        attachments = initialPayload.attachments
        warnings = initialPayload.warnings

        if let url = initialPayload.sharedURL {
            targetURL = url.absoluteString
            postType = .bookmark
            titleLookup.seedSharedURL(
                url,
                incomingTitle: initialPayload.title,
                getCurrentTitle: { title },
                setTitle: { title = $0 }
            )
        } else {
            title = initialPayload.title
            if attachments.contains(where: { $0.kind == .video }) {
                postType = .video
            } else if !attachments.isEmpty {
                postType = .photo
            } else {
                postType = .note
            }
        }
    }

    private func parsedTags() -> [String] {
        tagsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func submit() {
        guard let selectedSiteID, !isSubmitting else { return }
        let current = storage.loadSettings()
        guard let account = current.accounts.account(for: selectedSiteID), account == selectedAccount else {
            accounts = current.accounts
            self.selectedSiteID = nil
            errorMessage = "Site access or settings changed. Confirm the destination before sharing."
            return
        }
        titleLookup.cancel()
        errorMessage = nil

        let snapshot: DraftSnapshot
        do {
            snapshot = try deliveryMode.snapshot(
                id: initialPayload.draftID, siteID: selectedSiteID, postType: postType,
                title: title, targetURL: targetURL, commentary: commentary, tags: parsedTags(), attachments: attachments
            )
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        isSubmitting = true
        Task {
            defer {
                isSubmitting = false
                uploadProgress = nil
            }
            do {
                let container = try storage.makeModelContainer()
                let context = ModelContext(container)
                try LocalDraft.save(snapshot, in: context)
                savedForRecovery = true
                if snapshot.syncState == .queued {
                    onFinish()
                    return
                }

                let engine = DraftSyncEngine(storage: storage, startMonitoringNetwork: false)
                engine.currentAccounts = { [storage] in storage.loadSettings().accounts }
                uploadProgress = snapshot.attachments.isEmpty ? nil : 0
                _ = try await engine.syncDraft(
                    id: snapshot.id,
                    modelContext: context,
                    accounts: current.accounts,
                    tokenStore: tokenStore,
                    stripGPSMetadata: !current.includeGPSLocation,
                    onUploadProgress: { progress in
                        Task { @MainActor in
                            uploadProgress = progress
                        }
                    }
                )
                onFinish()
            } catch {
                if savedForRecovery && DraftSyncEngine.isTransientNetworkError(error) {
                    if snapshot.targetVisibility == .private { storage.cleanupDraftMedia(draftID: snapshot.id) }
                    onFinish()
                } else {
                    errorMessage = error.localizedDescription + (savedForRecovery ? " Check Drafts & Queue in Studio." : "")
                }
            }
        }
    }
}

private struct ShareThumbnailView: View {
    let attachment: DraftAttachment
    let storage: AppGroupStorage

    @State private var cgImage: CGImage?

    var body: some View {
        Group {
            if let cgImage {
                Image(decorative: cgImage, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color.secondary.opacity(0.15)
                    Image(systemName: attachment.kind == .video ? "film" : "photo")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityLabel(attachment.altText.isEmpty ? attachment.filename : attachment.altText)
        .task(id: attachment.localRelativePath) {
            guard let relPath = attachment.localRelativePath,
                  let localURL = try? storage.safeFileURL(forRelativePath: relPath)
            else { return }
            cgImage = await MediaTranscoder.makeThumbnail(
                forFileURL: localURL,
                maxPixelSize: 120,
                isVideo: attachment.kind == .video
            )
        }
    }
}
