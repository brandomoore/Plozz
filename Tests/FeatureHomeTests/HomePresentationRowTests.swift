import XCTest
import CoreModels
@testable import FeatureHomeCore

final class HomePresentationRowTests: XCTestCase {
    func testWatchedFilterUsesOverflowWithoutChangingHeroOrOtherRows() throws {
        let items = (0..<80).map {
            MediaItem(id: "\($0)", title: "Movie \($0)", kind: .movie, isPlayed: $0 < 30)
        }
        let content = HomeViewModel.Content(
            continueWatching: [items[0]], latest: Array(items.prefix(20)), watchlist: [items[1]],
            recentlyAddedCandidates: items
        )
        let raw = HomeRow.rows(for: content, isLibraryVisible: { _ in true })
        var visibility = HomeLibraryVisibility(hideWatchedRecentlyAdded: true)
        func recent(_ rows: [HomePresentationRow]) -> [MediaItem] {
            guard case let .home(row) = rows.first(where: { $0.id == .global(.recentlyAdded) })?.source else { return [] }
            return row.items
        }
        let filtered = HomePresentationRow.resolve(rows: raw, content: content, visibility: visibility)
        XCTAssertEqual(recent(filtered).map(\.id), (30..<50).map(String.init))
        XCTAssertEqual(filtered.map(\.id), [.global(.continueWatching), .global(.watchlist), .global(.recentlyAdded)])
        XCTAssertEqual(content.latest.map(\.id), (0..<20).map(String.init))
        visibility.hideWatchedRecentlyAdded = false
        XCTAssertEqual(recent(HomePresentationRow.resolve(
            rows: raw, content: content, visibility: visibility
        )).map(\.id), (0..<20).map(String.init))
        let restored = try JSONDecoder().decode(HomeViewModel.Content.self, from: JSONEncoder().encode(content))
        XCTAssertEqual(restored.recentlyAddedCandidates, items)
    }

    func testAllWatchedRecentRowsDisappearButRecommendationsRemain() {
        let source = library("a")
        let played = MediaItem(id: "done", title: "Done", kind: .movie, isPlayed: true)
        let recent = HomeServerRowDefinition(
            accountID: "a", serverName: "Server", providerKind: .silo,
            section: .init(id: "recent", kind: .recentlyAdded)
        )
        let picks = HomeServerRowDefinition(
            accountID: "a", serverName: "Server", providerKind: .silo,
            section: .init(id: "picks", kind: .recommendations)
        )
        let content = HomeViewModel.Content(
            latest: [played], libraries: [source],
            librarySections: [.init(library: source, sections: [
                .init(id: "recentlyAdded", title: "Recent", items: [played])
            ])],
            serverRows: [.init(definition: recent, items: [played]), .init(definition: picks, items: [played])]
        )
        let visibility = HomeLibraryVisibility(
            rowCustomization: .init(defaults: .custom, shown: [
                .global(.recentlyAdded), .library(source.key, kind: .recentlyAdded), recent.id, picks.id
            ], serverRows: [recent, picks]), hideWatchedRecentlyAdded: true
        )
        let rows = HomePresentationRow.resolve(
            rows: HomeRow.rows(for: content, isLibraryVisible: { _ in true }),
            content: content, visibility: visibility
        )
        XCTAssertEqual(rows.map(\.id), [picks.id])
    }

