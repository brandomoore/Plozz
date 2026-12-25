import CoreModels

/// The same flat, profile-resolved list feeds every Home layout on every platform.
public struct HomePresentationRow: Identifiable, Equatable, Sendable {
    /// Supplied by layouts that keep a slot while independent Home sources settle.
    public struct Fallbacks: Sendable {
        public enum Upcoming: Sendable {
            case hidden, loading, empty, failed
        }

        let upcoming: Upcoming
        let loadingLiveTV: Bool
        let loadingSections: Bool

        public init(upcoming: Upcoming = .hidden, loadingLiveTV: Bool = false, loadingSections: Bool = false) {
            self.upcoming = upcoming
            self.loadingLiveTV = loadingLiveTV
            self.loadingSections = loadingSections
        }
    }

    public enum Source: Equatable, Sendable {
        case home(HomeRow)
        case library(HomeLibrarySectionGroup.Row)
        case releases([UpcomingRelease])
        case liveTV([HomeLiveTVChannel])
    }

    public let choice: HomeRowChoice
    public let source: Source
    public let appearance: HomeRowAppearance
    public var id: HomeRowID { choice.id }

    public init(choice: HomeRowChoice, source: Source, appearance: HomeRowAppearance = .init()) {
        self.choice = choice
        self.source = source
        self.appearance = choice.collectionSection.map { .init(style: $0.cardStyle, titleLogo: $0.titleLogo) } ?? appearance
    }

    public var canBrowse: Bool {
        supportsBrowsing()
    }

    public var isWatchHistoryRow: Bool {
        switch source {
        case .home(let row): row.kind == .continueWatching
        case .library(let row):
            choice.serverRow?.section.kind.isWatchHistory ?? row.section.isWatchHistory
        case .releases, .liveTV: false
        }
    }

    public var showsHomeMedia: Bool {
        switch source {
        case let .home(row):
            !row.items.isEmpty || (!row.libraries.isEmpty && row.loadingPlaceholderCount == 0)
        case let .library(row):
            row.failure == nil && row.issue == nil && !row.section.items.isEmpty
                && (!row.isLoading || row.collectionCardStyle == .featured)
        case let .liveTV(channels):
            !channels.isEmpty
        case let .releases(releases):
            !releases.isEmpty
        }
    }

    /// A loaded-count threshold changes the browse action, not the rail's items or paging.
    public func supportsBrowsing(loadedItemThreshold: Int? = nil) -> Bool {
        switch source {
        case let .home(row):
            return (loadedItemThreshold.map { row.items.count > $0 } ?? row.hasMore) && !row.items.isEmpty
                && row.loadingPlaceholderCount == 0 && row.failure == nil
        case let .library(row):
            return (loadedItemThreshold.map { row.section.items.count > $0 } ?? row.section.hasMore)
                && !row.section.items.isEmpty && !row.isLoading
                && row.failure == nil && row.issue == nil
        case .liveTV:
            return false
        case let .releases(releases):
            return !releases.isEmpty
        }
    }

    public static func hasLiveTVRows(
        _ liveTV: HomeLiveTVSnapshot, visibility: HomeLibraryVisibility
    ) -> Bool {
        !resolve(rows: [], content: .init(), visibility: visibility, liveTV: liveTV).isEmpty
    }

    public static func displayState(
        _ state: LoadState<HomeContent>,
        liveTV: HomeLiveTVSnapshot, visibility: HomeLibraryVisibility,
        upcoming: UpcomingHomeReleases = .init([]), fallbacks: Fallbacks = .init()
    ) -> LoadState<HomeContent> {
        if case .empty = state,
           !resolve(rows: [], content: .init(), visibility: visibility, liveTV: liveTV,
                    upcoming: upcoming, fallbacks: fallbacks).isEmpty {
            return .loaded(.init())
        }
        return state
    }

