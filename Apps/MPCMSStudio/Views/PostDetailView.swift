import MPCMSKit
import SwiftUI

struct PostDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openURL) private var openURL

    let post: MicropubPost
    let onOpenComposer: (ComposerRoute) -> Void

    @State private var confirmDelete = false
    @State private var selectedPhotoIndex: Int = 0
    @State private var showPhotoGrid: Bool = false

    // Inline editing state
    @State private var isEditingCaption = false
    @State private var draftCaption: String = ""
    @State private var isSavingCaption = false
    @State private var editingPhotoIndex: Int?
    @State private var draftPhotoAlt: String = ""
    @State private var isSavingPhotoAlt = false
    @State private var inlineEditError: String?

    private var canInlineEdit: Bool {
        appState.selectedAccount?.canUpdate == true
    }

    private var safeSyndicationLinks: [URL] {
        post.syndication.filter { AppState.isSafeWebURL($0) }
    }

    private var safePhotos: [MediaReference] {
        post.photos.filter { AppState.isSafeWebURL($0.value) }
    }

    private var estimatedReadMinutes: Int? {
        guard post.type == .article else { return nil }
        let words = post.content.split(whereSeparator: \.isWhitespace).count
        guard words >= 40 else { return nil }
        return max(1, Int((Double(words) / 220.0).rounded()))
    }

    private var headerTypeDetail: String? {
        switch post.type {
        case .photo:
            guard !safePhotos.isEmpty else { return nil }
            return "\(safePhotos.count) photo\(safePhotos.count == 1 ? "" : "s")"
        case .video:
            guard !post.videos.isEmpty else { return nil }
            return "\(post.videos.count) video\(post.videos.count == 1 ? "" : "s")"
        case .article:
            if let minutes = estimatedReadMinutes {
                return "\(minutes) min read"
            }
            return nil
        case .bookmark:
            return post.bookmarkOf?.host
        case .reply:
            return post.inReplyTo?.host
        case .note:
            return nil
        }
    }

    private var isShortPlainNote: Bool {
        guard post.contentFormat == .markdown else { return false }
        let trimmed = post.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 280, !trimmed.contains("\n") else { return false }
        let blockPrefixes = ["# ", "## ", "### ", "> ", "- ", "* ", "```", "!["]
        return !blockPrefixes.contains { trimmed.hasPrefix($0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection

                switch post.type {
                case .photo:
                    photoPostBody
                case .reply:
                    replyPostBody
                case .bookmark:
                    bookmarkPostBody
                case .note:
                    notePostBody
                case .article:
                    articlePostBody
                case .video:
                    videoPostBody
                }

                if !post.tags.isEmpty {
                    FlowTagsView(tags: post.tags)
                }

                if !safeSyndicationLinks.isEmpty {
                    syndicationSection
                }
            }
            #if os(iOS)
            .padding(16)
            #else
            .padding(24)
            #endif
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(StudioTheme.canvas)
        .onChange(of: post.id) { _, _ in
            selectedPhotoIndex = 0
            showPhotoGrid = false
            isEditingCaption = false
            editingPhotoIndex = nil
            inlineEditError = nil
        }
        .onChange(of: selectedPhotoIndex) { _, _ in
            editingPhotoIndex = nil
            inlineEditError = nil
        }
        .navigationTitle(post.type.detailedName)
        .navigationSubtitle(appState.selectedAccount?.siteName ?? "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if appState.selectedAccount?.canUpdate == true {
                    Button {
                        if let accountID = appState.selectedAccount?.id {
                            onOpenComposer(.editPost(accountID: accountID, post: post))
                        }
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    .help("Edit post (⌘E)")
                }

                Menu {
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
                            confirmDelete = true
                        } label: {
                            Label("Delete Post", systemImage: "trash")
                        }
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog(
            "Delete this post?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                Task { await appState.deletePost(post, accountID: appState.selectedAccount?.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The post will be soft-deleted on the server. You can undo right after deleting.")
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PostTypeBadge(type: post.type, detailText: headerTypeDetail, prominent: true)
                if post.status == .draft {
                    Label("Draft", systemImage: "doc.badge.clock")
                        .font(.caption.weight(.semibold))
                        .fontDesign(.rounded)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(StudioTheme.amber, in: Capsule())
                        .foregroundStyle(.white)
                }
                Spacer()
            }

            if let title = post.title, !title.isEmpty {
                Text(title)
                    .font(post.type == .article ? StudioTheme.editorialTitle : StudioTheme.friendlyTitle)
                    .textSelection(.enabled)
            }

            WrappingFlowLayout(horizontalSpacing: 10, verticalSpacing: 4) {
                if let siteName = appState.selectedAccount?.siteName {
                    Text(verbatim: siteName)
                        .fontWeight(.medium)
                    Text("·")
                }
                Text(post.published.formatted(date: .abbreviated, time: .shortened))
                if let updated = post.updated, updated.timeIntervalSince(post.published) > 60 {
                    Text("· Updated \(updated.formatted(date: .abbreviated, time: .shortened))")
                }
                if let slug = post.slug, !slug.isEmpty {
                    Text(verbatim: "· /\(slug)")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 16, tint: post.type.accentColor)
    }

    // MARK: - Per-Type Bodies

    @ViewBuilder
    private var photoPostBody: some View {
        if !safePhotos.isEmpty {
            photoGallerySection(safePhotos)
        }
        if !post.videos.isEmpty {
            videosSection
        }
        if let summary = post.summary, !summary.isEmpty {
            summaryCallout(summary, accent: post.type.accentColor)
        }
        inlineCaptionSection
    }

    @ViewBuilder
    private var replyPostBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let inReplyTo = post.inReplyTo, AppState.isSafeWebURL(inReplyTo) {
                linkCard(
                    label: "Replying to",
                    url: inReplyTo,
                    icon: "arrowshape.turn.up.left.fill",
                    accent: PostType.reply.accentColor
                )

                HStack {
                    Capsule()
                        .fill(PostType.reply.accentColor.opacity(0.45))
                        .frame(width: 3, height: 22)
                        .padding(.leading, 22)
                    Spacer()
                }
                .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 12) {
                if let summary = post.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if !post.content.isEmpty {
                    if isShortPlainNote {
                        Text(post.content.trimmingCharacters(in: .whitespacesAndNewlines))
                            .font(.title3)
                            .textSelection(.enabled)
                    } else {
                        bodyContentView
                    }
                }
                if !safePhotos.isEmpty {
                    photoGallerySection(safePhotos)
                }
                if !post.videos.isEmpty {
                    videosSection
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioCard(cornerRadius: 14, tint: PostType.reply.accentColor)
        }
    }

    @ViewBuilder
    private var bookmarkPostBody: some View {
        if let bookmarkOf = post.bookmarkOf, AppState.isSafeWebURL(bookmarkOf) {
            linkCard(
                label: "Bookmarked Link",
                url: bookmarkOf,
                icon: "bookmark.fill",
                accent: PostType.bookmark.accentColor
            )
        }

        if let summary = post.summary, !summary.isEmpty {
            summaryCallout(summary, accent: PostType.bookmark.accentColor)
        }

        if !post.content.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Notes")
                    .font(.caption.weight(.semibold))
                    .fontDesign(.rounded)
                    .foregroundStyle(.secondary)
                bodyContentView
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioCard(cornerRadius: 14)
        }

        if !safePhotos.isEmpty {
            photoGallerySection(safePhotos)
        }
        if !post.videos.isEmpty {
            videosSection
        }
    }

    @ViewBuilder
    private var notePostBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let summary = post.summary, !summary.isEmpty {
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if !post.content.isEmpty {
                if isShortPlainNote {
                    Text(post.content.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.title3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    bodyContentView
                }
            }

            if !safePhotos.isEmpty {
                photoGallerySection(safePhotos)
            }
            if !post.videos.isEmpty {
                videosSection
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 16)
    }

    @ViewBuilder
    private var articlePostBody: some View {
        if let summary = post.summary, !summary.isEmpty {
            summaryCallout(summary, accent: PostType.article.accentColor)
        }
        if !post.videos.isEmpty {
            videosSection
        }
        if !safePhotos.isEmpty {
            photoGallerySection(safePhotos)
        }
        if !post.content.isEmpty {
            bodyContentView
        }
    }

    @ViewBuilder
    private var videoPostBody: some View {
        if !post.videos.isEmpty {
            videosSection
        }
        if !safePhotos.isEmpty {
            photoGallerySection(safePhotos)
        }
        if let summary = post.summary, !summary.isEmpty {
            summaryCallout(summary, accent: PostType.video.accentColor)
        }
        inlineCaptionSection
    }

    // MARK: - Inline Caption Editing

    @ViewBuilder
    private var inlineCaptionSection: some View {
        if let inlineEditError {
            Label(inlineEditError, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }

        if isEditingCaption {
            VStack(alignment: .leading, spacing: 10) {
                Text("Post Caption")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("Write a caption…", text: $draftCaption, axis: .vertical)
                    .lineLimit(2...6)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isSavingCaption)
                HStack {
                    Spacer()
                    Button("Cancel") {
                        isEditingCaption = false
                        inlineEditError = nil
                    }
                    .disabled(isSavingCaption)
                    Button {
                        saveInlineCaption()
                    } label: {
                        if isSavingCaption {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Saving…")
                            }
                        } else {
                            Text("Save")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isSavingCaption)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioCard(cornerRadius: 14, tint: StudioTheme.accent)
        } else if !post.content.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Caption")
                        .font(.caption.weight(.semibold))
                        .fontDesign(.rounded)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if canInlineEdit {
                        Button {
                            beginEditingCaption()
                        } label: {
                            Label("Edit", systemImage: "pencil")
                                .font(.caption.weight(.medium))
                                .fontDesign(.rounded)
                        }
                        .buttonStyle(.borderless)
                        .help("Edit post caption inline")
                    }
                }
                if isShortPlainNote {
                    Text(post.content.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.body)
                        .textSelection(.enabled)
                } else {
                    bodyContentView
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioCard(cornerRadius: 14)
        } else if canInlineEdit {
            Button {
                beginEditingCaption()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "pencil")
                        .font(.caption)
                    Text("Add post caption…")
                        .font(.callout)
                        .fontDesign(.rounded)
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(StudioTheme.card.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(StudioTheme.border, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func beginEditingCaption() {
        inlineEditError = nil
        draftCaption = post.content
        isEditingCaption = true
    }

    private func saveInlineCaption() {
        guard !isSavingCaption else { return }
        inlineEditError = nil
        isSavingCaption = true
        let nextContent = draftCaption
        Task {
            defer { isSavingCaption = false }
            do {
                _ = try await appState.updatePostCaption(post: post, newContent: nextContent)
                isEditingCaption = false
            } catch {
                inlineEditError = error.localizedDescription
            }
        }
    }

    private func beginEditingPhotoAlt(at index: Int, currentAlt: String?) {
        inlineEditError = nil
        draftPhotoAlt = currentAlt ?? ""
        editingPhotoIndex = index
    }

    private func saveInlinePhotoAlt(for photo: MediaReference) {
        guard !isSavingPhotoAlt else { return }
        guard let originalIndex = post.photos.firstIndex(where: { $0.id == photo.id }) else { return }
        inlineEditError = nil
        isSavingPhotoAlt = true
        let nextAlt = draftPhotoAlt
        Task {
            defer { isSavingPhotoAlt = false }
            do {
                _ = try await appState.updatePhotoAltText(post: post, photoIndex: originalIndex, newAlt: nextAlt)
                editingPhotoIndex = nil
            } catch {
                inlineEditError = error.localizedDescription
            }
        }
    }

    // MARK: - Photo Gallery & Media Components

    @ViewBuilder
    private func photoGallerySection(_ photos: [MediaReference]) -> some View {
        if photos.count == 1, let photo = photos.first {
            singlePhotoStage(photo, index: 0, stageHeight: 460)
        } else {
            let safeIndex = min(max(selectedPhotoIndex, 0), photos.count - 1)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("\(photos.count) Photos", systemImage: "photo.on.rectangle.angled")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("Photo Layout", selection: $showPhotoGrid) {
                        Image(systemName: "rectangle.on.rectangle")
                            .accessibilityLabel("Gallery view")
                            .tag(false)
                        Image(systemName: "square.grid.2x2")
                            .accessibilityLabel("Grid view")
                            .tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }

                if showPhotoGrid {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 170, maximum: 260), spacing: 10)],
                        spacing: 10
                    ) {
                        ForEach(Array(photos.enumerated()), id: \.element.id) { idx, photo in
                            Button {
                                selectedPhotoIndex = idx
                                showPhotoGrid = false
                            } label: {
                                Color.secondary.opacity(0.14)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 190)
                                    .overlay {
                                        AsyncImage(url: photo.value) { phase in
                                            switch phase {
                                            case .success(let image):
                                                image.resizable().scaledToFill()
                                            case .failure:
                                                Image(systemName: "photo")
                                                    .foregroundStyle(.secondary)
                                            case .empty:
                                                ProgressView().controlSize(.small)
                                            @unknown default:
                                                EmptyView()
                                            }
                                        }
                                    }
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10)
                                            .strokeBorder(
                                                idx == safeIndex ? PostType.photo.accentColor : Color.clear,
                                                lineWidth: 2.5
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(photo.alt ?? "Photo \(idx + 1) of \(photos.count)")
                        }
                    }
                } else {
                    let activePhoto = photos[safeIndex]
                    ZStack {
                        singlePhotoStage(activePhoto, index: safeIndex, stageHeight: 420)
                    }
                    .overlay(alignment: .topTrailing) {
                        Text("\(safeIndex + 1) / \(photos.count)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.65), in: Capsule())
                            .padding(12)
                    }
                    .overlay(alignment: .leading) {
                        if safeIndex > 0 {
                            photoNavButton(systemImage: "chevron.left", label: "Previous photo") {
                                selectedPhotoIndex = safeIndex - 1
                            }
                            .padding(.leading, 10)
                        }
                    }
                    .overlay(alignment: .trailing) {
                        if safeIndex < photos.count - 1 {
                            photoNavButton(systemImage: "chevron.right", label: "Next photo") {
                                selectedPhotoIndex = safeIndex + 1
                            }
                            .padding(.trailing, 10)
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(photos.enumerated()), id: \.element.id) { idx, photo in
                                Button {
                                    selectedPhotoIndex = idx
                                } label: {
                                    Color.secondary.opacity(0.14)
                                        .frame(width: 72, height: 72)
                                        .overlay {
                                            AsyncImage(url: photo.value) { phase in
                                                switch phase {
                                                case .success(let image):
                                                    image.resizable().scaledToFill()
                                                case .failure:
                                                    Image(systemName: "photo")
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                case .empty:
                                                    ProgressView().controlSize(.small)
                                                @unknown default:
                                                    EmptyView()
                                                }
                                            }
                                        }
                                        .clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8)
                                                .strokeBorder(
                                                    idx == safeIndex ? PostType.photo.accentColor : Color.clear,
                                                    lineWidth: 2.5
                                                )
                                        )
                                        .opacity(idx == safeIndex ? 1.0 : 0.72)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Select photo \(idx + 1)")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private func singlePhotoStage(_ photo: MediaReference, index: Int, stageHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: photo.value) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel(photo.alt ?? "Post photo")
                case .failure:
                    VStack(spacing: 8) {
                        Image(systemName: "photo")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text("Could not load photo")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                case .empty:
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Loading photo…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                @unknown default:
                    EmptyView()
                }
            }
            .id(photo.value)
            .frame(maxWidth: .infinity)
            .frame(height: stageHeight)
            .padding(8)
            .background(StudioTheme.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(StudioTheme.border, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)

            if editingPhotoIndex == index {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        TextField("Photo caption / alt text…", text: $draftPhotoAlt)
                            .textFieldStyle(.roundedBorder)
                            .font(.callout)
                            .frame(minWidth: 200)
                            .disabled(isSavingPhotoAlt)
                            .onSubmit { saveInlinePhotoAlt(for: photo) }
                        inlinePhotoAltActionButtons(for: photo)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Photo caption / alt text…", text: $draftPhotoAlt)
                            .textFieldStyle(.roundedBorder)
                            .font(.callout)
                            .disabled(isSavingPhotoAlt)
                            .onSubmit { saveInlinePhotoAlt(for: photo) }
                        HStack(spacing: 8) {
                            Spacer()
                            inlinePhotoAltActionButtons(for: photo)
                        }
                    }
                }
                .padding(10)
                .studioCard(cornerRadius: 10, tint: StudioTheme.accent)
            } else if let alt = photo.alt, !alt.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Text(alt)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    if canInlineEdit {
                        Button {
                            beginEditingPhotoAlt(at: index, currentAlt: photo.alt)
                        } label: {
                            Label("Edit", systemImage: "pencil")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .help("Edit photo caption / alt text")
                    }
                }
            } else if canInlineEdit {
                Button {
                    beginEditingPhotoAlt(at: index, currentAlt: nil)
                } label: {
                    Label("Add photo caption / alt text…", systemImage: "pencil")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    @ViewBuilder
    private func inlinePhotoAltActionButtons(for photo: MediaReference) -> some View {
        Button("Cancel") {
            editingPhotoIndex = nil
            inlineEditError = nil
        }
        .controlSize(.small)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isSavingPhotoAlt)

        Button {
            saveInlinePhotoAlt(for: photo)
        } label: {
            if isSavingPhotoAlt {
                ProgressView()
                    .controlSize(.small)
            } else {
                Text("Save")
                    .lineLimit(1)
            }
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isSavingPhotoAlt)
    }

    private func photoNavButton(systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.black.opacity(0.6), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var videosSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(post.videos) { video in
                VStack(alignment: .leading, spacing: 6) {
                    ManagedVideoPlayer(
                        url: video.value,
                        accessibilityLabelText: video.alt ?? "Post video"
                    )
                    .frame(height: 360)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    if let alt = video.alt, !alt.isEmpty {
                        Text(alt)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var bodyContentView: some View {
        if post.contentFormat == .markdown {
            MarkdownPreviewView(markdown: post.content)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("HTML Content")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Text(post.content)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioCard(cornerRadius: 12)
        }
    }

    private func summaryCallout(_ text: String, accent: Color) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Capsule()
                .fill(accent.opacity(0.8))
                .frame(width: 3)
                .accessibilityHidden(true)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 12)
    }

    private func linkCard(label: String, url: URL, icon: String, accent: Color) -> some View {
        Link(destination: url) {
            HStack(spacing: 12) {
                Capsule()
                    .fill(accent)
                    .frame(width: 4)
                    .accessibilityHidden(true)

                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(label)
                        .font(.caption.weight(.semibold))
                        .fontDesign(.rounded)
                        .foregroundStyle(accent)
                    if let host = url.host, !host.isEmpty {
                        Text(verbatim: host)
                            .font(StudioTheme.friendlyHeadline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    Text(verbatim: url.absoluteString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }

                Spacer()

                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(14)
            .studioCard(cornerRadius: 14, tint: accent)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(url.host ?? url.absoluteString)")
    }

    private var syndicationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Syndicated To")
                .font(.caption.bold())
                .fontDesign(.rounded)
                .foregroundStyle(.secondary)
            WrappingFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(safeSyndicationLinks, id: \.self) { url in
                    Link(destination: url) {
                        Label(url.host ?? url.absoluteString, systemImage: "arrow.up.right.square")
                            .font(.caption.weight(.medium))
                            .fontDesign(.rounded)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(StudioTheme.card, in: Capsule())
                            .overlay(Capsule().strokeBorder(StudioTheme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(StudioTheme.accent)
                    .accessibilityLabel("Syndicated on \(url.host ?? url.absoluteString)")
                }
            }
        }
        .padding(.top, 4)
    }
}

struct FlowTagsView: View {
    let tags: [String]

    var body: some View {
        WrappingFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(tags, id: \.self) { tag in
                Text("#\(tag)")
                    .font(.caption.weight(.semibold))
                    .fontDesign(.rounded)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(StudioTheme.accent.opacity(0.14), in: Capsule())
                    .foregroundStyle(StudioTheme.accent)
                    .accessibilityLabel("Tag \(tag)")
            }
        }
    }
}
