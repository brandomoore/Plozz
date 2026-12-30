import Foundation
import CoreModels

public enum HomeRowKind: String, Hashable, Sendable, CaseIterable {
    case continueWatching
    case watchlist
    case recentlyAdded
    case libraries

    public var rowID: HomeRowID {
        switch self {
        case .continueWatching: .global(.continueWatching)
        case .watchlist: .global(.watchlist)
        case .recentlyAdded: .global(.recentlyAdded)
        case .libraries: .libraries
        }
    }

    public var title: LocalizedStringResource {
        switch self {
        case .continueWatching:
            return LocalizedStringResource(
                "homeRowKind.continueWatching",
                defaultValue: "Continue Watching",
                comment: "Home screen row of partly-watched items the user can resume."
            )
        case .watchlist:
            return LocalizedStringResource(
                "homeRowKind.watchlist",
                defaultValue: "Watchlist",
                comment: "Home screen row of items the user saved to watch later."
            )
        case .recentlyAdded:
            return LocalizedStringResource(
                "homeRowKind.recentlyAdded",
                defaultValue: "Recently Added",
                comment: "Home screen row of the newest items on the server."
            )
        case .libraries:
            return LocalizedStringResource(
                "homeRowKind.libraries",
                defaultValue: "Libraries",
                comment: "Home screen row listing the user's media libraries."
            )
        }
    }

    public static let defaultSkeletonLayout: [HomeRowLayout] = [
        HomeRowLayout(kind: .continueWatching),
        HomeRowLayout(kind: .recentlyAdded),
        HomeRowLayout(kind: .libraries),
    ]
}

public struct HomeRowLayout: Hashable, Sendable {
    public let kind: HomeRowKind
    /// Zero means the count is unknown, not that the row is empty. Fill the available width
    /// with placeholders.
    public let count: Int

    public init(kind: HomeRowKind, count: Int = 0) {
        self.kind = kind
        self.count = max(count, 0)
    }
}

public enum HomeRowStyle: Sendable, Equatable {
    case poster
    case landscape
}

public struct HomeRow: Identifiable, Equatable, Sendable {
    public let kind: HomeRowKind
    public var items: [MediaItem]
    public var libraries: [AggregatedLibrary]
    public var loadingPlaceholderCount: Int
    public var failure: AppError?
    public var hasMore = false
    public var customTitle: String?
    public var layoutOverride: CollectionSection.CardStyle?

    public var isEmptyOnHome: Bool {
        items.isEmpty && libraries.isEmpty && loadingPlaceholderCount == 0 && failure == nil
    }

    public var id: HomeRowKind { kind }
    public var title: LocalizedStringResource { kind.title }

    public var style: HomeRowStyle {
        if let layoutOverride { return layoutOverride == .landscape ? .landscape : .poster }
        return kind == .continueWatching || (kind == .recentlyAdded && LibrarySection.Style.poster.forMediaGroup(items) == .landscape)
            ? .landscape : .poster
    }

    public func playsOnSelect(continueWatchingAction: ContinueWatchingAction) -> Bool {
        kind == .continueWatching && continueWatchingAction == .play
    }

    @MainActor
    public func pendingRemovalIDs(handler: (any MediaItemActionHandling)?, revision _: Int) -> Set<String> {
        guard kind == .watchlist, let handler else { return [] }
        return Set(items.lazy.filter { handler.isActivelyRemovingFromWatchlist($0) }.map(\.stablePresentationID))
    }

    public var cardCount: Int { max(items.count, libraries.count) }

    public init(
        kind: HomeRowKind,
        items: [MediaItem] = [],
        libraries: [AggregatedLibrary] = [],
        loadingPlaceholderCount: Int = 0,
        failure: AppError? = nil
    ) {
        self.kind = kind
        self.items = items
        self.libraries = libraries
        self.loadingPlaceholderCount = loadingPlaceholderCount
        self.failure = failure
    }
}

package struct HomeRowPreview: Sendable {
    package var items: [MediaItem]
    package let hasMore: Bool
    package var browseID: String?

    package init(_ candidates: [MediaItem], limit: Int, retainsCandidates: Bool = false) {
        var seen = Set<String>()
        let unique = candidates.filter { seen.insert($0.stablePresentationID).inserted }
        items = retainsCandidates ? unique : Array(unique.prefix(limit))
        hasMore = unique.count > limit
    }
}

public extension HomeRow {
    static let watchlistPreviewLimit = 20

    static func rows(
        for content: HomeContent,
        libraryOrder: [String] = [],
        isLibraryVisible: (String) -> Bool,
        isLibraryTileVisible: (AggregatedLibrary) -> Bool = { HomeLibraryVisibility.default.isVisibleOnHome($0) },
        isGlobalRowEnabled: (HomeGlobalRow) -> Bool = { _ in true },
        includesEmptyWatchlist: Bool = false,
        loadingRows: Set<HomeRowKind> = [],
        failures: [HomeRowKind: AppError] = [:],
        skeletonLayout: [HomeRowLayout] = []
    ) -> [HomeRow] {
        var rows: [HomeRow] = []
        func makeRow(
            _ kind: HomeRowKind, items: [MediaItem] = [], libraries: [AggregatedLibrary] = []
        ) -> HomeRow {
            let isLoading = loadingRows.contains(kind) && (kind != .libraries || libraries.isEmpty)
            let previousCount = skeletonLayout.first { $0.kind == kind }?.count ?? 0
            return HomeRow(
                kind: kind, items: isLoading ? [] : items, libraries: libraries,
                loadingPlaceholderCount: isLoading ? min(12, previousCount > 0 ? previousCount : 8) : 0,
                failure: failures[kind]
            )
        }
        func isPending(_ kind: HomeRowKind) -> Bool {
            loadingRows.contains(kind) || failures[kind] != nil
        }

        if isGlobalRowEnabled(.continueWatching) {
            let continueWatching = content.continueWatching
            if !continueWatching.isEmpty || isPending(.continueWatching) {
                rows.append(makeRow(.continueWatching, items: continueWatching))
            }
        }
        // Plex Watchlist belongs to the account, not a local library. Hiding a library must
        // not hide an explicit save.
        if isGlobalRowEnabled(.watchlist),
           !content.watchlist.isEmpty || includesEmptyWatchlist || isPending(.watchlist) {
            let preview = HomeRowPreview(content.watchlist, limit: watchlistPreviewLimit)
            var row = makeRow(.watchlist, items: preview.items)
            row.hasMore = preview.hasMore
            rows.append(row)
        }
        if isGlobalRowEnabled(.recentlyAdded) {
            let latest = content.latest.filter { $0.isVisibleOnHome(isLibraryVisible: isLibraryVisible) }
            let hasCandidates = content.recentlyAddedCandidates?.contains {
                $0.isVisibleOnHome(isLibraryVisible: isLibraryVisible)
            } == true
            if !latest.isEmpty || hasCandidates || isPending(.recentlyAdded) {
                rows.append(makeRow(.recentlyAdded, items: latest))
            }
        }

        let visibleLibraries = content.libraries.filter { isLibraryVisible($0.key) && isLibraryTileVisible($0) }
        if !visibleLibraries.isEmpty || isPending(.libraries) {
            let byKey = Dictionary(visibleLibraries.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            let keys = OrderedVisibilityList.resolving(
                available: visibleLibraries.map(\.key), order: libraryOrder, hidden: []
            ).enabled
            rows.append(makeRow(.libraries, libraries: keys.compactMap { byKey[$0] }))
        }

        return rows
    }
}
