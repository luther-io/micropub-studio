import Foundation
import MPCMSKit
import SwiftUI

struct SyndicationSection: View {
    @Environment(AppState.self) private var appState
    let siteID: SiteID
    let sessionID: UUID
    let post: MicropubPost

    @State private var sharing: Syndication?
    @State private var busy = false
    @State private var message: String?
    @State private var liveRetry: Syndication.Delivery?

    private var isCurrent: Bool {
        appState.session.id == sessionID && appState.selectedSiteID == siteID &&
            appState.selectedPost?.url == post.url
    }

    var body: some View {
        let links = post.syndicationLinks(including: sharing)
        VStack(alignment: .leading, spacing: 8) {
            if sharing != nil || message != nil || !links.isEmpty || busy {
                HStack {
                    Text("Syndicated To")
                        .font(.caption.bold())
                        .fontDesign(.rounded)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if busy {
                        ProgressView("Checking sharing status…").controlSize(.small)
                    } else if sharing != nil || message != nil {
                        Button("Refresh", systemImage: "arrow.clockwise") {
                            Task { await load() }
                        }
                        .accessibilityLabel("Refresh sharing status")
                        .controlSize(.small)
                    }
                }
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            if let sharing {
                VStack(alignment: .leading, spacing: 10) {
                    if sharing.dryRun {
                        Label("Dry run · Preview only", systemImage: "eye")
                            .font(StudioTheme.friendlySubheadline)
                            .foregroundStyle(StudioTheme.accent)
                    }
                    Text(websiteLabel(sharing.website))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    ForEach(sharing.networks, id: \.network) { delivery in
                        Divider()
                        deliveryRow(delivery, dryRun: sharing.dryRun)
                    }
                }
                .padding(14)
                .studioCard()
            }
            if !links.isEmpty {
                WrappingFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(links, id: \.self) { url in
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
        }
        .task { await load() }
        .confirmationDialog(
            "Retry live sharing?",
            isPresented: Binding(get: { liveRetry != nil }, set: { if !$0 { liveRetry = nil } }),
            titleVisibility: .visible, presenting: liveRetry
        ) { delivery in
            Button("Retry on \(delivery.network)") {
                if let retry = delivery.retry { Task { await load(retrying: retry) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This may publish a live post on that network.")
        }
    }

    private func deliveryRow(_ delivery: Syndication.Delivery, dryRun: Bool) -> some View {
        let name = delivery.network == "TWITTER" ? "X" : delivery.network
        return HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: name).font(StudioTheme.friendlySubheadline)
                Text(delivery.status.rawValue.capitalized).font(.callout)
                if let error = delivery.error, !error.isEmpty {
                    Text(verbatim: error).font(.caption).foregroundStyle(.secondary)
                } else if delivery.status == .uncertain {
                    Text("Check the network before sharing again.").font(.caption)
                }
            }
            Spacer()
            if let retry = delivery.retry, appState.selectedAccount?.canUpdate == true {
                Button("Retry") {
                    if dryRun {
                        Task { await load(retrying: retry) }
                    } else {
                        liveRetry = delivery
                    }
                }
                .accessibilityLabel("Retry \(name)")
                .disabled(busy || !isCurrent)
            }
        }
    }

    private func websiteLabel(_ website: Syndication.Website) -> String {
        switch website {
        case .waiting: "Waiting for website"
        case .failed: "Website check failed"
        case .ready: "Website ready"
        case .skipped: "Website check skipped"
        }
    }

    private func load(retrying retry: Syndication.Retry? = nil) async {
        guard !busy, isCurrent, siteID.uid != nil,
              let account = appState.selectedAccount, account.canReadSyndication else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            guard let token = try appState.tokenStore.loadToken(forAccountID: account.id) else {
                throw DraftSyncError.missingAccessToken
            }
            let result: Syndication?
            if let retry {
                let attempt = try await appState.micropubClient.retrySyndication(
                    retry, account: account, token: token, postURL: post.url
                )
                guard isCurrent, !Task.isCancelled else { return }
                result = attempt.sharing
                if !attempt.accepted {
                    message = "Couldn’t confirm the retry. Check the website and the latest network results."
                }
            } else {
                result = try await appState.micropubClient.fetchSyndication(
                    account: account, token: token, postURL: post.url
                )
            }
            guard isCurrent, !Task.isCancelled else { return }
            sharing = result
        } catch {
            guard isCurrent, !Task.isCancelled else { return }
            sharing = nil
            message = "Couldn’t load sharing results. Refresh to check again."
        }
    }
}
