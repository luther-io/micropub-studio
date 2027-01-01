import MPCMSKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct MediaLibraryView: View {
    enum MediaFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case photos = "Photos"
        case videos = "Videos"

        var id: String { rawValue }
    }

    @Environment(AppState.self) private var appState
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    let onOpenComposer: (ComposerRoute) -> Void

    @State private var filter: MediaFilter = .all
    @State private var selectedPickerItems: [PhotosPickerItem] = []
    @State private var isShowingFileImporter = false
    @State private var isShowingPhotosPicker = false
    @State private var isDropTargeted = false

    private let columns = [
        GridItem(.adaptive(minimum: 115, maximum: 165), spacing: 10),
    ]

    private var filteredAssets: [MediaAsset] {
        appState.mediaAssets.filter { asset in
            switch filter {
            case .all: true
            case .photos: !asset.isVideo
            case .videos: asset.isVideo
            }
        }
    }

    private var isCompactWidth: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            SiteSwitcherView()
            #endif

            if !appState.mediaAssets.isEmpty {
                Picker("Media Type", selection: $filter) {
                    ForEach(MediaFilter.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
            }

            if appState.isLoadingMedia && !appState.mediaAssets.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Refreshing media…")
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
                if let account = appState.selectedAccount, !account.canReadMedia {
                    ContentUnavailableView {
                        Label("Media Unavailable", systemImage: "photo.badge.exclamationmark")
                    } description: {
                        Text("This site does not expose a media endpoint or your token lacks media/read scope.")
                    } actions: {
                        Button("Re-authorize") {
                            appState.reauthorizingAccount = account
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else if appState.mediaAssets.isEmpty && (!appState.hasLoadedMedia || appState.isLoadingMedia) {
                    ProgressView("Loading media…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filteredAssets.isEmpty && appState.hasLoadedMedia && !appState.isLoadingMedia {
                    ContentUnavailableView {
                        Label(
                            appState.mediaAssets.isEmpty ? "No Uploaded Media" : "No Matching Media",
                            systemImage: "photo.on.rectangle.angled"
                        )
                    } description: {
                        Text(
                            appState.mediaAssets.isEmpty
                                ? "Upload photos or videos here, or drop files directly onto this library."
                                : "Try switching the media filter back to All."
                        )
                    } actions: {
                        if !appState.mediaAssets.isEmpty {
                            Button("Show All") { filter = .all }
                                .buttonStyle(.bordered)
                        } else if appState.selectedAccount?.canUploadMedia == true {
                            Button("Upload from Photos") { isShowingPhotosPicker = true }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 16) {
                            if appState.isUploadingMedia {
                                ProgressView(value: appState.mediaUploadProgress) {
                                    Text("Uploading media… \(Int(appState.mediaUploadProgress * 100))%")
                                        .font(.caption)
                                }
                                .padding(.horizontal)
                            }

                            LazyVGrid(columns: columns, spacing: 12) {
                                ForEach(filteredAssets) { asset in
                                    tileContainer(for: asset)
                                        .contextMenu {
                                            assetContextMenu(for: asset)
                                        }
                                }
                            }
                            .padding(.horizontal)

                            if appState.mediaPaging?.hasMore == true {
                                Button {
                                    Task { await appState.loadMoreMedia() }
                                } label: {
                                    if appState.isLoadingMedia {
                                        ProgressView()
                                    } else {
                                        Text("Load More")
                                    }
                                }
                                .buttonStyle(.bordered)
                                .frame(minHeight: 44)
                                .padding(.bottom)
                            }
                        }
                        .padding(.vertical)
                    }
                    .refreshable {
                        await appState.refreshMedia()
                    }
                }
            }
        }
        .background(StudioTheme.canvas)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    .overlay {
                        Label("Drop photos or videos to upload", systemImage: "arrow.up.doc.fill")
                            .font(.headline)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .navigationTitle("Media Library")
        .navigationSubtitle(appState.selectedAccount?.siteLabel ?? "")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if appState.selectedAccount?.canUploadMedia == true {
                    #if os(iOS)
                    Menu {
                        Button {
                            isShowingPhotosPicker = true
                        } label: {
                            Label("Upload from Photos", systemImage: "photo.badge.plus")
                        }
                        Button {
                            isShowingFileImporter = true
                        } label: {
                            Label("Upload from Files", systemImage: "arrow.up.doc")
                        }
                    } label: {
                        Label("Upload Media", systemImage: "plus")
                    }
                    #else
                    Button {
                        isShowingPhotosPicker = true
                    } label: {
                        Label("Upload from Photos", systemImage: "photo.badge.plus")
                    }
                    .help("Upload photos or videos from your library")

                    Button {
                        isShowingFileImporter = true
                    } label: {
                        Label("Upload File", systemImage: "arrow.up.doc")
                    }
                    .help("Upload media files from Finder")
                    #endif
                }

                #if os(macOS)
                Button {
                    Task { await appState.refreshMedia() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Refresh media library (⌘R)")
                .disabled(appState.isLoadingMedia)
                #endif
            }
        }
        .photosPicker(
            isPresented: $isShowingPhotosPicker,
            selection: $selectedPickerItems,
            maxSelectionCount: 5,
            matching: appState.selectedAccount?.supportsVideo == true ? .any(of: [.images, .videos]) : .images,
            photoLibrary: .shared()
        )
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: appState.selectedAccount?.supportsVideo == true ? [.image, .movie] : [.image],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task { [siteID = appState.selectedSiteID] in await uploadFileURLs(urls, siteID: siteID) }
            case .failure(let error):
                appState.presentError(error)
            }
        }
        .onChange(of: selectedPickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task { [siteID = appState.selectedSiteID] in
                await uploadPickedItems(items, siteID: siteID)
                selectedPickerItems = []
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard appState.selectedAccount?.canUploadMedia == true else { return false }
            Task { [siteID = appState.selectedSiteID] in await uploadFileURLs(urls, siteID: siteID) }
            return !urls.isEmpty
        } isTargeted: { targeted in
            isDropTargeted = targeted && appState.selectedAccount?.canUploadMedia == true
        }
        .task(id: appState.session.id) {
            if appState.mediaAssets.isEmpty {
                await appState.refreshMedia()
            }
        }
    }

    @ViewBuilder
    private func tileContainer(for asset: MediaAsset) -> some View {
        let isSelected = appState.selectedMediaAsset?.id == asset.id
        let postCount = appState.associatedPosts(for: asset).count
        if isCompactWidth, let siteID = appState.selectedSiteID {
            NavigationLink {
                MediaDetailView(siteID: siteID, asset: asset, onOpenComposer: onOpenComposer)
            } label: {
                MediaTileView(asset: asset, isSelected: false, associatedPostCount: postCount)
            }
            .buttonStyle(.plain)
        } else {
            Button {
                appState.selectedMediaAsset = asset
            } label: {
                MediaTileView(asset: asset, isSelected: isSelected, associatedPostCount: postCount)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func assetContextMenu(for asset: MediaAsset) -> some View {
        Button {
            appState.copyToClipboard(asset.url.absoluteString, label: "Copied media URL")
        } label: {
            Label("Copy URL", systemImage: "link")
        }
        if let siteID = appState.selectedSiteID, appState.selectedAccount?.canCreate == true {
            Button {
                onOpenComposer(
                    .new(
                        siteID: siteID,
                        initialType: asset.isVideo ? .video : .photo,
                        initialMediaURL: asset.url,
                        initialMediaIsVideo: asset.isVideo
                    )
                )
            } label: {
                Label("New Post with Media", systemImage: "square.and.pencil")
            }
        }
    }

    private func uploadPickedItems(_ items: [PhotosPickerItem], siteID: SiteID?) async {
        guard let siteID else { return }
        var uploadedCount = 0
        for item in items {
            let isMovie = item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) })
            do {
                if isMovie {
                    if let video = try await item.loadTransferable(type: PickedVideoFile.self) {
                        defer { try? FileManager.default.removeItem(at: video.url) }
                        _ = try await appState.uploadVideoFile(siteID: siteID, at: video.url, refreshAfter: false)
                        uploadedCount += 1
                    }
                } else if let data = try await item.loadTransferable(type: Data.self) {
                    let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                    let shortID = UUID().uuidString.prefix(8).lowercased()
                    _ = try await appState.uploadImageData(
                        siteID: siteID,
                        data,
                        filename: "upload-\(shortID).\(ext)",
                        refreshAfter: false
                    )
                    uploadedCount += 1
                }
            } catch {
                guard appState.selectedSiteID == siteID else { return }
                appState.presentError(error)
            }
        }
        if uploadedCount > 0, appState.selectedSiteID == siteID {
            await appState.refreshMedia()
            appState.showInfoToast("Uploaded \(uploadedCount) file\(uploadedCount == 1 ? "" : "s")")
        }
    }

    private func uploadFileURLs(_ urls: [URL], siteID: SiteID?) async {
        guard let siteID else { return }
        var uploadedCount = 0
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let type = UTType(filenameExtension: url.pathExtension)
                if type?.conforms(to: .movie) == true {
                    _ = try await appState.uploadVideoFile(
                        siteID: siteID,
                        at: url,
                        filename: url.lastPathComponent,
                        refreshAfter: false
                    )
                    uploadedCount += 1
                } else {
                    try MediaTranscoder.validateInputImageFileSize(at: url)
                    let data = try Data(contentsOf: url)
                    _ = try await appState.uploadImageData(
                        siteID: siteID,
                        data,
                        filename: url.lastPathComponent,
                        refreshAfter: false
                    )
                    uploadedCount += 1
                }
            } catch {
                guard appState.selectedSiteID == siteID else { return }
                appState.presentError(error)
            }
        }
        if uploadedCount > 0, appState.selectedSiteID == siteID {
            await appState.refreshMedia()
            appState.showInfoToast("Uploaded \(uploadedCount) file\(uploadedCount == 1 ? "" : "s")")
        }
    }
}

