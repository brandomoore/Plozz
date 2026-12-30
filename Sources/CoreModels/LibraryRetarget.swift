import Foundation

public extension MediaItem {
    func retargetedToOwnedLibraryCopy(
        indexedSources: (MediaItem) -> [MediaSourceRef],
        capabilities: MediaCapabilities? = nil
    ) -> MediaItem? {
        guard discoverySources.isEmpty else { return nil }
        guard isNotInLibraryDiscovery else { return nil }

        guard MediaItemIdentity.hasStrongRetargetIdentity(self) else { return nil }

        // TMDb can assign the same number to an unrelated movie and series.
        let owned = indexedSources(self).filter { $0.kind == nil || $0.kind == kind }
        guard !owned.isEmpty else { return nil }

        var resolved = self
        if let capabilities {
            guard let selected = CrossSourceSelector.bestSelection(
                from: owned,
                capabilities: capabilities
            ) else { return nil }
            resolved = resolved.selectingSource(selected.source)
        }
        resolved.availability = nil
        resolved.locallyValidatedPlayableSource = true
        var seen = Set<String>()
        resolved.sources = (sources + owned).filter { seen.insert($0.id).inserted }
        return resolved
    }
}
