import CoreModels
import Foundation

public extension SeerService {
    func hasRequestIdentity(for item: MediaItem) -> Bool {
        guard SeerMapper.requestMediaType(for: item) != nil,
              let id = SeerMapper.tmdbID(for: item) else { return false }
        return id > 0
    }

    func availabilityUpdates(for items: [MediaItem]) async -> [MediaItem] {
        guard hasRequestDestination, !Task.isCancelled else { return [] }
        let revision = connectionRevision
        let candidates = Array(items.lazy.filter {
            $0.availability != nil && self.hasRequestIdentity(for: $0)
        }.prefix(HeroSettings.maxItemsRange.upperBound))
        guard !candidates.isEmpty else { return [] }
        let updates = await discoveryStatusCoordinator.updates(for: candidates, coverage: requestCoverage)
        guard !Task.isCancelled, connectionRevision == revision else { return [] }
        return updates
    }
}
