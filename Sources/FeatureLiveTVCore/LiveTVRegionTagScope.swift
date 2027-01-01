import Foundation

public enum LiveTVRegionTagScope {
    public static func offeredRegionTags(
        carriedRegionTags: [LiveTVFilterTag], selectedTagIDs: [String], placesCarried: (_ countryTagID: String) -> Set<String>
    ) -> [LiveTVFilterTag] {
        let countryIDs = Set(LiveTVFilterTagCatalog.tags(in: .countryRegion).map(\.id))
        let selected = Set(selectedTagIDs)
        var inScope = Set<String>()
        for country in selectedTagIDs where countryIDs.contains(country) { inScope.formUnion(placesCarried(country)) }
        let carried = Set(carriedRegionTags.map(\.id))
        let stale = LiveTVFilterTagCatalog.tags(in: .region).filter { selected.contains($0.id) && !carried.contains($0.id) }
        return (carriedRegionTags + stale)
            .filter { inScope.contains($0.id) || selected.contains($0.id) }
            .sorted { regionOrder[$0.id, default: 0] < regionOrder[$1.id, default: 0] }
    }

    private static let regionOrder: [String: Int] = Dictionary(
        uniqueKeysWithValues: LiveTVFilterTagCatalog.tags(in: .region).enumerated().map { ($1.id, $0) })
}
