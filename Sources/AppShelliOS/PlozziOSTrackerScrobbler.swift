#if os(iOS)
import AniListService
import CoreModels
import MALService
import MDBListService
import SimklService
import WetrakrService
import TraktService

struct PlozziOSTrackerScrobbler: TraktScrobbling {
    let trakt: any TraktScrobbling
    let simkl: any SimklScrobbling
    let wetrakr: WetrakrScrobbler
    let anilist: any AniListScrobbling
    let mal: any MALScrobbling
    var mdbList: MDBListScrobbler? = nil

    func scrobble(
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
#endif
