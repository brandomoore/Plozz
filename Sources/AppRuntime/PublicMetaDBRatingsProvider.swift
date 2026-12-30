import CoreModels
import CoreNetworking
import PublicMetaDBService
import RatingsService

public struct PublicMetaDBRatingsProvider: CachedExternalRatingsProviding {
    private let base: any ExternalRatingsProviding
    private let service: PublicMetaDBService

    public init(base: any ExternalRatingsProviding, service: PublicMetaDBService) {
        self.base = base
        self.service = service
    }

    public func ratings(for item: MediaItem) async -> [ExternalRating] {
        async let existing = base.ratings(for: item)
        var lookup: PublicMetaDBCommunityRatingLookup?
        do {
            lookup = try await service.communityRatingLookup(for: item)
        }
        catch {
            if !(error is CancellationError) {
                PlozzLog.networking.error("PublicMetaDB community ratings unavailable")
            }
        }
        let ratings = await existing
        let additional = if let lookup {
            await service.cachedCommunityRatings(for: lookup) ?? []
        } else {
            [ExternalRating]()
        }
        return ratings.mergedWithAuthoritative(additional)
    }

    public func cachedRatings(for item: MediaItem) async -> [ExternalRating]? {
        let existing = await (base as? any CachedExternalRatingsProviding)?.cachedRatings(for: item)
        let additional = await service.cachedCommunityRatings(for: item)
        guard existing != nil || additional != nil else { return nil }
        return (existing ?? []).mergedWithAuthoritative(additional ?? [])
    }
}