    public static func resolve(
        rows: [HomeRow], content: HomeContent, visibility: HomeLibraryVisibility,
        liveTV: HomeLiveTVSnapshot = .empty,
        upcoming: UpcomingHomeReleases = .init([]),
        fallbacks: Fallbacks = .init(),
        presentation: LibraryPresentationSettings = .default,
        showsEmptySectionMessages: Bool = true,
        accounts: [ResolvedAccount] = [],
        serverInfo: [String: SourceServerInfo] = [:],
        identitySources: (MediaItem) -> [MediaSourceRef] = { _ in [] }
    ) -> [Self] {
        let visibility = visibility.forHomePresentation(accounts: accounts)
        let shared = HomeRowChoice.shared
        func entry(_ row: HomeRow) -> Self? {
            var row = row
            if row.kind == .recentlyAdded, row.loadingPlaceholderCount == 0 {
                let candidates = (content.recentlyAddedCandidates ?? row.items).filter {
                    $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled)
                        && (!visibility.hideWatchedRecentlyAdded || !HomeRecentlyAddedPolicy.isWatched($0))
                }
                let preview = HomeRowPreview(
                    candidates, limit: HomeRecentlyAddedPolicy.rowLimit
                )
                row.items = preview.items
                row.hasMore = preview.hasMore
                guard !row.isEmptyOnHome else { return nil }
            }
            guard let choice = shared.first(where: { $0.id == row.kind.rowID }) else { return nil }
            return Self(choice: choice, source: .home(row))
        }
        var available = rows.filter { $0.kind != .libraries }.compactMap(entry)
        let releaseRows = shared.filter(\.id.isUpcoming) + visibility.upcomingCopies
        let previews = releaseRows.compactMap { choice -> Self? in
            guard visibility.isHomeRowVisible(choice) else { return nil }
            let categories = visibility.upcomingCategories(for: choice.id)
            guard !categories.isEmpty else { return nil }
            let releases = upcoming.releases(including: categories)
            if !releases.isEmpty { return Self(choice: choice, source: .releases(releases)) }
            switch fallbacks.upcoming {
            case .hidden: return nil
            case .loading: return Self(choice: choice, source: .releases([]))
            case .empty:
                guard showsEmptySectionMessages, !visibility.dismissedEmptyHomeRows.contains(choice.id) else { return nil }
                return Self.status(.init(choice: choice, reason: .empty))
            case .failed:
                return Self.status(.init(choice: choice, reason: .failed(.unknown("Upcoming releases could not be refreshed"))))
            }
        }
        let afterContinueWatching = available.firstIndex { $0.id == .global(.continueWatching) }.map { $0 + 1 } ?? 0
        available.insert(contentsOf: previews, at: afterContinueWatching)
        if !liveTV.channels.isEmpty || fallbacks.loadingLiveTV, let choice = shared.first(where: { $0.id == .liveTV }) {
            available.append(Self(choice: choice, source: .liveTV(liveTV.channels)))
        }
        if visibility.usesIndividualHomeRows {
            for group in content.librarySections where visibility.isEnabled(group.library.key) {
                for var row in group.rows {
                    if row.id == LibraryHomeRowKind.recentlyAdded.rawValue {
                        var section = row.section
                        if visibility.hideWatchedRecentlyAdded {
                            section.hasMore = HomeRowPreview(
                                section.items.filter { !HomeRecentlyAddedPolicy.isWatched($0) },
                                limit: HomeRecentlyAddedPolicy.rowLimit
                            ).hasMore
                        }
                        section.items = HomeRecentlyAddedPolicy.items(
                            section.items, hideWatched: visibility.hideWatchedRecentlyAdded
                        )
                        row = .init(
                            section: section, isLoading: row.isLoading, failure: row.failure,
                            browseItem: row.browseItem, issue: row.issue, collectionCardStyle: row.collectionCardStyle
                        )
                    }
                    guard !row.section.items.isEmpty || row.isLoading || row.failure != nil else { continue }
                    if row.id == "pending-hubs" {
                        let known = (visibility.rowCustomization?.order ?? []).filter {
                            $0.libraryKey == group.library.key && $0.libraryKind == .hubs
                                && visibility.rowCustomization?.hidden.contains($0) != true
                        }
                        for id in known.isEmpty ? [.library(key: group.library.key, section: row.id)] : known {
                            available.append(Self(
                                choice: HomeRowChoice(
                                    id: id, title: row.section.title,
                                    localizedTitle: row.section.localizedTitle, library: group.library,
                                    isProviderDefault: true
                                ),
                                source: .library(row)
                            ))
                        }
                    } else {
                        available.append(Self(
                            choice: HomeRowChoice(section: row.section, library: group.library),
                            source: .library(row)
                        ))
                    }
                }
            }
            // An explicitly saved section has a slot even before inventory arrives
            // and between an empty response and the final section diagnostic.
            if fallbacks.loadingSections, let customization = visibility.rowCustomization {
                let missing = HomeSectionIssueResolver.savedLibraryChoices(
                    missingFrom: Set(available.map(\.id)), libraries: content.libraries,
                    visibility: visibility, accounts: accounts
                )
                for choice in missing where customization.shown.contains(choice.id) && visibility.isHomeRowVisible(choice) {
                    let section = LibrarySection(
                        id: choice.id.presentationID, title: choice.title, localizedTitle: choice.localizedTitle,
                        style: choice.id.libraryKind == .nextUp ? .landscape : .poster, items: []
                    )
                    available.append(Self(choice: choice, source: .library(.init(section: section, isLoading: true, failure: nil))))
                }
            }
            for var row in content.serverRows {
                if let libraryID = row.definition.section.libraryID,
                   !visibility.isEnabled("\(row.definition.accountID):\(libraryID)") { continue }
                if !row.definition.section.isAccountWideHistory {
                    row.items = row.items.filter { $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled) }
                }
                if row.definition.section.kind == .recentlyAdded {
                    if visibility.hideWatchedRecentlyAdded {
                        row.hasMore = HomeRowPreview(
                            row.items.filter { !HomeRecentlyAddedPolicy.isWatched($0) },
                            limit: HomeRecentlyAddedPolicy.rowLimit
                        ).hasMore
                    }
                    row.items = HomeRecentlyAddedPolicy.items(
                        row.items, hideWatched: visibility.hideWatchedRecentlyAdded
                    )
                }
                if fallbacks.loadingSections, row.items.isEmpty, row.failure == nil { row.isLoading = true }
                guard !row.items.isEmpty || row.isLoading || row.failure != nil else { continue }
                available.append(Self(
                    choice: HomeRowChoice(serverRow: row.definition), source: .library(row.row)
                ))
            }
        }
        for var row in content.collectionRows {
            guard let definition = visibility.collectionSections.first(where: {
                $0.id == row.definition.id && $0.sources == row.definition.sources && $0.query == row.definition.query
            }), definition.sources.contains(where: { $0.libraryKey.map(visibility.isEnabled) != false }) else { continue }
            row.definition = definition
            row = row.resolving(home: [
                .continueWatching: content.continueWatching,
                .comingSoon: upcoming.sourceItems(for: .comingSoon, visibility: visibility),
                .upcoming: upcoming.sourceItems(for: .upcoming, visibility: visibility),
                .watchlist: content.watchlist,
                .recentlyAdded: HomeRecentlyAddedPolicy.items(
                    content.recentlyAddedCandidates ?? content.latest,
                    hideWatched: visibility.hideWatchedRecentlyAdded, limit: .max
                )
            ], visibility: visibility, serverInfo: serverInfo, identitySources: identitySources)
            if !definition.sources.contains(where: \.isAccountWideHistory) {
                row.items = row.items.filter { $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled) }
            }
            let awaitingReleases = fallbacks.upcoming == .loading && definition.sources.contains {
                $0.home == .upcoming || $0.home == .comingSoon
            }
            if (fallbacks.loadingSections || awaitingReleases), row.items.isEmpty, row.failure == nil {
                row.isLoading = true
            }
            available.append(Self(
                choice: HomeRowChoice(collectionSection: definition), source: .library(row.row)
            ))
        }
        available += rows.filter { $0.kind == .libraries }.compactMap(entry)
        for issue in content.sectionIssues where visibility.isHomeRowVisible(issue.choice) {
            if let key = issue.choice.id.libraryKey, !visibility.isEnabled(key) { continue }
            if let source = issue.choice.serverRow, let library = source.section.libraryID,
               !visibility.isEnabled("\(source.accountID):\(library)") { continue }
            if let section = issue.choice.collectionSection {
                guard visibility.collectionSections.contains(where: {
                    $0.id == section.id && $0.sources == section.sources
                }), section.sources.contains(where: { $0.libraryKey.map(visibility.isEnabled) != false }) else { continue }
            }
            // Keep usable cached/partial content visible; its diagnostic remains in the editor.
            var browseItem: MediaItem?
            var style: LibrarySection.Style = issue.choice.collectionSection?.cardStyle == .landscape
                || issue.choice.collectionSection?.cardStyle == .featured
                || issue.choice.serverRow?.section.kind == .nextUp
                || issue.choice.id.libraryKind == .nextUp ? .landscape : .poster
            var collectionCardStyle = issue.choice.collectionSection?.cardStyle
            if let existing = available.first(where: { $0.id == issue.id }) {
                switch existing.source {
                case let .home(row):
                    if !row.items.isEmpty || !row.libraries.isEmpty || row.loadingPlaceholderCount > 0 { continue }
                case let .library(row):
                    if !row.section.items.isEmpty || row.isLoading { continue }
                    browseItem = row.browseItem
                    style = row.section.style
                    collectionCardStyle = row.collectionCardStyle
                case .liveTV, .releases: continue
                }
            }
            available.removeAll { $0.id == issue.id }
            if issue.reason == .empty,
               !showsEmptySectionMessages || visibility.dismissedEmptyHomeRows.contains(issue.id) {
                continue
            }
            available.append(Self.status(issue, style: style, browseItem: browseItem, collectionCardStyle: collectionCardStyle))
        }
        let byID = Dictionary(available.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = visibility.presentedRowOrder(visibility.rowSections(choices: available.map(\.choice)).enabled)
        return ordered.compactMap { byID[$0] }.map { entry in
            let name = visibility.homeRowName(for: entry.id)
            let choice = name.map { entry.choice.renamed(to: $0) } ?? entry.choice
            let appearance = choice.collectionSection != nil ? entry.appearance : visibility.homeRowAppearance(for: entry.id)
            switch entry.source {
            case var .home(row):
                row.customTitle = name
                row.layoutOverride = appearance.style
                return Self(choice: choice, source: .home(row), appearance: appearance)
            case .liveTV, .releases:
                return Self(choice: choice, source: entry.source, appearance: appearance)
            case let .library(row):
                var section = row.section.resolvingCollectionCovers(presentation.collectionCoverLayout(
                    at: LibraryPresentationSettings.collectionCoverAddress(for: entry.id)
                ))
                if let name {
                    section = LibrarySection(
                        id: section.id, title: name, style: section.style, items: section.items,
                        isHomeDefault: section.isHomeDefault, isLegacyHomeDefault: section.isLegacyHomeDefault,
                        browseID: section.browseID, hasMore: section.hasMore
                    )
                }
                let issue = row.issue.map {
                    HomeSectionIssue(
                        choice: choice, reason: $0.reason, serverName: $0.serverName, providerKind: $0.providerKind
                    )
                }
                return Self(choice: choice, source: .library(.init(
                    section: section,
                    isLoading: row.isLoading, failure: row.failure, browseItem: row.browseItem,
                    issue: issue, collectionCardStyle: appearance.style ?? row.collectionCardStyle
                )), appearance: appearance)
            }
        }
    }

    private static func status(
        _ issue: HomeSectionIssue, style: LibrarySection.Style = .poster,
        browseItem: MediaItem? = nil, collectionCardStyle: CollectionSection.CardStyle? = nil
    ) -> Self {
        Self(choice: issue.choice, source: .library(.init(
            section: LibrarySection(
                id: issue.id.presentationID, title: issue.choice.title,
                localizedTitle: issue.choice.localizedTitle, style: style, items: []
            ),
            isLoading: false, failure: nil, browseItem: browseItem, issue: issue,
            collectionCardStyle: collectionCardStyle
        )))
    }
}
