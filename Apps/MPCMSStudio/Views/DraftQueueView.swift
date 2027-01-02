import MPCMSKit
import SwiftData
import SwiftUI

struct DraftQueueView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \LocalDraft.updatedAt, order: .reverse) private var allDrafts: [LocalDraft]

    let onOpenComposer: (ComposerRoute) -> Void

    @State private var draftPendingDelete: LocalDraft?

    private var accountDrafts: [LocalDraft] {
        guard let siteID = appState.selectedSiteID else { return [] }
        return allDrafts.filter { $0.siteID == siteID }
    }

    private var queuedOrFailedDrafts: [LocalDraft] {
        accountDrafts.filter { $0.syncState != .localDraft }
    }

    private var localOnlyDrafts: [LocalDraft] {
        accountDrafts.filter { $0.syncState == .localDraft }
    }

    private var unavailableDrafts: [LocalDraft] {
        allDrafts.filter { appState.accounts.account(for: $0.siteID) == nil }
    }

    private var syncMessage: String {
        if !appState.autoSyncEnabled { return "Automatic sync is off. Use Sync Now when online." }
        return appState.syncEngine.isOnline
            ? "Online — queued posts sync automatically"
            : "Offline — queued posts will sync when reconnected"
    }

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            #if os(iOS)
            SiteSwitcherView()
            #endif

            List(selection: $state.selectedDraftID) {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: appState.syncEngine.isOnline ? "wifi" : "wifi.slash")
                        .foregroundStyle(appState.syncEngine.isOnline ? .green : .orange)
                        .accessibilityHidden(true)
                    Text(syncMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }

            if !queuedOrFailedDrafts.isEmpty {
                Section("Sync Queue (\(queuedOrFailedDrafts.count))") {
                    ForEach(queuedOrFailedDrafts) { draft in
                        draftListRow(draft)
                    }
                }
            }

            if !localOnlyDrafts.isEmpty {
                Section("Local Drafts (\(localOnlyDrafts.count))") {
                    ForEach(localOnlyDrafts) { draft in
                        draftListRow(draft)
                    }
                }
            }

            if !unavailableDrafts.isEmpty {
                Section {
                    DisclosureGroup("Unavailable Sites (\(unavailableDrafts.count))") {
                        Text("These drafts stay on this device. Restore access in Settings → Servers or open a draft to copy its contents.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(unavailableDrafts) { draft in
                            NavigationLink(value: draft.id) {
                                Label(draft.toSnapshot().displayTitle, systemImage: "lock")
                            }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(StudioTheme.canvas)
            .overlay {
                if accountDrafts.isEmpty && unavailableDrafts.isEmpty {
                    ContentUnavailableView {
                        Label("No Local Drafts", systemImage: "tray")
                    } description: {
                        Text("Drafts saved locally, offline posts, and items queued from the Share Extension appear here.")
                    } actions: {
                        if let siteID = appState.selectedSiteID {
                            Button("New Draft") {
                                onOpenComposer(.new(siteID: siteID, action: .saveLocal))
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
        }
        .background(StudioTheme.canvas)
        .navigationTitle("Drafts & Queue")
        .navigationSubtitle(appState.selectedAccount?.siteLabel ?? "")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if let siteID = appState.selectedSiteID {
                        onOpenComposer(.new(siteID: siteID, action: .saveLocal))
                    }
                } label: {
                    Label("New Draft", systemImage: "square.and.pencil")
                }
                .help("Start a local draft (⌘N)")
                .disabled(appState.selectedAccount == nil)
            }

            ToolbarItem(placement: .automatic) {
                Button {
                    Task { await syncAll() }
                } label: {
                    Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                }
                .help("Sync all queued drafts now")
                .disabled(!appState.syncEngine.isOnline || !queuedOrFailedDrafts.contains {
                    $0.toSnapshot().canRetrySync
                })
            }
        }
        .confirmationDialog(
            "Delete this draft?",
            isPresented: Binding(
                get: { draftPendingDelete != nil },
                set: { if !$0 { draftPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Draft", role: .destructive) {
                if let draft = draftPendingDelete {
                    deleteDraft(draft)
                }
                draftPendingDelete = nil
            }
            Button("Cancel", role: .cancel) {
                draftPendingDelete = nil
            }
        } message: {
            Text("This permanently removes the local draft and any staged photos or videos attached to it.")
        }
    }

    private func draftListRow(_ draft: LocalDraft) -> some View {
        let snapshot = draft.toSnapshot()
        let isSyncing = draft.syncState == .syncing || appState.syncEngine.syncingDraftIDs.contains(draft.id)

        return NavigationLink(value: draft.id) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: snapshot.forEditing.postType.systemImage)
                        .foregroundStyle(snapshot.forEditing.postType.accentColor)
                        .accessibilityHidden(true)
                    Text(snapshot.displayTitle)
                        .font(StudioTheme.friendlyHeadline)
                        .lineLimit(2)
                    Spacer()
                    if isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        statusBadge(for: snapshot.syncState)
                    }
                }

                WrappingFlowLayout(horizontalSpacing: 10, verticalSpacing: 4) {
                    if snapshot.syncState == .localDraft {
                        Text("On this device")
                    } else if snapshot.editRecoveryMessage != nil {
                        Text("Review edit")
                    } else if let visibility = snapshot.targetVisibility {
                        Text("Target: \(snapshot.targetStatus.displayName) · \(visibility.displayName)")
                    } else {
                        Text("Target: \(snapshot.targetStatus.displayName)")
                    }
                    if !snapshot.attachments.isEmpty {
                        Label("\(snapshot.attachments.count)", systemImage: "paperclip")
                            .accessibilityLabel("\(snapshot.attachments.count) attachment\(snapshot.attachments.count == 1 ? "" : "s")")
                    }
                    Text(snapshot.updatedAt, style: .relative)
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if let error = snapshot.editRecoveryMessage ?? snapshot.lastError, !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
        .swipeActions(edge: .trailing) {
            if !isSyncing {
                Button(role: .destructive) {
                    draftPendingDelete = draft
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                Button {
                    onOpenComposer(.editDraft(draftID: draft.id))
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .tint(.accentColor)
            }
        }
        .contextMenu {
            if !isSyncing {
                Button {
                    onOpenComposer(.editDraft(draftID: draft.id))
                } label: {
                    Label("Edit in Composer", systemImage: "pencil")
                }
                if snapshot.canRetrySync {
                    Button {
                        Task { await syncSingle(draftID: draft.id) }
                    } label: {
                        Label(snapshot.syncState == .failed ? "Retry Sync" : "Sync Now", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(!appState.syncEngine.isOnline)
                }
                Divider()
                Button(role: .destructive) {
                    draftPendingDelete = draft
                } label: {
                    Label("Delete Draft", systemImage: "trash")
                }
            }
        }
    }

    private func statusBadge(for state: DraftSyncState) -> some View {
        let icon: String
        let bg: Color
        switch state {
        case .localDraft:
            icon = "doc"
            bg = .secondary
        case .queued:
            icon = "clock"
            bg = StudioTheme.accent
        case .syncing:
            icon = "arrow.triangle.2.circlepath"
            bg = StudioTheme.amber
        case .failed:
            icon = "exclamationmark.triangle.fill"
            bg = .red
        }
        return Label(state.displayName, systemImage: icon)
            .font(.caption2.bold())
            .fontDesign(.rounded)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(bg, in: Capsule())
            .foregroundStyle(.white)
    }

    private func syncSingle(draftID: UUID) async {
        do {
            _ = try await appState.syncEngine.syncDraft(
                id: draftID,
                modelContext: modelContext,
                accounts: appState.accounts,
                tokenStore: appState.tokenStore,
                stripGPSMetadata: !appState.includeGPSLocation
            )
            if appState.selectedDraftID == draftID {
                appState.selectedDraftID = nil
            }
            await appState.refreshPosts()
            appState.showInfoToast("Draft synced")
        } catch {
            appState.presentError(error)
        }
    }

    private func syncAll() async {
        guard let siteID = appState.selectedSiteID else { return }
        for draft in queuedOrFailedDrafts where draft.syncState == .failed && draft.toSnapshot().canRetrySync {
            draft.syncState = .queued
        }
        try? modelContext.save()
        let results = await appState.syncEngine.syncAllQueued(
            modelContext: modelContext,
            accounts: appState.accounts,
            tokenStore: appState.tokenStore,
            siteID: siteID,
            stripGPSMetadata: !appState.includeGPSLocation
        )
        guard appState.selectedSiteID == siteID else { return }
        let succeeded = results.values.filter { if case .success = $0 { true } else { false } }.count
        let failed = results.count - succeeded
        if succeeded > 0 {
            await appState.refreshPosts()
        }
        if failed > 0 {
            appState.errorMessage = "Synced \(succeeded) draft\(succeeded == 1 ? "" : "s"); \(failed) failed. Check individual items for details."
        } else if succeeded > 0 {
            appState.showInfoToast("Synced \(succeeded) draft\(succeeded == 1 ? "" : "s")")
        }
    }

    private func deleteDraft(_ draft: LocalDraft) {
        if appState.selectedDraftID == draft.id {
            appState.selectedDraftID = nil
        }
        appState.storage.cleanupDraftMedia(draftID: draft.id)
        modelContext.delete(draft)
        try? modelContext.save()
    }
}

struct DraftDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Query private var allDrafts: [LocalDraft]

    let draftID: UUID
    let onOpenComposer: (ComposerRoute) -> Void

    @State private var confirmDelete = false

    private var draft: LocalDraft? {
        allDrafts.first {
            $0.id == draftID && ($0.siteID == appState.selectedSiteID || appState.accounts.account(for: $0.siteID) == nil)
        }
    }

    var body: some View {
        if let draft {
            let snapshot = draft.toSnapshot()
            let isSyncing = draft.syncState == .syncing || appState.syncEngine.syncingDraftIDs.contains(draft.id)
            let unavailable = appState.accounts.account(for: snapshot.siteID) == nil

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 8) {
                        PostTypeBadge(type: snapshot.forEditing.postType, prominent: true)
                        Text(snapshot.syncState.displayName)
                            .font(.caption.weight(.semibold))
                            .fontDesign(.rounded)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(StudioTheme.card, in: Capsule())
                            .overlay(Capsule().strokeBorder(StudioTheme.border, lineWidth: 1))
                        Spacer()
                    }

                    if !snapshot.title.isEmpty {
                        Text(snapshot.title)
                            .font(snapshot.postType == .article ? StudioTheme.editorialPreviewTitle : StudioTheme.friendlyTitle)
                    }

                    if let error = (unavailable ? nil : snapshot.editRecoveryMessage) ?? snapshot.lastError, !error.isEmpty {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }

                    if unavailable {
                        Label("Original Site unavailable. This draft cannot sync.", systemImage: "lock")
                            .foregroundStyle(StudioTheme.amber)
                        let text = [snapshot.title, snapshot.summary, snapshot.content, snapshot.bookmarkOf,
                                    snapshot.inReplyTo, snapshot.remoteURL ?? "", snapshot.tags.joined(separator: ", ")]
                            .filter { !$0.isEmpty }.joined(separator: "\n\n")
                        if !text.isEmpty {
                            Text(text).textSelection(.enabled)
                            ShareLink("Share Draft Text", item: text)
                        }
                    }
                    if !isSyncing {
                        WrappingFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                            detailButtons(draft: draft, snapshot: snapshot, unavailable: unavailable)
                        }
                    }

                    if !snapshot.attachments.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Attachments (\(snapshot.attachments.count))")
                                .font(.headline)
                            ForEach(snapshot.attachments) { att in
                                HStack(spacing: 10) {
                                    LocalThumbnailView(attachment: att, storage: appState.storage)
                                        .frame(width: 56, height: 56)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(att.filename)
                                            .font(.callout.weight(.medium))
                                        if !att.altText.isEmpty {
                                            Text(att.altText)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        if att.remoteURL != nil {
                                            Label("Uploaded", systemImage: "checkmark.circle.fill")
                                                .font(.caption2)
                                                .foregroundStyle(.green)
                                        }
                                    }
                                    Spacer()
                                    if unavailable, let path = att.localRelativePath,
                                       let url = appState.storage.fileURL(forRelativePath: path) {
                                        ShareLink(item: url)
                                    } else if unavailable, let url = att.remoteURL {
                                        ShareLink(item: url)
                                    }
                                }
                            }
                        }
                    }

                    if !unavailable && !snapshot.content.isEmpty {
                        if snapshot.contentFormat == .markdown {
                            MarkdownPreviewView(markdown: snapshot.content)
                        } else {
                            Text(snapshot.content)
                                .font(.system(.callout, design: .monospaced))
                        }
                    }

                    if !unavailable && !snapshot.tags.isEmpty {
                        FlowTagsView(tags: snapshot.tags)
                    }
                }
                .padding(20)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .background(StudioTheme.canvas)
            .navigationTitle(snapshot.displayTitle)
            .navigationSubtitle(appState.accounts.account(for: snapshot.siteID)?.siteLabel ?? "Site unavailable")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .confirmationDialog(
                "Delete this draft?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button("Delete Draft", role: .destructive) {
                    appState.selectedDraftID = nil
                    appState.storage.cleanupDraftMedia(draftID: draft.id)
                    modelContext.delete(draft)
                    try? modelContext.save()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently removes the local draft and any staged media.")
            }
        } else {
            ContentUnavailableView(
                "Draft Removed",
                systemImage: "tray",
                description: Text("This draft has already been synced or deleted.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(StudioTheme.canvas)
        }
    }

    @ViewBuilder
    private func detailButtons(draft: LocalDraft, snapshot: DraftSnapshot, unavailable: Bool) -> some View {
        if !unavailable {
            Button {
                onOpenComposer(.editDraft(draftID: draft.id))
            } label: {
                Label("Open in Composer", systemImage: "pencil")
                    .lineLimit(1)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 10))
            .fixedSize(horizontal: true, vertical: false)
        }

        if !unavailable, snapshot.canRetrySync {
            Button {
                Task {
                    do {
                        _ = try await appState.syncEngine.syncDraft(
                            id: draft.id,
                            modelContext: modelContext,
                            accounts: appState.accounts,
                            tokenStore: appState.tokenStore,
                            stripGPSMetadata: !appState.includeGPSLocation
                        )
                        appState.selectedDraftID = nil
                        await appState.refreshPosts()
                        appState.showInfoToast("Draft synced")
                    } catch {
                        appState.presentError(error)
                    }
                }
            } label: {
                Label(snapshot.syncState == .failed ? "Retry Sync" : "Sync Now", systemImage: "arrow.triangle.2.circlepath")
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: 10))
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!appState.syncEngine.isOnline)
        }

        Button(role: .destructive) {
            confirmDelete = true
        } label: {
            Label("Delete", systemImage: "trash")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .fixedSize(horizontal: true, vertical: false)
    }
}

private extension DraftSnapshot {
    var canRetrySync: Bool {
        (syncState == .queued || syncState == .failed) && editRecoveryMessage == nil
    }
}
