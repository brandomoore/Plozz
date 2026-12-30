import AniListService
import CoreModels
import Foundation
import LastFmService
import MALService
import MDBListService
import PublicMetaDBService
import SimklService
import TraktService
import WetrakrService

@MainActor
protocol TrackerWatchRemoving: TrackerHistorySyncReading {
    func canRemoveWatches(_ records: [TrackerHistoryObservation], for item: MediaItem) -> Bool
    func removeWatches(_ records: [TrackerHistoryObservation], for item: MediaItem,
                       validate: @escaping @MainActor @Sendable () throws -> Void) async throws
}

extension TraktService: TrackerWatchRemoving {
    func canRemoveWatches(_ records: [TrackerHistoryObservation], for item: MediaItem) -> Bool {
        TraktService.canRemoveWatches(records)
    }

    func removeWatches(_ records: [TrackerHistoryObservation], for item: MediaItem,
                       validate: @escaping @MainActor @Sendable () throws -> Void) async throws {
        try await removeWatches(records, validate: validate)
    }
}

extension WetrakrService: TrackerWatchRemoving {}
extension SimklService: TrackerWatchRemoving {}
extension PublicMetaDBService: TrackerWatchRemoving {}
extension MDBListService: TrackerWatchRemoving {}

@MainActor
package protocol TrackerPlaybackReceiving: TrackerHistorySyncReading {
    var playbackConnectionID: String? { get }
    func reportPlayback(_ delivery: TrackerPlaybackDelivery) async throws
}

extension PublicMetaDBService: TrackerPlaybackReceiving {}
extension MDBListService: TrackerPlaybackReceiving {
    package var playbackConnectionID: String? { historyActivationID }
}

/// Capture the grant before playback, not when the player eventually stops.
package struct TrackerPlaybackTargets: Sendable {
    let connections: [String: String]
    package var isEmpty: Bool { connections.isEmpty }

    @discardableResult
    package func enqueue(_ sample: TrackerPlaybackSample, scope: WatchMutationServerScope,
                         on reconciler: WatchStateReconciler) async -> Bool {
        await reconciler.enqueuePlaybackSample(sample, serverScope: scope,
                                               publicMetaDB: connections["publicmetadb"], mdbList: connections["mdblist"])
    }
}

