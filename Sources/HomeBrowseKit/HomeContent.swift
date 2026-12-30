import CoreModels

public struct HomeContent: Equatable, Sendable, Codable {
    public var continueWatching: [MediaItem]
    public var latest: [MediaItem]
    public var recentlyAddedCandidates: [MediaItem]?
    public var watchlist: [MediaItem]
    public var libraries: [AggregatedLibrary]
    public var mergeLibraries: Bool = true
    public var librarySections: [HomeLibrarySectionGroup] = []
    public var serverRows: [HomeServerRow] = []
    public var collectionRows: [HomeCollectionRow] = []
    public var sectionIssues: [HomeSectionIssue] = []

    public init(
        continueWatching: [MediaItem] = [],
        latest: [MediaItem] = [],
        watchlist: [MediaItem] = [],
        libraries: [AggregatedLibrary] = [],
        mergeLibraries: Bool = true,
        librarySections: [HomeLibrarySectionGroup] = [],
        serverRows: [HomeServerRow] = [],
        collectionRows: [HomeCollectionRow] = [],
        recentlyAddedCandidates: [MediaItem]? = nil
    ) {
        self.continueWatching = continueWatching.filter(ContinueWatchingPolicy.admits)
        self.latest = latest
        self.watchlist = watchlist
        self.libraries = libraries
        self.mergeLibraries = mergeLibraries
        self.librarySections = librarySections
        self.serverRows = serverRows
        self.collectionRows = collectionRows
        self.recentlyAddedCandidates = recentlyAddedCandidates
    }

    private enum CodingKeys: String, CodingKey {
        case continueWatching, latest, watchlist, libraries, mergeLibraries, recentlyAddedCandidates
    }

    public var isEmpty: Bool {
        continueWatching.isEmpty && latest.isEmpty && watchlist.isEmpty
            && libraries.isEmpty && librarySections.isEmpty && serverRows.isEmpty && collectionRows.isEmpty
            && sectionIssues.isEmpty
    }

    package func bounded(perRow: Int, watchlistLimit: Int) -> Self {
        Self(
            continueWatching: continueWatching,
            latest: Array(latest.prefix(perRow)),
            watchlist: Array(watchlist.prefix(watchlistLimit)),
            libraries: libraries,
            mergeLibraries: mergeLibraries,
            librarySections: librarySections.map {
                HomeLibrarySectionGroup(
                    library: $0.library,
                    sections: $0.sections.map {
                        LibrarySection(id: $0.id, title: $0.title,
                                       localizedTitle: $0.localizedTitle, localizedTitleSuffix: $0.localizedTitleSuffix,
                                       style: $0.style,
                                       items: Array($0.items.prefix(perRow)), isHomeDefault: $0.isHomeDefault,
                                       isLegacyHomeDefault: $0.isLegacyHomeDefault, browseID: $0.browseID,
                                       hasMore: $0.hasMore || $0.items.count > perRow)
                    }
                )
            },
            serverRows: serverRows.map { row in
                var row = row
                row.items = Array(row.items.prefix(perRow))
                return row
            },
            collectionRows: collectionRows.map { row in
                var row = row
                row.items = Array(row.items.prefix(perRow))
                row.sourceItems = row.definition.query.isDefault
                    ? row.sourceItems.mapValues { Array($0.prefix(perRow)) } : [:]
                return row
            },
            recentlyAddedCandidates: recentlyAddedCandidates.map {
                Array($0.prefix(HomeRecentlyAddedPolicy.candidateLimit))
            }
        )
    }

    func sanitizedForPersistence() -> Self {
        var libraries = libraries.filter { !$0.isRetiredCollectionShortcut }
        for index in libraries.indices {
            libraries[index].library.imageURL = SyncURLSanitizer.sanitize(
                libraries[index].library.imageURL
            )
        }
        return Self(
            continueWatching:
                continueWatching.map {
                    $0.sanitizingArtworkCredentials()
                },
            latest:
                latest.map { $0.sanitizingArtworkCredentials() },
            watchlist:
                watchlist.map { $0.sanitizingArtworkCredentials() },
            libraries: libraries,
            mergeLibraries: mergeLibraries,
            librarySections: librarySections.map { group in
                var group = group
                group.sections = group.sections.map { section in
                    var section = section
                    section.items = section.items.map {
                        $0.sanitizingArtworkCredentials()
                    }
                    return section
                }
                return group
            },
            serverRows: serverRows.map { row in
                var row = row
                row.items = row.items.map { $0.sanitizingArtworkCredentials() }
                return row
            },
            collectionRows: collectionRows.map { row in
                var row = row
                row.items = row.items.map { $0.sanitizingArtworkCredentials() }
                row.sourceItems = row.sourceItems.mapValues { $0.map { $0.sanitizingArtworkCredentials() } }
                return row
            },
            recentlyAddedCandidates: recentlyAddedCandidates?.map { $0.sanitizingArtworkCredentials() }
        )
    }
}

public extension HomeContent {
    func excludingDroppedShows(_ isDropped: (MediaItem) -> Bool) -> Self {
        var content = self
        content.continueWatching.removeAll(where: isDropped)
        for group in content.librarySections.indices {
            for section in content.librarySections[group].sections.indices
            where content.librarySections[group].sections[section].isWatchHistory {
                content.librarySections[group].sections[section].items.removeAll(where: isDropped)
            }
        }
        for row in content.serverRows.indices where content.serverRows[row].definition.section.kind.isWatchHistory {
            content.serverRows[row].items.removeAll(where: isDropped)
        }
        return content
    }
}

public extension Array where Element == HomeRow {
    func excludingDroppedShows(_ isDropped: (MediaItem) -> Bool) -> Self {
        map { row in
            guard row.kind == .continueWatching else { return row }
            var row = row
            row.items.removeAll(where: isDropped)
            return row
        }
    }
}
