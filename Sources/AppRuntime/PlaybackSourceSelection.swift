import CoreModels
import FeatureHomeCore
@_exported import PlaybackSelectionKit

public extension PlaybackSourceSelection {
    /// Detail entry keeps the physical container or deliberately chosen edition.
    /// Direct playback and generic merged cards retain best-source routing.
    @MainActor
    static func bestDetailItem(
        _ item: MediaItem,
        accounts: [ResolvedAccount],
        identitySources: (MediaItem) -> [MediaSourceRef]
    ) -> MediaItem {
        // Child IDs and their parent IDs belong to one provider. Resolve the
        // parent before choosing another server's series, not through playback.
        if item.kind == .folder || item.kind == .collection || item.kind == .episode || item.kind == .season
            || DetailOpenEnvironment.openingSource(for: item) != nil {
            return projected(item, accounts: accounts)
        }
        let target = bestPlayItem(item, accounts: accounts, identitySources: identitySources)
        // A refreshed shelf can know a replacement ID before the index does.
        // Let DetailOpenEnvironment rank membership-only copies with the original
        // record still available for its same-account Not Found recovery.
        if item.kind == .movie, item.locallyValidatedPlayableSource, !item.explicitSourceSelection,
           let account = item.sourceAccountID, target.sourceAccountID == account,
           target.id != item.id, target.selectedVersionID == nil {
            return projected(item, accounts: accounts)
        }
        return target
    }
}
