public struct MediaSearchPage: Sendable {
    public var items: [MediaItem]
    public var people: [MediaPerson]
    public var knownForIDs: Set<String>
    public var knownForByPerson: [String: [String]]
    /// A search can hit its display limit before reaching the films that link a library person
    /// to a discovery record. Those credits still count for identity matching.
    public private(set) var omittedCreditWorkIDs: [String: Set<String>] = [:]

    public init(items: [MediaItem] = [], people: [MediaPerson] = [], knownForIDs: Set<String> = [],
                knownForByPerson: [String: [String]] = [:]) {
        self.items = items
        self.people = people
        self.knownForIDs = knownForIDs
        self.knownForByPerson = knownForByPerson
    }

    public init(candidates: [MediaItem], query: LibrarySearchQuery, limit: Int, personRecords: [MediaPerson] = []) {
        var seen = Set<String>()
        var people = candidates.flatMap(\.people).filter {
            query.matchesPerson($0.name) && !$0.id.isEmpty && seen.insert($0.id).inserted
        }
        for index in people.indices {
            guard let record = personRecords.first(where: { $0.id == people[index].id }) else { continue }
            people[index].creditIdentity = people[index].creditIdentity ?? record.creditIdentity
            people[index].externalID = people[index].externalID ?? record.externalID
            people[index].imageURL = people[index].imageURL ?? record.imageURL
        }
        let surnames = Set(people.map(\.name).filter(query.matchesCompleteSurname))
        let names = surnames.union(people.map(\.name).filter(query.matchesFullPersonName))
        let items = query.ranked(candidates, preservingWholeTitles: !surnames.isEmpty, prioritizingCredit: { item in
            !names.isEmpty && item.people.contains { names.contains($0.name) }
        })
        self.init(items: Array(items.prefix(max(0, limit))), people: people)
        for item in items.dropFirst(max(0, limit)) {
            guard let work = Self.creditWorkID(item) else { continue }
            for person in item.people where seen.contains(person.id) {
                omittedCreditWorkIDs[person.id, default: []].insert(work)
            }
        }
    }

    public static func creditWorkID(_ item: MediaItem) -> String? {
        guard item.kind == .movie || item.kind == .series, !item.isPersonalVideo,
              let raw = item.providerID(.tmdb), let id = Int(raw), id > 0 else { return nil }
        return "\(item.kind.rawValue):\(id)"
    }
}

public struct SearchPersonSources: Codable, Hashable, Sendable {
    public var nativeIDs: [String: [String]]
    public var tmdbID: Int?
    public var knownFor: [MediaItem]

    public init(nativeIDs: [String: [String]], tmdbID: Int?, knownFor: [MediaItem]) {
        self.nativeIDs = nativeIDs
        self.tmdbID = tmdbID
        self.knownFor = knownFor
    }
}
