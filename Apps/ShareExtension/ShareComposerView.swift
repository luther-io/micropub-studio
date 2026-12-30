import CoreGraphics
import MPCMSKit
import SwiftData
import SwiftUI

struct ShareComposerView: View {
    enum DeliveryMode: String, CaseIterable, Identifiable {
        case publishNow = "Publish Now"
        case serverDraft = "Server Draft"
        case offlineQueue = "Queue Offline"

        var id: String { rawValue }
    }

    let initialPayload: SharedPayload
    let storage: AppGroupStorage
    let onFinish: () -> Void
    let onCancel: () -> Void

    @State private var accounts: [Account] = []
    @State private var selectedAccountID: UUID?
    @State private var includeGPSLocation: Bool = true
    @State private var postType: PostType = .note
    @State private var deliveryMode: DeliveryMode = .publishNow
    @State private var title: String = ""
    @State private var targetURL: String = ""
    @State private var commentary: String = ""
    @State private var tagsText: String = ""
    @State private var attachments: [DraftAttachment] = []
    @State private var warnings: [String] = []
    @State private var isSubmitting = false
    @State private var uploadProgress: Double?
    @State private var errorMessage: String?

    private let tokenStore = KeychainTokenStore(accessGroup: KeychainTokenStore.sharedAccessGroup)

    private var selectedAccount: Account? {
        if let selectedAccountID, let match = accounts.first(where: { $0.id == selectedAccountID }) {
            return match
        }
        return accounts.first
    }

    private var canSubmit: Bool {
        guard let account = selectedAccount, !isSubmitting else { return false }
        if deliveryMode == .offlineQueue { return true }
        return account.canCreate
    }

    private var availableTypes: [PostType] {
        var types: [PostType] = [.bookmark, .reply, .note, .photo]
        if selectedAccount?.supportsVideo == true || attachments.contains(where: { $0.kind == .video }) {
            types.append(.video)
        }
        return types
    }

    var body: some View {
        NavigationStack {
            Group {
                if accounts.isEmpty {
                    ContentUnavailableView(
                        "No Connected Sites",
                        systemImage: "person.crop.circle.badge.exclamationmark",
                        description: Text("Open MPCMS Studio and sign in with IndieAuth to share posts from other apps.")
                    )
                    .padding()
                } else {
                    composerForm
                }
            }
            .navigationTitle("Share to MPCMS")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                        .keyboardShortcut(.cancelAction)
                        .disabled(isSubmitting)
                }

                if !accounts.isEmpty {
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            submit()
                        } label: {
                            if isSubmitting {
                                ProgressView().controlSize(.small)
                            } else {
                                Text(deliveryMode == .offlineQueue ? "Queue" : "Post")
                                    .fontWeight(.semibold)
                            }
                        }
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!canSubmit)
                    }
                }
            }
            .onAppear {
                bootstrap()
            }
        }
    }

    private var composerForm: some View {
        Form {
            if let account = selectedAccount, !account.canCreate {
                Section {
                    Label(
                        "This site is signed in with read-only scopes. Re-authorize in MPCMS Studio to publish, or choose Queue Offline.",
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
                if accounts.count > 1 {
                    Picker("Site", selection: $selectedAccountID) {
                        ForEach(accounts) { account in
                            Text(account.siteName).tag(Optional(account.id))
                        }
                    }
                }

                Picker("Post Type", selection: $postType) {
                    ForEach(availableTypes) { type in
                        Label(type.displayName, systemImage: type.systemImage).tag(type)
                    }
                }

                Picker("Action", selection: $deliveryMode) {
                    ForEach(DeliveryMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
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
                Section("Title") {
                    TextField("Title", text: $title)
                }
            }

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
            // Make URL visible in commentary immediately when switching a shared URL to Note.
            if newValue == .note, (oldValue == .bookmark || oldValue == .reply),
               !targetURL.isEmpty, !commentary.contains(targetURL)
            {
                commentary = commentary.isEmpty ? targetURL : "\(commentary)\n\n\(targetURL)"
            }
        }
    }

    private func bootstrap() {
        let settings = storage.loadSettings()
        accounts = settings.accounts
        selectedAccountID = settings.selectedAccountID ?? settings.accounts.first?.id
        includeGPSLocation = settings.includeGPSLocation
        deliveryMode = settings.defaultPostStatus == .draft ? .serverDraft : .publishNow

        title = initialPayload.title
        commentary = initialPayload.text
        attachments = initialPayload.attachments
        warnings = initialPayload.warnings

        if let url = initialPayload.sharedURL {
            targetURL = url.absoluteString
            postType = .bookmark
        } else if attachments.contains(where: { $0.kind == .video }) {
            postType = .video
        } else if !attachments.isEmpty {
            postType = .photo
        } else {
            postType = .note
        }
    }

    private func parsedTags() -> [String] {
        tagsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func submit() {
        guard let account = selectedAccount, !isSubmitting else { return }
        errorMessage = nil

        if postType == .bookmark || postType == .reply {
            let trimmed = targetURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed), SecureRedirectPolicy.isHTTPOrHTTPS(url) else {
                errorMessage = "Enter a valid http:// or https:// URL."
                return
            }
        }

        let targetStatus: PostStatus = (deliveryMode == .serverDraft) ? .draft : .published
        let queueOnly = (deliveryMode == .offlineQueue)

        isSubmitting = true

        let snapshot = DraftSnapshot(
            id: initialPayload.draftID,
            accountID: account.id,
            postType: postType,
            title: title,
            content: commentary,
            bookmarkOf: postType == .bookmark ? targetURL : "",
            inReplyTo: postType == .reply ? targetURL : "",
            tags: parsedTags(),
            targetStatus: targetStatus,
            attachments: attachments,
            syncState: .queued
        )

        Task {
            defer {
                isSubmitting = false
                uploadProgress = nil
            }
            do {
                let container = try storage.makeModelContainer()
                let context = ModelContext(container)
                let targetID = snapshot.id
                let descriptor = FetchDescriptor<LocalDraft>(predicate: #Predicate { $0.id == targetID })
                if let existing = (try? context.fetch(descriptor))?.first {
                    existing.apply(snapshot: snapshot)
                } else {
                    context.insert(LocalDraft(snapshot: snapshot))
                }
                try context.save()

                if queueOnly {
                    onFinish()
                    return
                }

                let engine = DraftSyncEngine(storage: storage, startMonitoringNetwork: false)
                uploadProgress = attachments.isEmpty ? nil : 0
                _ = try await engine.syncDraft(
                    id: snapshot.id,
                    modelContext: context,
                    accounts: accounts,
                    tokenStore: tokenStore,
                    stripGPSMetadata: !includeGPSLocation,
                    onUploadProgress: { progress in
                        Task { @MainActor in
                            uploadProgress = progress
                        }
                    }
                )
                onFinish()
            } catch {
                if DraftSyncEngine.isTransientNetworkError(error) {
                    onFinish()
                } else {
                    errorMessage = error.localizedDescription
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
