import CoreModels
import FeatureHomeCore
@_exported import PlaybackSelectionKit

public extension PlaybackSourceSelection {
    @MainActor
    static func bestDetailItem(
        _ item: MediaItem,
        accounts: [ResolvedAccount],
        identitySources: (MediaItem) -> [MediaSourceRef]
    ) -> MediaItem {
        if item.kind == .folder || item.kind == .collection || item.kind == .episode || item.kind == .season
            || DetailOpenEnvironment.openingSource(for: item) != nil {
            return projected(item, accounts: accounts)
        }
        let target = bestPlayItem(item, accounts: accounts, identitySources: identitySources)
        if item.kind == .movie, item.locallyValidatedPlayableSource, !item.explicitSourceSelection,
           let account = item.sourceAccountID, target.sourceAccountID == account,
           target.id != item.id, target.selectedVersionID == nil {
            return projected(item, accounts: accounts)
        }
        return target
    }
}
