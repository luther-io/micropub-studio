import MPCMSKit
import SwiftUI

struct PostsListView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openURL) private var openURL

    let onOpenComposer: (ComposerRoute) -> Void

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            #if os(iOS)
            SiteSwitcherView()
            #endif

            if let account = appState.selectedAccount, account.isReadOnly {
                readOnlyBanner(for: account)
            }

            if let account = appState.selectedAccount, account.canReadDrafts {
                Picker("Status", selection: $state.statusFilter) {
                    ForEach(PostStatusFilter.allCases) { filter in
                        Text(filter.displayName).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .onChange(of: state.statusFilter) { _, _ in
                    Task { await appState.refreshPosts() }
                }
            }

            if appState.isLoadingPosts && !appState.posts.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading posts…")
                        .font(.caption)
                        .fontDesign(.rounded)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(StudioTheme.card)
            }

            List(selection: $state.selectedPost) {
                ForEach(appState.filteredPosts) { post in
                    NavigationLink(value: post) {
                        PostRowView(post: post)
                    }
                    #if os(macOS)
                    .simultaneousGesture(
                        TapGesture(count: 2).onEnded {
                            if let siteID = appState.selectedSiteID,
                               appState.selectedAccount?.canUpdate == true
                            {
                                onOpenComposer(.editPost(siteID: siteID, post: post))
                            }
                        }
                    )
                    #endif
                    .contextMenu {
                        postActions(for: post)
                    }
                    .swipeActions(edge: .trailing) {
                        if appState.selectedAccount?.canDelete == true {
                            Button(role: .destructive) {
                                Task { [siteID = appState.selectedSiteID] in
                                    if let siteID { await appState.deletePost(post, siteID: siteID) }
                                }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        if appState.selectedAccount?.canUpdate == true {
                            Button {
                                if let siteID = appState.selectedSiteID {
                                    onOpenComposer(.editPost(siteID: siteID, post: post))
                                }
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                            .tint(.accentColor)
                        }
                    }
                }

                if appState.postsPaging?.hasMore == true {
                    HStack {
                        Spacer()
                        Button {
                            Task { await appState.loadMorePosts() }
                        } label: {
                            if appState.isLoadingPosts {
                                ProgressView()
                            } else {
                                Text("Load More")
                            }
                        }
                        .frame(minHeight: 44)
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                }
            }
            .scrollContentBackground(.hidden)
            .background(StudioTheme.canvas)
            .overlay {
                if appState.posts.isEmpty && (!appState.hasLoadedPosts || appState.isLoadingPosts) {
                    ProgressView("Loading posts…")
                } else if appState.filteredPosts.isEmpty && appState.hasLoadedPosts && !appState.isLoadingPosts {
                    emptyStateView
                }
            }
            .refreshable {
                await appState.refreshPosts()
            }
            .searchable(text: $state.searchText, prompt: "Search loaded posts and tags")
            .onChange(of: state.typeFilter) { _, _ in
                appState.clearPostSelectionIfFilteredOut()
            }
            .onChange(of: state.searchText) { _, _ in
                appState.clearPostSelectionIfFilteredOut()
            }
        }
        .background(StudioTheme.canvas)
        .navigationTitle("Posts")
        .navigationSubtitle(appState.selectedAccount?.siteLabel ?? "")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if let siteID = appState.selectedSiteID {
                        onOpenComposer(.new(siteID: siteID))
                    }
                } label: {
                    Label("New Post", systemImage: "square.and.pencil")
                }
                .help("Compose a new post (⌘N)")
                .disabled(appState.selectedAccount == nil)
            }

            ToolbarItem(placement: .automatic) {
                Menu {
                    Button {
                        appState.typeFilter = nil
                    } label: {
                        Label("All Types", systemImage: appState.typeFilter == nil ? "checkmark" : "line.3.horizontal.decrease")
                    }
                    Divider()
                    ForEach(PostType.allCases) { type in
                        Button {
                            appState.typeFilter = type
                        } label: {
                            Label(
                                type.displayName,
                                systemImage: appState.typeFilter == type ? "checkmark" : type.systemImage
                            )
                        }
                    }
                } label: {
                    Label(
                        appState.typeFilter?.displayName ?? "Filter",
                        systemImage: appState.typeFilter == nil
                            ? "line.3.horizontal.decrease.circle"
                            : "line.3.horizontal.decrease.circle.fill"
                    )
                }
                .help("Filter posts by type")
            }

            #if os(macOS)
            ToolbarItem(placement: .automatic) {
                Button {
                    Task { await appState.refreshPosts() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Refresh posts (⌘R)")
                .disabled(appState.isLoadingPosts)
            }
            #endif
        }
    }

    @ViewBuilder
    private var emptyStateView: some View {
        if appState.posts.isEmpty {
            ContentUnavailableView {
                Label("No Posts Yet", systemImage: "doc.text")
            } description: {
                #if os(macOS)
                Text("Click New Post or press ⌘N to publish your first entry.")
                #else
                Text("Tap New Post to publish your first entry.")
                #endif
            } actions: {
                if let siteID = appState.selectedSiteID,
                   appState.selectedAccount?.canCreate == true
                {
                    Button("New Post") {
                        onOpenComposer(.new(siteID: siteID))
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        } else {
            ContentUnavailableView {
                Label("No Matching Posts", systemImage: "magnifyingglass")
            } description: {
                Text("No loaded posts match your current search or post type filter.")
            } actions: {
                Button("Clear Filters") {
                    appState.typeFilter = nil
                    appState.searchText = ""
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func readOnlyBanner(for account: Account) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                readOnlyNoticeText
                Spacer()
                reauthButton(for: account)
            }
            VStack(alignment: .leading, spacing: 8) {
                readOnlyNoticeText
                reauthButton(for: account)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.orange.opacity(0.12))
    }

    private var readOnlyNoticeText: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text("Signed in with read-only scopes. Re-authorize with write scopes to publish or view drafts.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func reauthButton(for account: Account) -> some View {
        Button("Re-authorize") {
            appState.reauthorizingAccount = account
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .controlSize(.small)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func postActions(for post: MicropubPost) -> some View {
        if appState.selectedAccount?.canUpdate == true {
            Button {
                if let siteID = appState.selectedSiteID {
                    onOpenComposer(.editPost(siteID: siteID, post: post))
                }
            } label: {
                Label("Edit Post", systemImage: "pencil")
            }
        }
        Button {
            appState.copyToClipboard(post.url.absoluteString, label: "Copied permalink")
        } label: {
            Label("Copy Permalink", systemImage: "link")
        }
        if AppState.isSafeWebURL(post.url) {
            Button {
                openURL(post.url)
            } label: {
                Label("Open on Web", systemImage: "safari")
            }
        }
        if appState.selectedAccount?.canDelete == true {
            Divider()
            Button(role: .destructive) {
                Task { [siteID = appState.selectedSiteID] in
                    if let siteID { await appState.deletePost(post, siteID: siteID) }
                }
            } label: {
                Label("Delete Post", systemImage: "trash")
            }
        }
    }
}

private struct PostRowView: View {
    let post: MicropubPost

    private var mediaAccessibilitySummary: String {
        var parts: [String] = []
        if !post.photos.isEmpty {
            parts.append("\(post.photos.count) photo\(post.photos.count == 1 ? "" : "s")")
        }
        if !post.videos.isEmpty {
            parts.append("\(post.videos.count) video\(post.videos.count == 1 ? "" : "s")")
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: post.type.systemImage)
                            .font(.caption2.weight(.bold))
                            .accessibilityHidden(true)
                        Text(post.type.displayName)
                            .font(.caption2.weight(.bold))
                    }
                    .fontDesign(.rounded)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(post.type.accentColor.opacity(0.92), in: Capsule())

                    if post.status == .draft {
                        Label("Draft", systemImage: "doc.badge.clock")
                            .font(.caption2.bold())
                            .fontDesign(.rounded)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(StudioTheme.amber, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    Spacer()
                    Text(post.published, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Text(post.displayTitle)
                    .font(StudioTheme.friendlyHeadline)
                    .lineLimit(2)

                if let summary = post.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else if post.title != nil, !post.content.isEmpty {
                    Text(post.content)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if !post.tags.isEmpty || !post.photos.isEmpty || !post.videos.isEmpty {
                    HStack(spacing: 8) {
                        if !post.photos.isEmpty {
                            Label("\(post.photos.count)", systemImage: "photo")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("\(post.photos.count) photo\(post.photos.count == 1 ? "" : "s")")
                        }
                        if !post.videos.isEmpty {
                            Label("\(post.videos.count)", systemImage: "video")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("\(post.videos.count) video\(post.videos.count == 1 ? "" : "s")")
                        }
                        ForEach(post.tags.prefix(3), id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if let firstPhoto = post.photos.first, AppState.isSafeWebURL(firstPhoto.value) {
                StudioTheme.card
                    .frame(width: 48, height: 48)
                    .overlay {
                        AsyncImage(url: firstPhoto.value) { phase in
                            if case .success(let image) = phase {
                                image.resizable().scaledToFill()
                            } else {
                                Image(systemName: "photo")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(StudioTheme.border, lineWidth: 0.75)
                    )
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            [
                post.type.displayName,
                post.status == .draft ? "Draft" : nil,
                post.displayTitle,
                mediaAccessibilitySummary.isEmpty ? nil : mediaAccessibilitySummary,
            ]
            .compactMap { $0 }
            .joined(separator: ", ")
        )
    }
}
