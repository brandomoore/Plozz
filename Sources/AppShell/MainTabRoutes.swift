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
import AniListService
import MALService
import LastFmService

struct LibraryDetailRoute: Hashable {
    let item: MediaItem
    let originAccountID: String?
    var mediaLinkScope: PendingPlayRequest.Scope?
}

struct PersonRoute: Hashable {
    let person: MediaPerson
    let sourceAccountID: String?
    var searchSources: SearchPersonSources?
}

struct EpisodeContextRoute: Hashable {
    let episode: MediaItem
    let originAccountID: String?
    var seriesID: String { episode.seriesID ?? episode.id }
    var sourceAccountID: String? { episode.sourceAccountID }
}

struct SeasonContextRoute: Hashable {
    let season: MediaItem
    let originAccountID: String?
    var seriesID: String { season.seriesID ?? season.id }
    var sourceAccountID: String? { season.sourceAccountID }
}

enum DetailViewModelCacheKey: Hashable {
    case title(itemID: String, accountID: String?, originID: String?, openingSource: MediaItemSourceIdentity?)
    case episode(seriesID: String, episodeID: String, accountID: String?, originID: String?)
    case season(seriesID: String, seasonID: String, accountID: String?, originID: String?)

    static func title(for item: MediaItem, libraryOrigin: String?) -> Self {
        .title(
            itemID: item.id, accountID: item.sourceAccountID, originID: libraryOrigin,
            openingSource: item.editionOpeningSource
        )
    }

    init(_ route: EpisodeContextRoute) {
        self = .episode(
            seriesID: route.seriesID, episodeID: route.episode.id,
            accountID: route.sourceAccountID, originID: route.originAccountID
        )
    }

    init(_ route: SeasonContextRoute) {
        self = .season(
            seriesID: route.seriesID, seasonID: route.season.id,
            accountID: route.sourceAccountID, originID: route.originAccountID
        )
    }
}
#endif
