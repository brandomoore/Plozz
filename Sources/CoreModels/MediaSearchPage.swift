public struct MediaSearchPage: Sendable {
    public var items: [MediaItem]
    public var people: [MediaPerson]

    public init(items: [MediaItem] = [], people: [MediaPerson] = []) {
        self.items = items
        self.people = people
    }

    /// Collect people from admitted credits before the title budget cuts off weaker title matches.
    public init(candidates: [MediaItem], query: LibrarySearchQuery, limit: Int) {
        self.items = Array(query.ranked(candidates).prefix(max(0, limit)))
        var seen = Set<String>()
        self.people = candidates.flatMap(\.people).filter {
            query.matchesPerson($0.name) && !$0.id.isEmpty && seen.insert($0.id).inserted
        }
    }
}
