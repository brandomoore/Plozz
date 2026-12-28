#if canImport(SwiftUI)
import CoreModels
import FeatureSettings
import RatingsService
import TraktService
import SeerService
import SimklService
import WetrakrService
import PublicMetaDBService
import AniListService
import MALService
import LastFmService

/// Bundle of the user-scoped sync + external-ratings services threaded down the
/// tab hierarchy so `MainTabView` can pass them as one value.
struct SyncServices {
    let ratingsProvider: any ExternalRatingsProviding
    let trakt: TraktService
    let simkl: SimklService
    let wetrakr: WetrakrService
    var publicMetaDB: PublicMetaDBService? = nil
    var makePublicMetaDBHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil
    var makeTraktHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil
    var makeSimklHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil
    var makeWetrakrHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil
    var mdbListHistory: MDBListHistoryActions? = nil
    var makeAniListHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil
    var makeMALHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil
    let seer: SeerService
    let anilist: AniListService
    let mal: MALService
    let lastfm: LastFmService
}
#endif
