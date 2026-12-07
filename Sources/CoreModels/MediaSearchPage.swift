public struct MediaSearchPage: Sendable {
    public var items: [MediaItem]
    public var people: [MediaPerson]
    /// Discovery titles explicitly listed as known-for by an exact person match.
    public var knownForIDs: Set<String>

    public init(items: [MediaItem] = [], people: [MediaPerson] = [], knownForIDs: Set<String> = []) {
        self.items = items
        self.people = people
        self.knownForIDs = knownForIDs
    }

    /// Collect people from admitted credits before the title budget cuts off weaker title matches.
    public init(candidates: [MediaItem], query: LibrarySearchQuery, limit: Int) {
        var seen = Set<String>()
        let people = candidates.flatMap(\.people).filter {
            query.matchesPerson($0.name) && !$0.id.isEmpty && seen.insert($0.id).inserted
        }
        let names = Set(people.map(\.name).filter(query.matchesFullPersonName))
        let items = query.ranked(candidates, prioritizingCredit: { item in
            !names.isEmpty && item.people.contains { names.contains($0.name) }
        })
        self.init(items: Array(items.prefix(max(0, limit))), people: people)
    }
}
