import AniListService
import CoreModels
import MALService
import MDBListService
import SimklService
import WetrakrService
import TraktService

package struct VideoTrackerDelivery: TraktScrobbling {
    let trakt: any TraktScrobbling
    let simkl: any SimklScrobbling
    let wetrakr: WetrakrScrobbler
    let anilist: any AniListScrobbling
    let mal: any MALScrobbling
    let mdbList: MDBListScrobbler?
    let mdbListAdmission: String?

    @MainActor
    package init(namespace: String?, trakt: TraktService? = nil, wetrakr: WetrakrService? = nil, mdbList: MDBListService? = nil) {
        self.trakt = trakt?.playbackScrobbler() ?? TraktServiceFactory.make(namespace: namespace).scrobbler
        self.simkl = SimklServiceFactory.make(namespace: namespace).scrobbler
        self.wetrakr = (wetrakr ?? WetrakrServiceFactory.make(namespace: namespace)).playbackScrobbler()
        self.anilist = AniListServiceFactory.make(namespace: namespace).scrobbler
        self.mal = MALServiceFactory.make(namespace: namespace).scrobbler
        self.mdbList = mdbList?.playbackScrobbler()
        mdbListAdmission = mdbList?.historyActivationID
    }

    /// A viewer-owned registry never changes namespace. Reuse its exact grants,
    /// including injected stores, rather than reopening a second set of credentials.
    @MainActor
    package init(services: TrackerServices) {
        trakt = services.trakt.playbackScrobbler()
        simkl = services.simkl.scrobbler
        wetrakr = services.wetrakr.playbackScrobbler()
        anilist = services.anilist.scrobbler
        mal = services.mal.scrobbler
        mdbList = services.mdbList.playbackScrobbler()
        mdbListAdmission = services.mdbList.historyActivationID
    }

    package var admissions: [String: String] {
        var values = TrackerPlaybackAdmissions.capture(trakt: trakt, simkl: simkl, wetrakr: wetrakr, anilist: anilist, mal: mal)
        values["mdblist"] = mdbListAdmission
        return values
    }

    package func endLiveWatch(item: MediaItem, progress: Double) async {
        await wetrakr.scrobble(item: item, progress: progress, event: .stop)
    }

    package func scrobble(
        item: MediaItem,
        progress: Double,
        event: PlaybackEvent
    ) async {
        guard !OfflineMode.shared.isEnabled else { return }
        async let traktResult: Void = trakt.scrobble(
            item: item,
            progress: progress,
            event: event
        )
        async let simklResult: Void = simkl.scrobble(
            item: item,
            progress: progress,
            event: event
        )
        async let anilistResult: Void = anilist.scrobble(
            item: item,
            progress: progress,
            event: event
        )
        async let malResult: Void = mal.scrobble(
            item: item,
            progress: progress,
            event: event
        )
        async let wetrakrResult: Void = wetrakr.scrobble(item: item, progress: progress, event: event)
        async let mdbListResult: Void? = mdbList?.scrobble(item: item, progress: progress, event: event)
        _ = await (traktResult, simklResult, anilistResult, malResult, wetrakrResult, mdbListResult)
    }
}

extension AppShellWatchMutationApplier {
    package init(
        trackers: VideoTrackerDelivery, services: TrackerServices,
        index: IdentityIndexSnapshotStore,
        isActive: @escaping @Sendable () async -> Bool,
        validateServerScope: @escaping @Sendable (WatchMutationServerScope) async throws -> Void,
        resolveProvider: @escaping @Sendable (String) async -> (any MediaProvider)?,
        allAccountIDs: @escaping @Sendable () async -> [String]
    ) {
        self.init(
            isActive: isActive, validateServerScope: validateServerScope, resolveProvider: resolveProvider,
            applyTrakt: { intent in
                try await trackers.trakt.scrobbleResult(item: intent.makeScrobbleItem(), progress: intent.progress, event: intent.playbackEvent)
            },
            applySimkl: { intent in
                try await trackers.simkl.scrobbleResult(item: intent.makeScrobbleItem(), progress: intent.progress, event: .stop)
            },
            applyAniList: { intent in
                let item = await AnimeEpisodeMappingStore.shared.listItem(intent.makeScrobbleItem(), for: .seriesAniList)
                try await trackers.anilist.scrobbleResult(item: item, progress: intent.progress, event: .stop)
            },
            applyMAL: { intent in
                let item = await AnimeEpisodeMappingStore.shared.listItem(intent.makeScrobbleItem(), for: .seriesMal)
                try await trackers.mal.scrobbleResult(item: item, progress: intent.progress, event: .stop)
            },
            trackerPlaybackAdmissions: { trackers.admissions },
            wetrakrAccountIdentity: { trackers.wetrakr.accountIdentity },
            applyWetrakr: { intent, capturedAt, key, identity in
                try await trackers.wetrakr.recordWatch(item: intent.makeScrobbleItem(), capturedAt: capturedAt,
                                                        idempotencyKey: key, expectedAccountIdentity: identity)
            },
            applyTrackerPlayback: { try await services.reportPlayback($0) },
            applyTrackerEdit: { try await services.applyHistoryEdit($0) },
            allAccountIDs: allAccountIDs,
            indexedSeriesSources: { index.current.sources(for: $0).filter { $0.kind == .series } },
            indexedSources: { index.current.sources(forIdentities: $0, kind: $1, anchorTitle: $2,
                                                     anchorYear: $3, rejectedSourceIDs: $4) },
            indexedAccountIDs: { index.current.indexedAccountIDs }
        )
    }
}
