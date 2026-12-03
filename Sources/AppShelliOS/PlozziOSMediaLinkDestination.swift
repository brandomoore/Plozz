#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import FeatureHomeCore
import SwiftUI

extension EnvironmentValues {
    @Entry var plozziOSMediaLinkIsCurrent: @MainActor () -> Bool = { true }
}

enum PlozziOSDetailLink {
    static func url(
        root: MediaItem, target: MediaItem, source: MediaSourceRef?,
        versions: [MediaVersion], explicitVersionID: String?,
        sourceID: (String) -> String?
    ) -> URL? {
        guard root.locallyValidatedPlayableSource, [.movie, .series, .video, .episode].contains(root.kind) else { return nil }
        func url(owner: String, itemID: String, version: String? = nil) -> URL? {
            guard let stableOwner = sourceID(owner) else { return nil }
            return MediaDeepLink.itemURL(accountID: stableOwner, itemID: itemID, versionID: version)
        }
        if let id = explicitVersionID {
            let version = versions.first { $0.id == id } ?? versions.first {
                $0.playbackMediaSourceID == id &&
                    ($0.sourceAccountID == nil || $0.sourceAccountID == target.sourceAccountID) &&
                    ($0.sourceItemID == nil || $0.sourceItemID == target.id)
            }
            guard let version, let owner = version.sourceAccountID ?? target.sourceAccountID else { return nil }
            return url(owner: owner, itemID: version.sourceItemID ?? target.id, version: version.playbackMediaSourceID)
        }
        // A series hero's Play action can front an episode. With no explicit
        // file choice, copy the detail subject, not that suggested next episode.
        if let source, source.kind == root.kind || (source.kind == nil && root.kind == target.kind) {
            return url(owner: source.accountID, itemID: source.itemID)
        }
        guard let owner = root.sourceAccountID, source == nil || source?.accountID == owner else { return nil }
        return url(owner: owner, itemID: root.id)
    }
}

struct PlozziOSMediaLinkInbox {
    struct Context: Equatable {
        let viewer: String?
        let scope: PlozziOSMediaLinkRequest.Scope?
        let ready: Bool
    }

    private var pending: (link: MediaDeepLink, received: Context)?
    var hasPending: Bool { pending != nil }

    mutating func receive(_ link: MediaDeepLink, context: Context) {
        pending = (link, context)
    }

    mutating func take(in context: Context) -> PlozziOSMediaLinkRequest? {
        guard let pending else { return nil }
        if pending.received.viewer.map({ $0 != context.viewer }) == true ||
            pending.received.scope.map({ $0 != context.scope }) == true {
            self.pending = nil
            return nil
        }
        guard context.ready, let scope = context.scope else { return nil }
        self.pending = nil
        return .init(link: pending.link, scope: scope)
    }
}

struct PlozziOSMediaLinkRequest: Identifiable {
    struct Scope: Equatable {
        let authorization: String
        let identity: String
        let hiddenLibraries: Set<String>
    }

    let id = UUID()
    let link: MediaDeepLink
    let scope: Scope
}

/// Owns its navigation above the current tab, including Music and native More,
/// without resetting that tab's existing detail path when the link closes.
struct PlozziOSMediaLinkDestination: View {
    @Environment(\.dismiss) private var dismiss
    let appModel: PlozziOSAppModel
    let request: PlozziOSMediaLinkRequest
    let isCurrent: @MainActor () -> Bool
    @State private var choices: [MediaItem] = []
    @State private var selection: MediaItemSourceIdentity?
    @State private var detail: MediaItem?
    @State private var playback: PlozziOSPlaybackRequest?
    @State private var resumeRequest: PlozziOSPlaybackRequest?
    @State private var externalOpening = ExternalMediaOpening()
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if !isCurrent() {
                    Color.clear
                } else if failed {
                    ContentUnavailableView("Title unavailable", systemImage: "film")
                } else if let detail, let provider = account(for: detail)?.provider {
                    PlozziOSItemDetailView(
                        appModel: appModel, provider: provider, item: detail,
                        originSourceAccountID: detail.sourceAccountID,
                        presentsEpisodeAsSubject: detail.kind == .episode,
                        linkedItem: detail
                    )
                } else if !choices.isEmpty {
                    List(choices, id: \.stablePresentationID) { item in
                        Button {
                            guard isCurrent(), let owner = account(for: item) else { return }
                            choices = []
                            selection = .init(accountID: owner.account.id, itemID: item.id)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(verbatim: item.title)
                                HStack {
                                    if item.kind == .movie { Text("Movie") }
                                    if item.kind == .series { Text("Series") }
                                    if let year = item.productionYear { Text(verbatim: String(year)) }
                                    if let owner = account(for: item) { Text(verbatim: owner.account.server.name) }
                                }
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .navigationTitle("Choose a title")
                } else {
                    ProgressView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .task(id: selection) { await resolve(selection: selection) }
        .externalMediaOpeningFailures(externalOpening)
        .resumePrompt(request: $resumeRequest, mediaItem: { $0.item }) { request, position in
            guard isCurrent() else { return }
            var request = request
            request.startPosition = position
            playback = request
        }
        .plozziOSPlayerCover(item: $playback, orientation: appModel.settings.playback.settings.orientation) { request, orientation in
            if isCurrent(), let provider = account(for: request.item)?.provider {
                PlozziOSPlayerView(request: request, provider: provider, orientation: orientation)
            }
        }
        .environment(\.plozziOSMediaLinkIsCurrent, isCurrent)
    }

    private func account(for item: MediaItem) -> ResolvedAccount? {
        appModel.accountsProviders.resolvedActiveAccounts.first { $0.account.id == item.sourceAccountID }
    }

    private func resolve(selection: MediaItemSourceIdentity?) async {
        guard isCurrent() else { return }
        let accounts = appModel.accountsProviders.resolvedActiveAccounts
        let libraries = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: request.scope.hiddenLibraries)
        do {
            // Repeat lookup after a choice: the item or its authorization may
            // have disappeared while the list was on screen.
            let matches = try await appModel.identityIndex.resolveMediaLink(request.link, accounts: accounts, scope: libraries)
            guard !Task.isCancelled, isCurrent() else { return }
            if selection == nil, matches.count > 1 {
                choices = matches
                return
            }
            guard var item = matches.first(where: { selection?.matches($0) ?? true }),
                  let owner = account(for: item) else { failed = true; return }
            item.editionOpeningSource = .init(accountID: owner.account.id, itemID: item.id)
            item.explicitSourceSelection = true
            item.explicitVersionSelection = item.selectedVersionID != nil
            if request.link.play {
                let target = await HeroPlayTargetResolver.playbackTarget(for: item, provider: owner.provider)
                guard !Task.isCancelled, isCurrent() else { return }
                guard let target, libraries.allowsPlaybackTarget(target, for: item)
                else { failed = true; return }
                if target.opensExternalSource {
                    await externalOpening.open(target, provider: owner.provider, isAuthorized: isCurrent)
                    guard !Task.isCancelled, isCurrent() else { return }
                } else {
                    let request = PlozziOSPlaybackRequest(resolvedLinkItem: target)
                    let settings = appModel.settings.playback.settings
                    if target.effectiveDiscPlayback(default: settings.discPlayback) != .openMenu,
                       settings.shouldAskBeforeResuming(at: request.startPosition) {
                        resumeRequest = request
                    } else {
                        playback = request
                    }
                }
            }
            detail = item
        } catch {
            if !Task.isCancelled, isCurrent() { failed = true }
        }
    }
}
#endif
