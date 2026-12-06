#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import FeatureHomeCore
import SwiftUI

extension EnvironmentValues {
    @Entry var plozziOSMediaLinkIsCurrent: @MainActor () -> Bool = { true }
    @Entry var plozziOSInitialSeasonRequest: MediaItemSourceIdentity?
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

    @MainActor mutating func take(in context: Context) -> PlozziOSMediaLinkRequest? {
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

@MainActor @Observable
final class PlozziOSMediaLinkRequest: Identifiable {
    struct Scope: Equatable {
        let authorization: String
        let identity: String
        let hiddenLibraries: Set<String>
    }

    let id = UUID()
    let link: MediaDeepLink
    let scope: Scope
    var resolvedItem: MediaItem?

    init(link: MediaDeepLink, scope: Scope) {
        self.link = link
        self.scope = scope
    }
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
    @State private var playback: PlozziOSPlaybackRequest?
    @State private var resumeRequest: PlozziOSPlaybackRequest?
    @State private var externalOpening = ExternalMediaOpening()
    @State private var trailerOpening = YouTubeTrailerOpening()
    @State private var failed = false
    @State private var requestFailure: LocalizedStringResource?

    var body: some View {
        NavigationStack {
            Group {
                if !isCurrent() {
                    Color.clear
                } else if let requestFailure {
                    ContentUnavailableView("Requests Unavailable", systemImage: "plus.circle",
                                           description: Text(requestFailure))
                } else if failed {
                    ContentUnavailableView("Title unavailable", systemImage: "film")
                } else if let detail = request.resolvedItem, let provider = account(for: detail)?.provider {
                    PlozziOSItemDetailView(
                        appModel: appModel, provider: provider, item: detail,
                        originSourceAccountID: detail.sourceAccountID,
                        presentsEpisodeAsSubject: detail.kind == .episode,
                        linkedItem: detail
                    )
                    .environment(\.plozziOSInitialSeasonRequest, initialSeasonRequest(for: detail))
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
                                    if let kind = item.kind.mediaLinkChoiceLabel { Text(kind) }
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
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
        }
        .task(id: selection) { await resolve(selection: selection) }
        .externalMediaOpeningFailures(externalOpening)
        .youTubeTrailerOpeningFailures(trailerOpening)
        .resumePrompt(request: $resumeRequest, mediaItem: { $0.item }) { request, position in
            guard isCurrent() else { return }
            var request = request
            request.startPosition = position
            resumeRequest = nil
            playback = request
        }
        .plozziOSPlayerCover(item: $playback, orientation: appModel.settings.playback.settings.orientation, onDismiss: {
            guard isCurrent(), request.link.videoAction == .play || request.link.videoAction == .trailer else { return }
            dismiss()
        }) { request, orientation in
            if isCurrent(), let provider = account(for: request.item)?.provider {
                PlozziOSPlayerView(request: request, provider: provider, orientation: orientation)
            }
        }
        .environment(\.plozziOSMediaLinkIsCurrent, isCurrent)
    }

    private func account(for item: MediaItem) -> ResolvedAccount? {
        appModel.accountsProviders.resolvedActiveAccounts.first { $0.account.id == item.sourceAccountID }
    }

    private func initialSeasonRequest(for item: MediaItem) -> MediaItemSourceIdentity? {
        guard request.link.videoAction == .reviewMissingSeasons,
              item.kind == .series, let account = item.sourceAccountID else { return nil }
        return .init(accountID: account, itemID: item.id)
    }

    private func resolve(selection: MediaItemSourceIdentity?) async {
        // A full-screen player hides this view. Its task runs again on return,
        // but only a new request or an explicit choice may resolve another title.
        guard isCurrent(), request.resolvedItem == nil, choices.isEmpty, !failed, requestFailure == nil else { return }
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
            guard let match = matches.first(where: { selection?.matches($0) ?? true }),
                  let owner = account(for: match) else { failed = true; return }
            let item = match.pinningMediaLinkSource(owner.account.id)
            if request.link.play || request.link.videoAction == .trailer {
                let target: MediaItem
                if request.link.videoAction == .trailer {
                    target = try await VideoIntentAction.trailer(
                        for: item, provider: owner.provider, scope: libraries,
                        policy: { appModel.settings.heroBackground.settings.trailerSources }, isCurrent: isCurrent
                    )
                } else {
                    target = try await HeroPlayTargetResolver.linkedPlaybackTarget(
                        for: item, provider: owner.provider, scope: libraries
                    )
                }
                guard !Task.isCancelled, isCurrent() else { return }
                request.resolvedItem = item
                if target.isYouTubeTrailer {
                    await trailerOpening.open(target)
                    guard !Task.isCancelled, isCurrent() else { return }
                } else if target.opensExternalSource {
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
                return
            } else if request.link.videoAction == .addToWatchlist || request.link.videoAction == .removeFromWatchlist {
                try VideoIntentAction.setWatchlist(request.link.videoAction == .addToWatchlist, item: item,
                                                  handler: appModel.mediaItemActionHandler)
            }
            if request.link.videoAction == .reviewMissingSeasons {
                guard item.kind == .series, !appModel.profiles.activeProfile.isKids else { throw AppError.accessRestricted }
                guard appModel.seerService.isConfigured else {
                    requestFailure = "Connect Seerr in Settings to request titles."
                    return
                }
                guard item.requestTMDbID != nil else {
                    requestFailure = "This title has no matching TMDb ID."
                    return
                }
            }
            request.resolvedItem = item
        } catch {
            if !Task.isCancelled, isCurrent() { failed = true }
        }
    }
}
#endif
