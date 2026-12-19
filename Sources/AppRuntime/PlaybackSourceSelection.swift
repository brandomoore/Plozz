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
        return bestPlayItem(item, accounts: accounts, identitySources: identitySources)
    }
}
