#if os(macOS)
import CoreModels
import CoreNetworking
import EnginePlozzigenMac
import FeatureLiveTVCore
import Foundation
import Observation

/// The shared coordinator owns tuning. Keep one native renderer for each committed stream,
/// including the original single-channel player before and after Multiview.
@MainActor @Observable
final class MacLivePlayback {
    let catalog: MacLiveCatalog
    let coordinator: LiveTVMultiviewCoordinator
    private weak var session: MacSession?
    private(set) var players: [UUID: MacPlayer] = [:]

    init(session: MacSession, catalog: MacLiveCatalog) {
        self.session = session
        self.catalog = catalog
        coordinator = LiveTVMultiviewCoordinator(
            primary: catalog.makePreparation(), makePreparation: catalog.makePreparation,
            reference: catalog.reference,
            authorizes: { [weak session] channel, reference in
                guard let session, session.library?.liveCatalog === catalog, !session.switchingProfile,
                      !session.offlineMode else { return false }
                return catalog.authorizes(channel, reference: reference)
            }, recordWatched: { id in
                if let route = catalog.route(for: id) { catalog.watched(route) }
            })
    }

    func open(_ route: HomeLiveTVRoute) async throws -> MacPlaybackRequest {
        guard let preparation = coordinator.audiblePane?.preparation,
              let channel = catalog.model.channel(id: route.channelID),
              let reference = catalog.reference(for: channel.id) else { throw AppError.accessRestricted }
        let accepted = await preparation.prepare(channel, serverReference: reference, isAuthorized: { [weak session, catalog] in
            guard let session, session.library?.liveCatalog === catalog, !session.switchingProfile,
                  !session.offlineMode, catalog.route(for: channel.id) == route else { return false }
            return catalog.authorizes(channel, reference: reference)
        }, accept: { !Task.isCancelled })
        guard accepted, let lease = preparation.rendererLease else {
            try Task.checkCancellation()
            throw preparation.failure ?? .preparationFailed
        }
        return .live(lease)
    }

    func attachPrimary(_ player: MacPlayer) {
        guard let pane = coordinator.audiblePane, let stream = pane.preparation.current else { return }
        attach(player, pane: pane, stream: stream)
    }

    private func attach(_ player: MacPlayer, pane: LiveTVMultiviewPane, stream: LiveTVPreparedStream) {
        players[stream.id] = player
        player.onLivePresentation { [weak self, weak pane, id = stream.id] in
            guard let self, let pane, session?.livePlayback === self,
                  let current = pane.preparation.current, current.id == id else { return }
            if coordinator.isEnabled {
                coordinator.confirmWatching(pane.id, preparedID: id)
            } else if let route = catalog.route(for: current.channel.id) {
                catalog.watched(route)
            }
        }
    }

    func choose(_ route: HomeLiveTVRoute, replacing id: UUID?) {
        guard let session, session.livePlayback === self, !session.switchingProfile, !session.offlineMode,
              coordinator.isEnabled, let channel = catalog.model.channel(id: route.channelID),
              (try? catalog.resolve(route)) != nil else {
            session?.failure = AppError.accessRestricted.userMessage
            return
        }
        if let id { coordinator.replace(id, with: channel) }
        else { coordinator.add(channel) }
        coordinator.finishEditingLayout()
    }

    func restore(_ favorite: LiveTVMultiviewFavorite) async {
        guard let session, session.livePlayback === self, let root = session.library,
              coordinator.panes.count == 1, coordinator.isEnabled, catalog.model.favoriteMultiviews.contains(favorite),
              !session.switchingProfile, !Task.isCancelled else { return }
        // Home only imports a bounded preview. A saved station can be outside that preview.
        for owner in root.liveTVAccounts {
            if favorite.channelIDs.allSatisfy({ catalog.model.channel(id: $0) != nil }) { break }
            guard !Task.isCancelled, session.livePlayback === self, !session.switchingProfile else { return }
            let identity = owner.liveAuthorizationID
            do {
                let discovery = try await owner.guideDiscovery(refresh: false)
                try Task.checkCancellation()
                let channels = try await discovery.lineup(from: owner.liveTVProvider())
                guard session.livePlayback === self, !session.switchingProfile, owner.liveAuthorizationID == identity,
                      !Task.isCancelled else { return }
                _ = try await catalog.guide(channels, for: owner, supportsGuide: discovery.availability.supportsGuide)
            } catch {
                guard !Task.isCancelled else { return }
                PlozzLog.playback.error("Couldn’t load a saved Multiview lineup.")
            }
        }
        guard !Task.isCancelled, session.livePlayback === self, !session.switchingProfile,
              coordinator.panes.count == 1, coordinator.isEnabled,
              catalog.model.favoriteMultiviews.contains(favorite) else { return }
        _ = coordinator.exit()
        coordinator.restore(favorite, from: catalog.model.unhiddenCatalogChannels)
    }

    func synchronize() {
        guard let session, session.livePlayback === self else { return }
        coordinator.validateAuthorization()
        let currentIDs = Set(coordinator.panes.compactMap { $0.preparation.current?.id })
        for id in players.keys where !currentIDs.contains(id) {
            players.removeValue(forKey: id)?.stop()
        }
        for pane in coordinator.panes {
            guard let stream = pane.preparation.current, players[stream.id] == nil else { continue }
            do {
                guard let route = catalog.route(for: stream.channel.id),
                      let url = stream.resolvedURL, let lease = pane.preparation.rendererLease else {
                    throw AppError.accessRestricted
                }
                let (owner, _) = try catalog.resolve(route)
                let player = try MacPlayer(url: url, title: stream.channel.name, request: .live(lease),
                                           provider: owner.provider, settings: owner.playback.settings,
                                           subtitles: owner.subtitles)
                player.volume = 0
                player.liveBuffer = session.liveBuffer
                player.deviceDefaults = owner.viewer.defaults
                player.preferences = owner.playback
                attach(player, pane: pane, stream: stream)
            } catch {
                coordinator.playbackFailed(pane.id, preparedID: stream.id)
            }
        }
        // Restore selects the saved main picture before its preparation task starts.
        // Don't steal that selection for a side channel that already has a renderer.
        if let audible = coordinator.audiblePane, audible.preparation.current == nil,
           audible.requestedChannel == nil || audible.preparation.failure != nil,
           let next = coordinator.panes.first(where: { $0.preparation.current != nil }) {
            coordinator.selectAudio(next.id)
        }
        guard let stream = coordinator.audiblePane?.preparation.current, let player = players[stream.id],
              let owner = session.library?.source(stream.accountID) else { return }
        session.adoptLivePlayer(player, from: owner, in: self)
    }

    func exit() {
        guard let session, session.livePlayback === self else { return }
        coordinator.validateAuthorization()
        guard coordinator.exit()?.current != nil else { session.closePlayer(); return }
        synchronize()
        session.player?.reveal()
    }

    func stop() -> Task<Void, Never> {
        let reports = players.values.compactMap { $0.stop() }
        players.removeAll()
        coordinator.setActive(false)
        let cleanup = coordinator.pendingCleanup()
        return Task {
            for report in reports { await report.value }
            await cleanup.value
        }
    }
}
#endif
