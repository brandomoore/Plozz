#if os(iOS)
import AppRuntime
import AVFoundation
import CoreModels
import FeaturePlayback
import Observation

/// One owner per connected template scene. The scene stops it on disconnect, loss of video
/// capability, or an authorization change. It never mounts a video surface: CarPlay chooses
/// whether to present the AVPlayer registered by the shared Now Playing session.
@MainActor
final class PlozziOSCarPlayVideoPlayback {
    private var generation = UUID()
    private var operation: Task<Void, Never>?
    private var drain: Task<Void, Never>?
    private var player: PlayerViewModel?
    private var live: PlozziOSCarPlayVideoLivePlayer?
    private var selectionProcessed: (() -> Void)?

    private func completeSelection() {
        let completion = selectionProcessed
        selectionProcessed = nil
        completion?()
    }

    func updateVideoAvailabilityPolicy() {
        live?.applyBandwidthPolicy()
    }

    func stop() {
        generation = UUID()
        completeSelection()
        operation?.cancel()
        operation = nil
        let outgoing = player
        let channel = live
        player = nil
        live = nil
        guard outgoing != nil || channel != nil else { return }
        outgoing?.setPaused(true)
        channel?.stop()
        let previous = drain
        drain = Task {
            await previous?.value
            await outgoing?.stop()
            await channel?.drain()
        }
    }

    func play(_ selection: MediaItem, app: PlozziOSAppModel, downloadOnly: Bool,
              processed: @escaping () -> Void,
              isCurrent: @escaping @MainActor @Sendable () -> Bool, failure: @escaping @MainActor () -> Void) {
        guard isCurrent(), let accountID = selection.sourceAccountID,
              let owner = app.accountsProviders.homeAccounts.first(where: { $0.account.id == accountID })
        else { processed(); return }
        let scope = LibraryMatchScope(accountIDs: [accountID], disabledKeys: app.settings.homeVisibility.visibility.disabledKeys)
        guard [.movie, .episode, .video].contains(selection.kind), selection.locallyValidatedPlayableSource,
              !selection.opensExternalSource, !selection.isYouTubeTrailer,
              scope.allows(accountID: accountID, libraryID: selection.libraryID) else { processed(); failure(); return }

        stop()
        selectionProcessed = processed
        let handoff = HomeViewPlaybackHandoff.request()
        let id = generation
        let previous = drain
        let session = app.makePlaybackSession()
        let authorized: @MainActor @Sendable () -> Bool = { [weak self, weak app] in
            self?.generation == id && isCurrent() && app?.isCurrentPlaybackSession(session) == true
        }
        operation = Task { [weak self] in
            defer { if self?.generation == id { self?.completeSelection() } }
            await previous?.value
            await handoff.waitForCleanup()
            guard let self, !Task.isCancelled, authorized() else { return }
            // A download must never silently become a network stream if its local file disappears.
            let provider: any MediaProvider
            if downloadOnly {
                guard let local = app.downloads.offlineProvider(account: owner.account, libraries: [], authorize: {
                    if !(await authorized()) { throw AppError.unauthorized }
                }) else { failure(); return }
                provider = local
            } else {
                provider = owner.provider
            }
            var item = selection.pinningMediaLinkSource(accountID)
            // A merged result can carry other accounts' editions. The visible row grants
            // access to this physical item, not an unrestricted cross-account fallback.
            item.versions = item.versions.filter {
                $0.sourceAccountID.map { $0 == accountID } != false && $0.sourceItemID.map { $0 == item.id } != false
            }
            item = PlozziOSPlaybackRequest(item: item, startPosition: selection.resumePosition ?? 0,
                                          versionPreferences: app.versionPreferences).item
            guard item.id == selection.id, item.sourceAccountID == accountID else { failure(); return }
            var options: StreamingPlaybackOptions?
            if provider is any StreamingQualityProviding {
                var connection = PlozziOSStreamingNetwork.updates().makeAsyncIterator()
                let network = await connection.next()
                guard authorized(), !Task.isCancelled, let network else { return }
                options = app.settings.playback.settings.streaming.options(
                    for: .resolve(network: network, locality: provider.connectionLocality, previousConnection: nil))
                options?.usesSystemVideoPresentation = true
            }
            guard authorized(), !Task.isCancelled else { return }
            let player = app.makeVideoPlayer(item: item, provider: provider, session: session,
                                            startPosition: item.resumePosition ?? 0, streamingOptions: options, dismissOnEnd: true,
                                            systemVideoAdmission: { resolved in
                guard authorized(), resolved.id == selection.id, resolved.kind == selection.kind,
                      resolved.sourceAccountID.map({ $0 == accountID }) != false,
                      resolved.libraryID.map({ selection.libraryID == nil || $0 == selection.libraryID }) != false,
                      resolved.locallyValidatedPlayableSource, !resolved.opensExternalSource, !resolved.isYouTubeTrailer else { return false }
                return scope.allows(accountID: accountID, libraryID: resolved.libraryID ?? selection.libraryID)
            })
            self.player = player
            await player.load()
            guard self.generation == id, !Task.isCancelled else { return }
            guard authorized() else { self.stop(); return }
            // load() may return while a compatibility retry is replacing the AVPlayer.
            // PlayerViewModel checks systemVideoAdmission before publishing .ready.
            self.monitor(player, id: id, isCurrent: authorized, failure: failure)
        }
    }

    private func monitor(_ player: PlayerViewModel, id: UUID,
                         isCurrent: @escaping @MainActor () -> Bool, failure: @escaping @MainActor () -> Void) {
        guard generation == id else { return }
        withObservationTracking {
            guard isCurrent() else { stop(); return }
            if case .failed = player.phase {
                stop()
                failure()
            } else if player.shouldDismiss {
                stop()
            }
        } onChange: { [weak self, weak player] in
            Task { @MainActor in
                guard let self, let player else { return }
                self.monitor(player, id: id, isCurrent: isCurrent, failure: failure)
            }
        }
    }

    func playLive(_ channel: PlozziOSCarPlayVideoLivePlayer, processed: @escaping () -> Void,
                  failure: @escaping @MainActor (LocalizedStringResource) -> Void) {
        stop()
        selectionProcessed = processed
        let handoff = HomeViewPlaybackHandoff.request()
        let id = generation
        let previous = drain
        live = channel
        channel.announceSelection { [weak self, weak channel] failed in
            guard let self, let channel, self.generation == id else { return }
            self.stop()
            if failed { failure(channel.failureMessage) }
        }
        guard generation == id else { return }
        operation = Task { [weak self] in
            await previous?.value
            await handoff.waitForCleanup()
            guard let self, self.generation == id, !Task.isCancelled else { return }
            await channel.start { [weak self] in
                guard let self, self.generation == id, self.selectionProcessed != nil else { return }
                HandoffDiagnostics.emit("homeview LIVE_TV selectionHandedToSystem")
                self.completeSelection()
            }
        }
    }
}
#endif
