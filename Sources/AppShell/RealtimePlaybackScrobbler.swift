#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureHome
import FeatureMusic
import FeaturePlayback
import MediaTransportCore
import MetadataKit
import FeatureSearch
import FeatureSettings
import FeatureProfiles
import RatingsService
import TraktService
import SeerService
import SimklService
import WetrakrService
import MDBListService
import AniListService
import MALService
import LastFmService

struct RealtimePlaybackScrobbler: TraktScrobbling {
    let trakt: any TraktScrobbling
    let simkl: any SimklScrobbling
    let wetrakr: WetrakrScrobbler
    var mdbList: MDBListScrobbler? = nil

    func scrobble(item: MediaItem, progress: Double, event: PlaybackEvent) async {
        async let mdbListResult: Void? = mdbList?.scrobble(item: item, progress: progress, event: event)
        await trakt.scrobble(item: item, progress: progress, event: event)
        await simkl.scrobble(item: item, progress: progress, event: event)
        await wetrakr.scrobble(item: item, progress: progress, event: event)
        _ = await mdbListResult
    }
}
#endif