    func testBothPresetsPutLibrariesLastInHomeAndTheArrangerWithLiveAndFallbackRows() {
        let source = library("a")
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie)
        let section = LibrarySection(id: "recentlyAdded", title: "Latest", items: [item])
        let content = HomeViewModel.Content(
            continueWatching: [item], latest: [item], watchlist: [item], libraries: [source],
            librarySections: [.init(library: source, sections: [section])]
        )
        let card = HomeLiveTVChannel(
            route: .init(
                profileID: "profile", channelID: "news", sourceID: "source",
                sourceAuthorizationID: "approval", serverAuthorizationID: "servers"
            ), name: "News", sourceName: "Source", number: 1
        )
        let snapshot = HomeLiveTVSnapshot(recentChannels: [], channels: [card])
        let upcoming = UpcomingRelease(
            id: "release", titleKey: "movie", item: item, date: Date(timeIntervalSince1970: 0),
            datePrecision: .dateOnly, kind: .digital, interests: [.watchlist]
        )
        let weekly = UpcomingRelease(
            id: "weekly", titleKey: "series", item: MediaItem(id: "series", title: "Show", kind: .series),
            date: upcoming.date, datePrecision: .dateOnly, kind: .episode, interests: [.watching]
        )
        let releases = UpcomingHomeReleases([weekly, upcoming], now: upcoming.date)
        for preset: HomeRowCustomization.Defaults in [.matchServer, .combined] {
            var customization = HomeRowCustomization(defaults: preset)
            if preset == .matchServer {
                customization.resolvedDefaults = .init(
                    mode: .combined, order: HomeRowChoice.shared.map(\.id), fallbackAccountIDs: ["a"]
                )
            }
            let visibility = HomeLibraryVisibility(rowCustomization: customization)
            let home = HomeRow.rows(
                for: content, isLibraryVisible: visibility.isEnabled,
                isGlobalRowEnabled: visibility.isGlobalRowEnabled
            )
            let presented = HomePresentationRow.resolve(
                rows: home, content: content, visibility: visibility, liveTV: snapshot, upcoming: releases
            )
            let arranged = visibility.rowSections(
                choices: HomeRowChoice.shared + HomeRowChoice.baseRows(for: source)
            ).enabled
            guard case let .releases(mixed) = presented.first(where: { $0.id == .global(.upcoming) })?.source
            else { return XCTFail("The combined release row must be presented") }
            XCTAssertEqual(mixed, [upcoming, weekly])
            XCTAssertFalse(presented.contains { $0.id == .global(.comingSoon) })
            XCTAssertEqual(presented.map(\.id), arranged)
            XCTAssertEqual(presented.last?.id, .libraries)
            XCTAssertTrue(presented.contains { $0.id == .liveTV })
        }
    }

    func testNamedUpcomingCopyRendersIndependentlyWhenOriginalIsHidden() throws {
        let date = Date()
        let movie = UpcomingRelease(id: "digital", titleKey: "film", item: .init(id: "film", title: "Film", kind: .movie),
                                    date: date, datePrecision: .dateOnly, kind: .digital, interests: [.requested])
        let episode = UpcomingRelease(id: "weekly", titleKey: "show", item: .init(id: "show", title: "Show", kind: .series),
                                      date: date, datePrecision: .dateOnly, kind: .episode, interests: [.watching])
        let feed = UpcomingHomeReleases([movie, episode], now: date)
        let copy = HomeRowID.upcomingCopy(UUID())
        let original = HomeRowID.global(.upcoming)
        var settings = HomeLibraryVisibility(rowCustomization: .init(defaults: .custom, order: [copy, original], shown: [copy]))
        settings.setUpcomingCategories([.otherEpisodes], for: original)
        settings.setUpcomingCategories([.movies], for: copy)
        settings.setHomeRowName("Movie nights", for: copy)
        func rows() -> [HomePresentationRow] {
            HomePresentationRow.resolve(rows: [], content: .init(), visibility: settings, upcoming: feed)
        }
        XCTAssertEqual(rows().map(\.id), [copy, original])
        XCTAssertEqual(rows().map(\.source), [.releases([movie]), .releases([episode])])
        settings = try HomeSectionCatalog(libraries: []).settingVisible(false, id: original, in: settings)
        XCTAssertEqual(rows().map(\.choice.title), ["Movie nights"])
        XCTAssertEqual(rows().map(\.source), [.releases([movie])])
    }

    func testRetainedNativeRowsImmediatelyHonorDisabledLibraryAndItemVisibility() {
        let scoped = HomeServerRowDefinition(
            accountID: "a", serverName: "Server", providerKind: .plex,
            section: .init(id: "scoped", kind: .recommendations, libraryID: "disabled")
        )
        let unscoped = HomeServerRowDefinition(
            accountID: "a", serverName: "Server", providerKind: .plex,
            section: .init(id: "unscoped", kind: .recommendations)
        )
        let hidden = MediaItem(id: "hidden", title: "Hidden", kind: .movie)
            .taggingSource("a").taggingLibrary("disabled")
        let shown = MediaItem(id: "shown", title: "Shown", kind: .movie)
            .taggingSource("a").taggingLibrary("enabled")
        let visibility = HomeLibraryVisibility(
            disabledKeys: ["a:disabled"],
            rowCustomization: .init(defaults: .custom, shown: [scoped.id, unscoped.id])
        )
        for failure: AppError? in [nil, .serverUnreachable] {
            let content = HomeViewModel.Content(serverRows: [
                .init(definition: scoped, items: [hidden], isLoading: failure == nil, failure: failure),
                .init(definition: unscoped, items: [hidden, shown], isLoading: failure == nil, failure: failure)
            ])
            let rows = HomePresentationRow.resolve(rows: [], content: content, visibility: visibility)
            XCTAssertEqual(rows.map(\.id), [unscoped.id])
            guard case let .library(row) = rows.first?.source else { return XCTFail("Missing retained row") }
            XCTAssertEqual(row.section.items.map(\.id), ["shown"])
            XCTAssertFalse(row.isLoading, "Retained usable cards must remain interactive during refresh.")
            XCTAssertNil(row.failure, "Refresh diagnostics must not replace retained usable cards.")
            XCTAssertEqual(row.isPending, failure == nil)
            XCTAssertEqual(row.refreshFailure, failure)
            XCTAssertEqual(content.serverRows[1].isLoading, failure == nil)
            XCTAssertEqual(content.serverRows[1].failure, failure)
        }
        let allHidden = HomeViewModel.Content(serverRows: [.init(definition: unscoped, items: [hidden])])
        XCTAssertTrue(HomePresentationRow.resolve(rows: [], content: allHidden, visibility: visibility).isEmpty)
    }

    func testLiveOnlyHomeUsesTypedRowsAndIndependentVisibility() {
        let card = HomeLiveTVChannel(
            route: .init(
                profileID: "profile", channelID: "live", sourceID: "playlist",
                sourceAuthorizationID: "approval", serverAuthorizationID: "servers"
            ), name: "News", sourceName: "Playlist", number: 1
        )
        let snapshot = HomeLiveTVSnapshot(recentChannels: [card], channels: [card])
        let order: [HomeRowID] = [.liveTV, .global(.continueWatching)]
        let visibility = HomeLibraryVisibility(rowCustomization: .init(order: order, shown: Set(order)))
        let rows = HomePresentationRow.resolve(rows: [], content: .init(), visibility: visibility, liveTV: snapshot)
        XCTAssertEqual(rows.map(\.id), [.liveTV])
        guard case .liveTV(let channels) = rows.first?.source else {
            return XCTFail("Expected the dedicated Live TV row only")
        }
        XCTAssertEqual(channels, [card])
        if case .loaded = HomePresentationRow.displayState(.empty, liveTV: snapshot, visibility: visibility) {
        } else { XCTFail("Cached Live TV can populate an otherwise empty Home.") }

        let hidden = HomeLibraryVisibility(rowCustomization: .init(order: order, hidden: Set(order)))
        XCTAssertFalse(HomePresentationRow.hasLiveTVRows(snapshot, visibility: hidden))
        let noRecent = HomeLibraryVisibility(rowCustomization: .init(
            order: order, hidden: [.global(.continueWatching)], shown: [.liveTV]
        ))
        XCTAssertEqual(
            HomePresentationRow.resolve(rows: [], content: .init(), visibility: noRecent, liveTV: snapshot).map(\.id),
            [.liveTV]
        )
        let noLiveTV = HomeLibraryVisibility(rowCustomization: .init(
            order: order, hidden: [.liveTV], shown: [.global(.continueWatching)]
        ))
        XCTAssertFalse(HomePresentationRow.hasLiveTVRows(snapshot, visibility: noLiveTV))
        if case .empty = HomePresentationRow.displayState(.empty, liveTV: snapshot, visibility: noLiveTV) {
        } else { XCTFail("Recent channels must not populate Continue Watching when Live TV is hidden.") }
    }

    func testCachedRecentChannelsDoNotCreateContinueWatchingWithoutALiveTVRow() {
        let card = HomeLiveTVChannel(
            route: .init(
                profileID: "profile", channelID: "live", sourceID: "playlist",
                sourceAuthorizationID: "approval", serverAuthorizationID: "servers"
            ), name: "News", sourceName: "Playlist", number: 1
        )
        let snapshot = HomeLiveTVSnapshot(recentChannels: [card])
        XCTAssertFalse(HomePresentationRow.hasLiveTVRows(snapshot, visibility: .default))
        XCTAssertTrue(HomePresentationRow.resolve(
            rows: [], content: .init(), visibility: .default, liveTV: snapshot
        ).isEmpty)
        let movie = MediaItem(id: "movie", title: "Resume Movie", kind: .movie, resumePosition: 180)
        let content = HomeViewModel.Content(continueWatching: [movie])
        let rows = HomePresentationRow.resolve(
            rows: HomeRow.rows(for: content, isLibraryVisible: { _ in true }),
            content: content, visibility: .default, liveTV: snapshot
        )
        XCTAssertEqual(rows.map(\.id), [.global(.continueWatching)])
        guard case let .home(row) = rows.first?.source else { return XCTFail("Missing movie history") }
        XCTAssertEqual(row.items, [movie])
        XCTAssertEqual(snapshot.recentChannels, [card], "Presentation must not erase channel history.")
    }

    func testRecentChannelsDoNotMaskContinueWatchingFailure() throws {
        let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.continueWatching) })
        let issue = HomeSectionIssue(choice: choice, reason: .failed(.serverUnreachable))
        var content = HomeViewModel.Content()
        content.sectionIssues = [issue]
        let channel = HomeLiveTVChannel(
            route: .init(
                profileID: "profile", channelID: "live", sourceID: "playlist",
                sourceAuthorizationID: "approval", serverAuthorizationID: "servers"
            ), name: "News", sourceName: "Playlist", number: 1
        )
        let rows = HomePresentationRow.resolve(
            rows: [HomeRow(kind: .continueWatching, failure: .serverUnreachable)],
            content: content, visibility: .default,
            liveTV: .init(recentChannels: [channel])
        )
        guard case let .library(row) = rows.first?.source else {
            return XCTFail("Keep the real Continue Watching failure, not an empty live-channel row.")
        }
        XCTAssertEqual(row.issue, issue)
    }

    func testEmptyNativeAudioRowDisappearsEvenWhenItsSavedDefinitionIsShown() {
        let definition = HomeServerRowDefinition(
            accountID: "a", serverName: "Server", providerKind: .emby,
            section: .init(id: "emby:listening", kind: .recommendations, title: "Continue Listening")
        )
        let visibility = HomeLibraryVisibility(rowCustomization: .init(
            defaults: .custom, order: [definition.id], shown: [definition.id]
        ))
        let staleVideo = MediaItem(id: "movie", title: "Movie", kind: .movie).taggingSource("a")
        let before = HomeViewModel.Content(serverRows: [.init(definition: definition, items: [staleVideo])])
        XCTAssertEqual(
            HomePresentationRow.resolve(rows: [], content: before, visibility: visibility).map(\.id),
            [definition.id]
        )
        let refreshed = HomeViewModel.Content(serverRows: [.init(definition: definition, items: [])])
        XCTAssertTrue(
            HomePresentationRow.resolve(rows: [], content: refreshed, visibility: visibility).isEmpty,
            "A saved native-row preference must not preserve an empty heading after refresh."
        )
    }

    private func library(_ account: String) -> AggregatedLibrary {
        AggregatedLibrary(
            accountID: account, accountName: account, serverName: "Server",
            providerKind: .emby, library: MediaLibrary(id: "movies", title: "Movies", kind: .movie)
        )
    }

    func testEveryLayoutReceivesOneOrderedAndFilteredRowList() {
        let a = library("a")
        let b = library("b")
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie)
        let sections = [
            HomeLibrarySectionGroup(library: a, sections: [
                LibrarySection(id: "recentlyAdded", title: "Latest A", items: [item]),
                LibrarySection(id: "hidden", title: "Hidden", items: [item], isHomeDefault: false)
            ]),
            HomeLibrarySectionGroup(library: b, sections: [
                LibrarySection(id: "recentlyAdded", title: "Latest B", items: [item])
            ])
        ]
        let content = HomeViewModel.Content(
            continueWatching: [item], latest: [item], watchlist: [item], libraries: [a, b],
            mergeLibraries: false, librarySections: sections
        )
        let order: [HomeRowID] = [
            .library(b.key, kind: .recentlyAdded), .global(.watchlist),
            .library(a.key, kind: .recentlyAdded), .global(.continueWatching), .libraries
        ]
        let visibility = HomeLibraryVisibility(rowCustomization: .init(order: order))
        let rows = HomeRow.rows(for: content, isLibraryVisible: visibility.isEnabled,
                                isGlobalRowEnabled: visibility.isGlobalRowEnabled)
        let resolved = HomePresentationRow.resolve(rows: rows, content: content, visibility: visibility)
        XCTAssertEqual(resolved.map(\.id), order)
        XCTAssertEqual(Set(resolved.map(\.id)).count, resolved.count)
    }

    func testAllRowsCanStayHiddenIncludingLibraries() {
        let source = library("a")
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie)
        let content = HomeViewModel.Content(
            continueWatching: [item], latest: [item], watchlist: [item], libraries: [source],
            librarySections: [.init(library: source, sections: [
                LibrarySection(id: "recentlyAdded", title: "Latest", items: [item])
            ])]
        )
        let choices = HomeRowChoice.shared + HomeRowChoice.baseRows(for: source)
        let visibility = HomeLibraryVisibility(
            rowCustomization: .init(hidden: Set(choices.map(\.id)))
        )
        let rows = HomeRow.rows(for: content, isLibraryVisible: visibility.isEnabled)
        XCTAssertTrue(HomePresentationRow.resolve(rows: rows, content: content, visibility: visibility).isEmpty)
    }

    func testSelectedRecommendationKeepsItsOrderedSlotWhileLoadingAndFailing() {
        let source = library("a")
        let id = HomeRowID.library(key: source.key, section: "selected")
        let visibility = HomeLibraryVisibility(rowCustomization: .init(order: [id, .libraries], shown: [id]))
        for failure: AppError? in [nil, .serverUnreachable] {
            let content = HomeViewModel.Content(
                libraries: [source], librarySections: [
                    .init(library: source, sections: [],
                          loadingRows: failure == nil ? [.hubs] : [],
                          failures: failure.map { [.hubs: $0] } ?? [:])
                ]
            )
            let rows = HomeRow.rows(for: content, isLibraryVisible: visibility.isEnabled)
            let result = HomePresentationRow.resolve(rows: rows, content: content, visibility: visibility)
            XCTAssertEqual(result.map(\.id), [id, .libraries])
            guard case let .library(row) = result.first?.source else {
                return XCTFail("Expected the selected recommendation's loading/error slot")
            }
            XCTAssertEqual(row.failure, failure)
            XCTAssertEqual(row.isLoading, failure == nil)
        }
    }

    func testNextUpAndLatestRetainTheirOrderAsEitherFeedCompletes() {
        let source = library("a")
        let item = MediaItem(id: "episode", title: "Episode", kind: .episode)
        for loaded in [Set<String>(), ["nextUp"], ["recentlyAdded"], ["nextUp", "recentlyAdded"]] {
            let group = HomeLibrarySectionGroup(
                library: source,
                sections: ["recentlyAdded", "nextUp"].filter(loaded.contains).map {
                    LibrarySection(id: $0, title: $0, items: [item])
                },
                loadingRows: Set([LibraryHomeRowKind.nextUp, .recentlyAdded].filter {
                    !loaded.contains($0.rawValue)
                })
            )
            XCTAssertEqual(group.rows.map(\.id), ["nextUp", "recentlyAdded"])
        }
    }

    func testMergeSuppressesCachedNativeAndLibraryNextUpRowsIncludingPlaceholders() {
        let source = library("a")
        let native = HomeServerRowDefinition(
            accountID: source.accountID, serverName: source.serverName, providerKind: .jellyfin,
            section: .init(id: "native-next", kind: .nextUp)
        )
        let item = MediaItem(id: "resume", title: "Resume", kind: .episode, resumePosition: 60)
        var visibility = HomeLibraryVisibility(
            rowCustomization: .init(
                defaults: .provider, shown: [native.id], serverRows: [native]
            ),
            mergeNextUpIntoContinueWatching: true
        )
        for loading in [false, true] {
            let content = HomeViewModel.Content(
                continueWatching: [item], libraries: [source],
                librarySections: [.init(
                    library: source,
                    sections: loading ? [] : [.init(id: "nextUp", title: "Next Up", items: [item])],
                    loadingRows: loading ? [.nextUp] : []
                )],
                serverRows: [.init(definition: native, items: loading ? [] : [item], isLoading: loading)]
            )
            let rows = HomeRow.rows(for: content, isLibraryVisible: visibility.isEnabled)
            let merged = HomePresentationRow.resolve(rows: rows, content: content, visibility: visibility)
            XCTAssertTrue(merged.contains { $0.id == .global(.continueWatching) })
            XCTAssertFalse(merged.contains { $0.id == native.id || $0.id.libraryKind == .nextUp })
            visibility.mergeNextUpIntoContinueWatching = false
            let separate = HomePresentationRow.resolve(rows: rows, content: content, visibility: visibility)
            XCTAssertTrue(separate.contains { $0.id == native.id })
            XCTAssertTrue(separate.contains { $0.id.libraryKind == .nextUp })
            visibility.mergeNextUpIntoContinueWatching = true
        }
    }
}
