import CoreModels

package extension CollectionSection {
    var scansLibrary: Bool {
        !query.isDefault && sources.contains { if case .library = $0.feed { true } else { false } }
    }
}

public struct HomeCollectionRow: Equatable, Sendable {
    package static func plannedDefinitions(
        accounts: [ResolvedAccount], visibility: HomeLibraryVisibility
    ) -> [CollectionSection] {
        visibility.forHomePresentation(accounts: accounts).collectionSections.filter {
            visibility.isHomeRowVisible(HomeRowChoice(collectionSection: $0))
                && !$0.availableSources(accounts: accounts, visibility: visibility).isEmpty
        }
    }

    public var definition: CollectionSection
    public var items: [MediaItem]
    public var isLoading: Bool
    public var failure: AppError?
    public var hasMore: Bool
    public var sourceItems: [HomeContentSource: [MediaItem]] = [:]
    public var sourceFailures: [HomeContentSource.ID: AppError] = [:]
    public var continuingSources: Set<HomeContentSource.ID> = []

    public init(
        definition: CollectionSection, items: [MediaItem] = [],
        isLoading: Bool = false, failure: AppError? = nil, hasMore: Bool = false
    ) {
        self.definition = definition
        self.items = items
        self.isLoading = isLoading
        self.failure = failure
        self.hasMore = hasMore
    }

    @MainActor
    package func canReuseListContent(in context: MDBListHomeContext?) -> Bool {
        guard definition.sources.contains(where: \.isMDBList) else { return true }
        guard let context, context.isCurrent() else { return false }
        if !definition.sources.contains(where: \.includesUnavailableTitles) || context.allowsDiscovery() { return true }
        return !items.contains { $0.discoverySources.contains(.mdbList) && !$0.locallyValidatedPlayableSource }
            && sourceItems.allSatisfy { source, items in
                !source.isMDBList || items.allSatisfy(\.locallyValidatedPlayableSource)
            }
    }

    package func resolving(
        home: [HomeGlobalRow: [MediaItem]], visibility: HomeLibraryVisibility, limit: Int = 20,
        force: Bool = false, serverInfo: [String: SourceServerInfo] = [:],
        identitySources: (MediaItem) -> [MediaSourceRef] = { _ in [] }
    ) -> Self {
        guard force || !isLoading || !items.isEmpty else { return self }
        let canReconstruct = !definition.sources.isEmpty && definition.sources.allSatisfy {
            guard let kind = $0.home, home[kind] != nil else { return false }
            return definition.query.isDefault || kind != .recentlyAdded
        }
        guard !sourceItems.isEmpty || canReconstruct,
              force || definition.sources.contains(where: {
                  $0.home != nil && (definition.query.isDefault || $0.home != .recentlyAdded)
              }) else { return self }
        var row = self
        let groups = definition.sources.map { source -> [MediaItem] in
            guard source.libraryKey.map(visibility.isEnabled) != false else { return [] }
            if let kind = source.home, let items = home[kind],
               definition.query.isDefault || kind != .recentlyAdded {
                return definition.query.isDefault ? Array(items.prefix(limit + 1)) : items
            }
            return sourceItems[source] ?? []
        }
        let interleaved = HomeAggregator.interleave(groups)
        let merged = definition.sources.count == 1 ? interleaved
            : MediaItemMerger.merge(interleaved, serverInfo: { serverInfo[$0] }, identitySources: {
                $0.discoverySources.contains(.mdbList) ? [] : identitySources($0)
            })
        let projected = definition.query.applying(to: merged, watchlistDates: definition.usesWatchlistDates)
        row.items = Array(projected.prefix(limit))
        row.hasMore = !continuingSources.isEmpty || projected.count > limit
        return row
    }

    public var row: HomeLibrarySectionGroup.Row {
        .init(
            section: LibrarySection(
                id: definition.rowID.presentationID, title: definition.title,
                localizedTitle: definition.localizedTitle,
                style: definition.cardStyle == .poster ? .poster : .landscape, items: items, hasMore: hasMore
            ),
            isLoading: isLoading, failure: failure, browseItem: definition.collectionItem,
            collectionCardStyle: definition.cardStyle
        )
    }
}
