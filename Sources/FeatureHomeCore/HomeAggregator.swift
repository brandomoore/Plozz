import CoreUI
@_exported import HomeBrowseKit

public extension HomeAggregator {
    init() {
        self.init(prepareCovers: CollectionCoverArtwork.preparing)
    }
}
