import CoreModels
import FeatureLiveTVCore
import Foundation

struct LiveTVLibraryCatalogRevision: Equatable {
    let channels: [LiveTVChannel]
    let generation: UUID
    let revisionIDs: [UUID]
    let isLoaded: Bool

    init(channels: [LiveTVChannel], generation: UUID, revisionIDs: [UUID], isLoaded: Bool) {
        self.channels = channels
        self.generation = generation
        self.revisionIDs = revisionIDs
        self.isLoaded = isLoaded
    }

    @MainActor
    init(service: LibraryChannelService, isAuthorized: Bool = true) {
        channels = isAuthorized ? service.channels : []
        generation = service.generation
        let visible = Set(channels.map(\.id))
        revisionIDs = service.definitions.filter { visible.contains($0.catalogID) }
            .compactMap { $0.revisions.last?.id }
        isLoaded = service.isLoaded && isAuthorized
    }
}

struct LiveTVLibraryGuideRequest: Equatable {
    let catalog: LiveTVLibraryCatalogRevision
    let channelIDs: Set<String>
    let range: DateInterval

    init?(
        catalog: LiveTVLibraryCatalogRevision, rows: [LiveTVGuideRowID],
        anchorIndex: Int?, from: Date, to: Date, rowsAbove: Int = LiveTVServerGuideRequest.defaultRowsAbove
    ) {
        guard from < to, catalog.isLoaded else { return nil }
        let allowed = Set(catalog.channels.map(\.id))
        let nearby = LiveTVServerGuideRequest.nearbyChannelIDs(
            rows: rows, anchorIndex: anchorIndex, limit: LiveTVGuideWindowRequest.rowLimit, rowsAbove: rowsAbove
        )
        let channelIDs = Set(nearby).intersection(allowed)
        guard !channelIDs.isEmpty else { return nil }
        self.catalog = catalog
        self.channelIDs = channelIDs
        range = DateInterval(start: from, end: to)
    }
}