private struct MediaTileView: View {
    let asset: MediaAsset
    let isSelected: Bool
    let associatedPostCount: Int

    private var accessibilityDescription: String {
        var parts: [String] = [asset.isVideo ? "Video" : "Photo", asset.name]
        if let duration = asset.formattedDuration {
            parts.append("duration \(duration)")
        }
        if let status = asset.status, status != .ready {
            parts.append(status.displayName)
        }
        if associatedPostCount > 0 {
            parts.append("used in \(associatedPostCount) post\(associatedPostCount == 1 ? "" : "s")")
        }
        if let location = asset.location, !location.displayName.isEmpty {
            parts.append(location.displayName)
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        StudioTheme.card
            .frame(maxWidth: .infinity)
            .frame(height: 136)
            .overlay {
                if let thumbURL = asset.thumbnailURL, AppState.isSafeWebURL(thumbURL) {
                    AsyncImage(url: thumbURL) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFill()
                        case .failure:
                            placeholder
                        case .empty:
                            ProgressView()
                                .controlSize(.small)
                        @unknown default:
                            placeholder
                        }
                    }
                } else {
                    placeholder
                }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                if asset.isVideo {
                    videoBadge
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if associatedPostCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "doc.text.fill")
                        Text("\(associatedPostCount)")
                    }
                    .font(.caption2.bold())
                    .fontDesign(.rounded)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.72), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(6)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, StudioTheme.accent)
                        .padding(6)
                        .accessibilityHidden(true)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSelected ? StudioTheme.accent : StudioTheme.border, lineWidth: isSelected ? 2.5 : 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityDescription)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
            .accessibilityHint("Inspect media details")
    }

    private var videoBadge: some View {
        let bgColor: Color = switch asset.status {
        case .failed: .red
        case .processing: .orange
        default: .black.opacity(0.78)
        }
        let icon: String = switch asset.status {
        case .failed: "exclamationmark.triangle.fill"
        case .processing: "gearshape.2.fill"
        default: "video.fill"
        }
        return HStack(spacing: 4) {
            Image(systemName: icon)
            if let duration = asset.formattedDuration {
                Text(duration)
            }
            if let status = asset.status, status != .ready {
                Text(status.displayName)
            }
        }
        .font(.caption2.bold())
        .lineLimit(1)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(bgColor, in: Capsule())
        .foregroundStyle(.white)
    }

    private var placeholder: some View {
        ZStack {
            Color.secondary.opacity(0.15)
            Image(systemName: asset.isVideo ? "film" : "photo")
                .foregroundStyle(.secondary)
        }
    }
}
