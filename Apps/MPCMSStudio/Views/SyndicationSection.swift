import Foundation
import MPCMSKit
import SwiftUI

struct SyndicationSection: View {
    @Environment(AppState.self) private var appState
    let siteID: SiteID
    let sessionID: UUID
    let post: MicropubPost

    @State private var results = SyndicationState()
    @State private var busy = false
    @State private var liveRetry: Syndication.Delivery?

    private var isCurrent: Bool {
        appState.session.id == sessionID && appState.selectedSiteID == siteID &&
            appState.selectedPost == post
    }

    var body: some View {
        let links = results.links(for: post)
        VStack(alignment: .leading, spacing: 8) {
            if results.sharing != nil || results.notice != nil || !links.isEmpty || busy {
                HStack {
                    Text("Syndicated To")
                        .font(.caption.bold())
                        .fontDesign(.rounded)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if busy {
                        ProgressView("Checking sharing status…").controlSize(.small)
                    } else if results.canRefresh {
                        Button("Refresh", systemImage: "arrow.clockwise") {
                            Task { await load() }
                        }
                        .accessibilityLabel("Refresh sharing status")
                        .controlSize(.small)
                    }
                }
            }
            if let notice = results.notice, !busy {
                Text(message(for: notice)).font(.callout).foregroundStyle(.secondary)
            }
            if let sharing = results.sharing {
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

    private func message(for notice: SyndicationState.Notice) -> String {
        switch notice {
        case .noResults: "No sharing results yet."
        case .retryUnconfirmed: "Couldn’t confirm the retry. Check the website and the latest network results."
        case .refreshFailed: "Couldn’t load sharing results. Refresh to check again."
        case .reauthorize: "Re-authorize this server in Settings → Servers to see sharing results."
        }
    }

    private func load(retrying retry: Syndication.Retry? = nil) async {
        guard !busy, isCurrent, siteID.uid != nil,
              let account = appState.selectedAccount, account.canReadSyndication else { return }
        busy = true
        defer { busy = false }
        do {
            guard let token = try appState.tokenStore.loadToken(forAccountID: account.id), !token.isEmpty else {
                throw DraftSyncError.missingAccessToken
            }
            if let retry {
                let attempt = try await appState.micropubClient.retrySyndication(
                    retry, account: account, token: token, postURL: post.url
                )
                guard isCurrent, !Task.isCancelled else { return }
                results.loaded(attempt.sharing, accepted: attempt.accepted)
            } else {
                let sharing = try await appState.micropubClient.fetchSyndication(
                    account: account, token: token, postURL: post.url
                )
                guard isCurrent, !Task.isCancelled else { return }
                results.loaded(sharing)
            }
        } catch {
            guard isCurrent, !Task.isCancelled else { return }
            results.failed(error)
        }
    }
}
