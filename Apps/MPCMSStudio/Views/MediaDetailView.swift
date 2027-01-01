import MPCMSKit
import SwiftUI

struct MediaDetailView: View {
    @Environment(AppState.self) private var appState

    let siteID: SiteID
    let asset: MediaAsset
    let onOpenComposer: (ComposerRoute) -> Void

    private var knownAspectRatio: CGFloat? {
        guard let w = asset.width, let h = asset.height, w > 0, h > 0 else { return nil }
        return CGFloat(w) / CGFloat(h)
    }

    private var previewStageHeight: CGFloat {
        guard let ratio = knownAspectRatio else { return 420 }
        return min(520, max(280, (720 / ratio).rounded()))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                mediaPreview

                WrappingFlowLayout(horizontalSpacing: 10, verticalSpacing: 10) {
                    actionButtons
                }

                usedInPostsCard

                detailsCard

                if let exif = asset.exif,
                   exif.cameraDescription != nil || exif.lens != nil || exif.exposureSummary != nil
                {
                    exifCard(exif)
                }

                if let location = asset.location, !location.displayName.isEmpty {
                    locationCard(location)
                }

                if let rights = asset.rights,
                   rights.creator != nil || rights.copyrightNotice != nil || rights.licenseUrl != nil || rights.sourceUrl != nil
                {
                    rightsCard(rights)
                }
            }
            .padding(20)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(StudioTheme.canvas)
        .navigationTitle(asset.name)
        .navigationSubtitle(appState.accounts.account(for: siteID)?.siteLabel ?? "Site unavailable")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    @ViewBuilder
    private var actionButtons: some View {
        Button {
            appState.copyToClipboard(asset.url.absoluteString, label: "Copied media URL")
        } label: {
            Label("Copy URL", systemImage: "link")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .fixedSize(horizontal: true, vertical: false)

        if appState.accounts.account(for: siteID)?.canCreate == true {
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
                    .lineLimit(1)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 10))
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private var mediaPreview: some View {
        if asset.isVideo {
            if asset.status == .ready || asset.status == nil {
                ManagedVideoPlayer(url: asset.url, accessibilityLabelText: asset.name)
                    .frame(height: 360)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                VStack(spacing: 10) {
                    if let poster = asset.thumbnailURL, AppState.isSafeWebURL(poster) {
                        AsyncImage(url: poster) { phase in
                            switch phase {
                            case .success(let image):
                                image
                                    .resizable()
                                    .scaledToFit()
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                    .accessibilityLabel("Video poster for \(asset.name)")
                            case .empty:
                                ProgressView()
                            case .failure:
                                Image(systemName: "film")
                                    .foregroundStyle(.secondary)
                            @unknown default:
                                EmptyView()
                            }
                        }
                        .id(poster)
                        .frame(maxWidth: .infinity)
                        .frame(height: 220)
                    }
                    Label(
                        asset.status == .processing
                            ? "Video is converting on the server…"
                            : "Video conversion failed on the server.",
                        systemImage: asset.status == .processing ? "gearshape.2.fill" : "exclamationmark.triangle.fill"
                    )
                    .font(.callout)
                    .foregroundStyle(asset.status == .failed ? .red : .secondary)
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
            }
        } else if AppState.isSafeWebURL(asset.displayURL) {
            AsyncImage(url: asset.displayURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel(asset.name)
                case .failure:
                    Label("Could not load image", systemImage: "photo")
                        .foregroundStyle(.secondary)
                case .empty:
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Loading image…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                @unknown default:
                    EmptyView()
                }
            }
            .id(asset.displayURL)
            .frame(maxWidth: .infinity)
            .frame(height: previewStageHeight)
            .padding(10)
            .studioCard(cornerRadius: 16)
        }
    }

    private var usedInPostsCard: some View {
        let associatedPosts = appState.associatedPosts(for: asset)
        return VStack(alignment: .leading, spacing: 10) {
            Label(
                associatedPosts.isEmpty
                    ? "Used in Posts"
                    : "Used in Posts (\(associatedPosts.count))",
                systemImage: "doc.text"
            )
            .font(StudioTheme.friendlyHeadline)

            if associatedPosts.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Text("Not referenced in loaded posts.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer()
                        loadMorePostsButton
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Not referenced in loaded posts.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        loadMorePostsButton
                    }
                }
            } else {
                VStack(spacing: 8) {
                    ForEach(associatedPosts) { post in
                        Button {
                            appState.selectedSection = .posts
                            appState.selectedPost = post
                        } label: {
                            HStack(spacing: 10) {
                                PostTypeBadge(type: post.type)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(post.displayTitle)
                                        .font(.callout.weight(.medium))
                                        .fontDesign(.rounded)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(post.published.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .padding(10)
                            .background(StudioTheme.canvas, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(StudioTheme.border, lineWidth: 1)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .studioCard(cornerRadius: 14)
    }

    @ViewBuilder
    private var loadMorePostsButton: some View {
        if appState.postsPaging?.hasMore == true {
            Button("Load More Posts") {
                Task { await appState.loadMorePosts() }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: 10))
            .controlSize(.small)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(appState.isLoadingPosts)
        }
    }

    private var detailsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Asset Details")
                .font(StudioTheme.friendlyHeadline)
            LabeledContent("File", value: asset.name)
            LabeledContent("Type", value: asset.contentType)
            if let width = asset.width, let height = asset.height {
                LabeledContent("Dimensions", value: "\(width) × \(height)")
            }
            if let duration = asset.formattedDuration {
                LabeledContent("Duration", value: duration)
            }
            if let status = asset.status {
                LabeledContent("Video Status", value: status.displayName)
            }
            LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: Int64(asset.size), countStyle: .file))
            LabeledContent("Uploaded", value: asset.published.formatted(date: .abbreviated, time: .shortened))
            if !asset.variants.isEmpty {
                let tiers = asset.variants.keys.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
                LabeledContent(asset.isVideo ? "Poster Sizes" : "WebP Variants", value: tiers.map { "\($0)w" }.joined(separator: ", "))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .studioCard(cornerRadius: 14)
    }

    private func exifCard(_ exif: MediaExif) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Camera & EXIF", systemImage: "camera")
                .font(StudioTheme.friendlyHeadline)
            if let camera = exif.cameraDescription {
                LabeledContent("Camera", value: camera)
            }
            if let lens = exif.lens, !lens.isEmpty {
                LabeledContent("Lens", value: lens)
            }
            if let exposure = exif.exposureSummary {
                LabeledContent("Exposure", value: exposure)
            }
            if let captured = exif.capturedAt, !captured.isEmpty {
                LabeledContent("Captured", value: captured + (exif.tzOffset.map { " \($0)" } ?? ""))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .studioCard(cornerRadius: 14)
    }

    private func locationCard(_ location: MediaLocation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Location", systemImage: "mappin.and.ellipse")
                .font(StudioTheme.friendlyHeadline)
            Text(location.displayName)
                .font(.body)
            Link(location.attributionText, destination: MediaLocation.openStreetMapCopyrightURL)
                .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .studioCard(cornerRadius: 14)
    }

    private func rightsCard(_ rights: MediaRights) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Rights & Attribution", systemImage: "c.circle")
                .font(StudioTheme.friendlyHeadline)
            if let creator = rights.creator, !creator.isEmpty {
                LabeledContent("Creator", value: creator)
            }
            if let notice = rights.copyrightNotice, !notice.isEmpty {
                LabeledContent("Copyright", value: notice)
            }
            if let license = rights.licenseUrl, AppState.isSafeWebURL(license) {
                Link("License", destination: license)
                    .font(.callout)
            }
            if let source = rights.sourceUrl, AppState.isSafeWebURL(source) {
                Link("Source", destination: source)
                    .font(.callout)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .studioCard(cornerRadius: 14)
    }
}