/// A profile's service handles. Registration is independent of presentation:
/// music has no video history and PublicMetaDB lists are not a v1 destination.
@MainActor
package struct TrackerServices {
    package let trakt: TraktService
    package let simkl: SimklService
    package let wetrakr: WetrakrService
    package let mdbList: MDBListService
    package let publicMetaDB: PublicMetaDBService
    package let anilist: AniListService
    package let mal: MALService
    package let lastfm: LastFmService?

    package init(
        namespace: String?, music: Bool, trakt: TraktService? = nil, simkl: SimklService? = nil,
        wetrakr: WetrakrService? = nil, mdbList: MDBListService? = nil, publicMetaDB: PublicMetaDBService? = nil,
        anilist: AniListService? = nil, mal: MALService? = nil, lastfm: LastFmService? = nil
    ) {
        self.trakt = trakt ?? TraktServiceFactory.make(namespace: namespace)
        self.simkl = simkl ?? SimklServiceFactory.make(namespace: namespace)
        self.wetrakr = wetrakr ?? WetrakrServiceFactory.make(namespace: namespace)
        self.mdbList = mdbList ?? MDBListServiceFactory.make(namespace: namespace)
        self.publicMetaDB = publicMetaDB ?? PublicMetaDBService(namespace: namespace)
        self.anilist = anilist ?? AniListServiceFactory.make(namespace: namespace)
        self.mal = mal ?? MALServiceFactory.make(namespace: namespace)
        self.lastfm = music ? lastfm ?? LastFmServiceFactory.make(namespace: namespace) : nil
    }

    package var pages: [SettingsSearchPage] {
        SettingsSearchPage.trackerPages(weTrakr: wetrakr.isConfigured, music: lastfm != nil,
                                        mdbList: mdbList.supportsDeviceAuthorization)
    }

    package var historyReaders: [any TrackerHistorySyncReading] {
        [publicMetaDB, trakt, wetrakr, mdbList, simkl, anilist, mal]
    }

    private var playbackReceivers: [any TrackerPlaybackReceiving] {
        historyReaders.compactMap { $0 as? any TrackerPlaybackReceiving }
    }

    package func playbackTargets(namespace: String?) -> TrackerPlaybackTargets {
        var connections: [String: String] = [:]
        for receiver in playbackReceivers where receiver.historySyncNamespace == namespace {
            connections[receiver.historySyncTrackerID] = receiver.playbackConnectionID
        }
        return TrackerPlaybackTargets(connections: connections)
    }

    package func historyEdits(item: MediaItem, watched: Bool, at date: Date) -> [TrackerHistoryEdit] {
        var edits: [TrackerHistoryEdit] = []
        if let edit = mdbList.historyEdit(item: item, watched: watched, at: date) { edits.append(edit) }
        if watched, let edit = publicMetaDB.watchedEdit(item: item, at: date) { edits.append(edit) }
        return edits
    }

    func applyHistoryEdit(_ edit: TrackerHistoryEdit) async throws {
        guard let profileID = WatchMutationDeliveryAuthorization.current?.serverScope?.profileID else {
            throw WatchMutationServerScopeError.unavailable
        }
        switch edit.trackerID {
        case mdbList.historySyncTrackerID where (mdbList.historySyncNamespace ?? ProfileStore.defaultProfileID) == profileID:
            try await mdbList.applyHistoryEdit(edit)
        case publicMetaDB.historySyncTrackerID where (publicMetaDB.historySyncNamespace ?? ProfileStore.defaultProfileID) == profileID:
            try await publicMetaDB.applyHistoryEdit(edit, profileID: profileID)
        default:
            throw TrackerPlaybackDeliveryError.connectionChanged
        }
    }

    func reportPlayback(_ delivery: TrackerPlaybackDelivery) async throws {
        guard let receiver = playbackReceivers.first(where: { $0.historySyncTrackerID == delivery.trackerID }),
              (receiver.historySyncNamespace ?? ProfileStore.defaultProfileID) == delivery.serverScope.profileID,
              receiver.playbackConnectionID == delivery.connectionID else { throw TrackerPlaybackDeliveryError.connectionChanged }
        try await receiver.reportPlayback(delivery)
    }

    package var destinations: [any WatchlistDestination] {
        let peers: [(any WatchlistDestination)?] = [
            trakt.watchlistDestination, simkl.watchlistDestination, wetrakr.watchlistDestination,
            mdbList.permitsTracking() ? mdbList.watchlistDestination : nil,
            anilist.watchlistDestination, mal.watchlistDestination
        ]
        return peers.compactMap { $0 }
    }

    package func bindHistoryExports(
        store: DurableLocalStateStore, source: @escaping @MainActor () throws -> TrackerServerHistorySource
    ) {
        publicMetaDB.makeHistoryExportSource = source
        mdbList.makeHistoryExport = { [weak mdbList] in
            guard let mdbList else { throw TrackerHistoryError.scopeChanged }
            return try mdbList.makeHistoryExportSession(source: source(), store: store)
        }
        trakt.makeHistoryExport = { [weak trakt] in
            guard let trakt else { throw TrackerHistoryError.scopeChanged }
            return try trakt.makeHistoryExportSession(source: source(), store: store)
        }
        simkl.makeHistoryExport = { [weak simkl] in
            guard let simkl else { throw TrackerHistoryError.scopeChanged }
            return try simkl.makeHistoryExportSession(source: source(), store: store)
        }
        wetrakr.makeHistoryExport = { [weak wetrakr] in
            guard let wetrakr else { throw TrackerHistoryError.scopeChanged }
            return try wetrakr.makeHistoryExportSession(source: source(), store: store)
        }
        anilist.makeHistoryExport = { [weak anilist] in
            guard let anilist else { throw TrackerHistoryError.scopeChanged }
            return try anilist.makeHistoryExportSession(source: source(), store: store)
        }
        mal.makeHistoryExport = { [weak mal] in
            guard let mal else { throw TrackerHistoryError.scopeChanged }
            return try mal.makeHistoryExportSession(source: source(), store: store)
        }
    }

    /// Mobile and TV reuse their services. Never let an older switch advance
    /// another service after the viewer changed during a network suspension.
    package func selectProfile(namespace: String?, isCurrent: () -> Bool,
                               afterVideoAccounts: () async -> Void = {}) async -> Bool {
        guard isCurrent() else { return false }
        publicMetaDB.selectProfile(namespace: namespace)
        await trakt.setActiveProfile(namespace: namespace)
        guard isCurrent() else { return false }
        await simkl.setActiveProfile(namespace: namespace)
        guard isCurrent() else { return false }
        await wetrakr.setActiveProfile(namespace: namespace)
        guard isCurrent() else { return false }
        await mdbList.setActiveProfile(namespace: namespace)
        guard isCurrent() else { return false }
        await publicMetaDB.refreshStatus()
        guard isCurrent() else { return false }
        await afterVideoAccounts()
        guard isCurrent() else { return false }
        await anilist.setActiveProfile(namespace: namespace)
        guard isCurrent() else { return false }
        await mal.setActiveProfile(namespace: namespace)
        guard isCurrent() else { return false }
        await lastfm?.setActiveProfile(namespace: namespace)
        return isCurrent()
    }

    package func refreshAccount(_ page: SettingsSearchPage) async {
        // The key-entry form owns verification while open.
        if page != .publicMetaDB { await refresh(page) }
    }

    package func refresh(_ page: SettingsSearchPage) async {
        switch page {
        case .trakt: await trakt.refreshStatus()
        case .wetrakr: await wetrakr.refreshStatus()
        case .mdbList: await mdbList.refreshStatus()
        case .simkl:
            if case .connecting = simkl.phase { return }
            await simkl.refreshStatus()
        case .anilist:
            if case .awaitingToken = anilist.phase { return }
            await anilist.refreshStatus()
        case .myanimelist:
            if case .awaitingAuthorizationCode = mal.phase { return }
            await mal.refreshStatus()
        case .lastfm:
            if case .connecting = lastfm?.phase { return }
            await lastfm?.refreshStatus()
        case .publicMetaDB:
            if publicMetaDB.phase != .connecting { await publicMetaDB.refreshStatus() }
        default: break
        }
    }

    package func cancelPairing() {
        trakt.cancelConnect()
        simkl.cancelConnect()
        wetrakr.cancelConnect()
        mdbList.cancelConnect()
        anilist.cancelConnect()
        mal.cancelConnect()
        lastfm?.cancelConnect()
        publicMetaDB.selectProfile(namespace: publicMetaDB.profileNamespace)
    }
}
