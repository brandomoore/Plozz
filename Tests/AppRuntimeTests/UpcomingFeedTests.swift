import CoreModels
import FeatureHomeCore
import Foundation
import MetadataKit
import ProviderJellyfin
@testable import TestSupportNetworking
@testable import TestSupportPerformance
import XCTest

@testable import AppRuntime

@MainActor
final class UpcomingFeedTests: XCTestCase {
    private static let day = Date(timeIntervalSince1970: 1_900_000_000)
    private static let interval = DateInterval(start: day.addingTimeInterval(-86_400), duration: 10 * 86_400)

    private static func episode() -> UpcomingEpisode {
        .init(
            seriesIdentity: .external(source: "tvmaze", value: "42"),
            seasonNumber: 2, episodeNumber: 1, airDate: day,
            datePrecision: .dateOnly, source: .tvmaze, refreshedAt: day
        )
    }

    func testDroppedShowsLeaveUpcomingAndWatchHistoryOnly() throws {
        let suite = "UpcomingFeedTests.dropped.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dropped = DroppedShowsModel(defaults: defaults)
        let silo = MediaItem(id: "silo", title: "Silo", kind: .series, providerIDs: ["Tvdb": "1"])
        let severance = MediaItem(id: "severance", title: "Severance", kind: .series, providerIDs: ["Tvdb": "2"])
        dropped.setDropped(true, for: silo)
        let model = UpcomingFeedModel(defaults: defaults)
        model.droppedShows = dropped
        func release(_ item: MediaItem) -> UpcomingRelease {
            UpcomingRelease(id: item.id, titleKey: item.title, item: item, date: Self.day, datePrecision: .dateOnly,
                            kind: .episode, interests: [.watching], episodes: [Self.episode()])
        }
        XCTAssertEqual(model.excludingDroppedShows([release(silo), release(severance)]).map(\.id), ["severance"])

        func episode(_ id: String, series: String) -> MediaItem {
            MediaItem(id: id, title: id, kind: .episode, seriesID: series, providerIDs: ["SeriesTvdb": series == "silo" ? "1" : "2"])
        }
        let content = HomeContent(
            continueWatching: [episode("silo-e1", series: "silo"), episode("severance-e1", series: "severance")],
            latest: [episode("silo-e2", series: "silo")]
        ).excludingDroppedShows(dropped.isDropped)
        XCTAssertEqual(content.continueWatching.map(\.id), ["severance-e1"])
        XCTAssertEqual(content.latest.map(\.id), ["silo-e2"], "Dropped shows stay in the library rows")
    }

    func testVideoSourcesIncludeCaughtUpShowsBeyondFirstPageButNotUnwatchedLibrary() async throws {
        for kind: ProviderKind in [.jellyfin, .plex, .iptv] {
            var watched = MediaItem(id: "returning", title: "Returning", kind: .series, providerIDs: ["Tvmaze": "42"])
            watched.hasBeenPlayed = true
            let unwatched = (0..<200).map { MediaItem(id: "unwatched-\($0)", title: "Unwatched", kind: .series) }
            let provider = UpcomingFixtureProvider(kind: kind, items: unwatched + [watched])
            let account = ResolvedAccount(account: Account(id: "account", from: provider.session), provider: provider)
            let episode = Self.episode()
            let result = try await UpcomingFeedLoader.load(
                accounts: [account], watchlist: [], regionCode: "US", interval: Self.interval,
                requestedTitles: { [] }, isCurrent: { true },
                schedule: { _, _ in [episode] },
                movieAvailability: { _, region in .init(regionCode: region) }
            )
            XCTAssertEqual(result.releases.map(\.item.id), ["returning"])
            XCTAssertEqual(result.releases.first?.item.sourceAccountID, "account")
            let pages = await provider.pages
            let playbackReads = await provider.playbackReads
            XCTAssertEqual(pages, [0, 200])
            XCTAssertEqual(playbackReads, 0)
            XCTAssertEqual(result.failedSourceCount, 0)
        }
    }

    func testPerformanceTrackerUpcomingRefresh() async throws {
        try PerformanceProbe.requireEnabled()
        let catalog = (1...10_000).map { id in
            MediaItem(id: String(id), title: "Series \(id)", kind: .series,
                      providerIDs: ["Tvdb": String(id)], libraryID: "shows")
        }
        let store = IdentityIndexSnapshotStore(.init(byIdentity: Dictionary(uniqueKeysWithValues: catalog.map {
            (MediaIdentity.external(source: "tvdb", value: $0.id),
             [IndexedSource(accountID: "account", itemID: $0.id, libraryID: "shows", kind: .series)])
        })))
        func snapshot(_ count: Int) throws -> TrackerHistorySnapshot {
            let facts = try (0..<count).map { id in
                let episode = id / 100 + 1
                let series = String(id % 100 + 1)
                return try TrackerHistoryObservation(
                    recordID: String(id), kind: .episode,
                    identities: [.external(source: "series-tvdb:s1e\(episode)", value: series),
                                 .external(source: "series-trakt:s1e\(episode)", value: series)],
                    season: 1, episode: episode, fact: .watched(at: nil)
                )
            }
            return try .init(trackerID: "trakt", connectionID: "viewer", observations: facts, expectedCount: count)
        }
        let original = try snapshot(10_000)
        let updated = try snapshot(10_001)
        let episode = Self.episode()
        try await PerformanceProbe.measure(self, scenario: "tracker-upcoming-refresh") {
            let history = TrackerWatchHistory(enabled: true)
            history.libraryIndex = store
            let available = (100...102).map {
                MediaItem(id: "episode-\($0)", title: "Episode", kind: .episode, seasonNumber: 1,
                          episodeNumber: $0, seriesID: "1", runtime: 600)
            }
            let provider = UpcomingFixtureProvider(kind: .plex, items: catalog, children: ["1": available], history: history)
            let account = ResolvedAccount(account: Account(id: "account", from: provider.session), provider: provider)
            var releases = 0
            for (snapshot, next) in [(original, 101), (original, 101), (updated, 102)] {
                if history.observations.count != snapshot.observations.count { history.install(.init([snapshot])) }
                let home = await HomeAggregator(globalRows: [.continueWatching]).content(from: [account])
                XCTAssertEqual(home.continueWatching.compactMap(\.episodeNumber), [next])
                let result = try await UpcomingFeedLoader.load(
                    accounts: [account], watchlist: [], regionCode: nil, interval: Self.interval,
                    now: Self.interval.start, requestedTitles: { [] }, isCurrent: { true }, schedule: { _, _ in [episode] }
                )
                XCTAssertEqual(result.failedSourceCount, 0)
                XCTAssertEqual(Set(result.releases.map(\.item.id)), Set((1...100).map(String.init)))
                let row = UpcomingHomeReleases(result.releases, continuingEpisodes: home.continueWatching,
                                               now: Self.interval.start, limit: 100)
                XCTAssertEqual(Set(row.upcoming.map(\.item.id)), Set((2...100).map(String.init)))
                releases += result.releases.count
            }
            return await ["catalogPages": provider.pages.count, "titleBatches": provider.batches,
                          "rosters": provider.childReads, "releases": releases]
        }
    }

    func testTrackerUpcomingRechecksMatchesAndDiscoversNewInterestsAndViewers() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let titles = (1...401).map {
            MediaItem(id: String($0), title: "Series \($0)", kind: .series,
                      providerIDs: ["Tvdb": String($0)], libraryID: "shows")
        }
        let provider = UpcomingFixtureProvider(kind: .plex, items: titles, history: history)
        let source = Account(id: "account", from: provider.session)
        let episode = Self.episode()
        func load(_ id: String, count: Int, viewer: String = "first") async throws -> [String] {
            let watch = try TrackerHistoryObservation(recordID: "event", kind: .series,
                identities: [.external(source: "tvdb", value: id), .external(source: "trakt", value: id)],
                fact: .episodeCount(watched: count, repeats: nil))
            history.install(try .init([.init(trackerID: "simkl", connectionID: "viewer", observations: [watch], expectedCount: 1)]))
            let result = try await UpcomingFeedLoader.load(
                accounts: [.init(account: source, provider: provider, plexHomeUserID: viewer)],
                watchlist: [], regionCode: nil, interval: Self.interval, now: Self.interval.end,
                requestedTitles: { [] }, isCurrent: { true }, schedule: { _, _ in [episode] }
            )
            XCTAssertEqual(result.failedSourceCount, 0)
            return result.releases.map(\.item.id)
        }
        let original = try await load("401", count: 1)
        let removed = try await load("401", count: 0)
        let added = try await load("400", count: 1)
        let switched = try await load("400", count: 2, viewer: "second")
        XCTAssertEqual(original, ["401"])
        XCTAssertTrue(removed.isEmpty)
        XCTAssertEqual(added, ["400"])
        XCTAssertEqual(switched, ["400"])
        let pages = await provider.pages
        let batches = await provider.batches
        XCTAssertEqual(pages, Array(repeating: [0, 200, 400], count: 3).flatMap { $0 })
        XCTAssertEqual(batches, 1)
    }

    func testTrackerUpcomingDiscoversMissingShowsAndRejectsStaleAndDeniedMatches() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let store = IdentityIndexSnapshotStore()
        history.libraryIndex = store
        let watches = try ["1", "2"].map {
            try TrackerHistoryObservation(recordID: $0, kind: .series, identities: [.external(source: "tvdb", value: $0)],
                                          fact: .episodeCount(watched: 1, repeats: nil))
        }
        history.install(try .init([.init(trackerID: "simkl", connectionID: "viewer", observations: watches, expectedCount: 2)]))
        let titles = (1...12).map {
            MediaItem(id: String($0), title: "Series \($0)", kind: .series,
                      providerIDs: ["Tvdb": String($0)], libraryID: "shows")
        }
        let initial = UpcomingFixtureProvider(kind: .emby, items: titles.filter { $0.id != "2" }, history: history)
        let source = Account(id: "account", from: initial.session)
        let episode = Self.episode()
        func load(_ provider: UpcomingFixtureProvider) async throws -> UpcomingFeedSnapshot {
            try await UpcomingFeedLoader.load(
                accounts: [.init(account: source, provider: provider)], watchlist: [], regionCode: nil,
                interval: Self.interval, now: Self.interval.end, requestedTitles: { [] },
                isCurrent: { true }, schedule: { _, _ in [episode] }
            )
        }
        let first = try await load(initial)
        XCTAssertEqual(first.releases.map(\.item.id), ["1"])
        let expanded = UpcomingFixtureProvider(kind: .emby, items: titles, history: history)
        let both = try await load(expanded)
        XCTAssertEqual(Set(both.releases.map(\.item.id)), ["1", "2"])
        var changed = titles
        changed[0].id = "replacement"
        let replaced = UpcomingFixtureProvider(kind: .emby, items: changed, history: history)
        let refreshed = try await load(replaced)
        XCTAssertEqual(Set(refreshed.releases.map(\.item.id)), ["replacement", "2"])
        let batches = await replaced.batches
        XCTAssertEqual(batches, 1)
        let denied = UpcomingFixtureProvider(kind: .emby, items: changed, history: history, denyBatch: true)
        let revoked = try await load(denied)
        XCTAssertTrue(revoked.releases.isEmpty)
        XCTAssertEqual(revoked.failedAccountIDs, ["account"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = UpcomingFeedCache(directory: directory)
        let model = UpcomingFeedModel(cache: cache)
        await model.refresh(scope: "viewer", namespace: nil, cacheScope: "viewer", isCurrent: { true }) { refreshed }
        XCTAssertEqual(model.visibleReleases.count, 2)
        await model.refresh(scope: "viewer", namespace: nil, force: true, cacheScope: "viewer", isCurrent: { true }) { revoked }
        XCTAssertTrue(model.visibleReleases.isEmpty)
        XCTAssertTrue(model.homeReleases(now: Self.day).upcoming.isEmpty)
        let cached = await cache.load(scope: "viewer", namespace: nil)
        XCTAssertTrue(try XCTUnwrap(cached).releases.isEmpty)
        let pages = await denied.pages
        XCTAssertTrue(pages.isEmpty)
        store.update(.empty)
        let reindexed = try await load(denied)
        XCTAssertEqual(Set(reindexed.releases.map(\.item.id)), ["replacement", "2"])
        let rescanned = await denied.pages
        XCTAssertEqual(rescanned, [0])
    }

    private func upcomingEvents(refresh: UUID? = nil) throws -> [[String: Any]] {
        let scope = DiagnosticExportScope()
        let data = try JSONEncoder().encode(LibraryDiagnosticJournal.shared.export(scope: scope))
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let timeline = try XCTUnwrap(report["upcoming"] as? [String: Any])
        let entries = try XCTUnwrap(timeline["entries"] as? [[String: Any]])
        let alias = refresh.map { scope.alias(for: $0.uuidString) }
        return entries.filter { $0["refresh"] as? String == alias }.compactMap { $0["milestone"] as? [String: Any] }
    }

    func testTrackerUpcomingChecksOnlyScheduledSuccessorsAndStillDiscoversPausedShows() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let titles = (1...300).map {
            MediaItem(id: String($0), title: "Series \($0)", kind: .series, providerIDs: ["Tvdb": String($0)])
        }
        let records = try titles.map { item in
            try TrackerHistoryObservation(recordID: item.id, kind: .episode,
                identities: [.external(source: "series-tvdb:s1e1", value: item.id)], season: 1, episode: 1,
                requiresExactEpisodeIdentity: true,
                fact: item.id == "300" ? .pausedPercentage(percent: 40, updatedAt: Self.day) : .watched(at: Self.day))
        }
        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer",
                                              observations: records, expectedCount: records.count)])
        func item(_ show: String, _ number: Int) -> MediaItem {
            MediaItem(id: "\(show)-\(number)", title: "Episode", kind: .episode, seasonNumber: 1,
                      episodeNumber: number, seriesID: show, runtime: 600, providerIDs: ["SeriesTvdb": show])
        }
        var next = Self.episode()
        next.seasonNumber = 1
        next.episodeNumber = 2
        let release = next
        let provider = UpcomingFixtureProvider(kind: .emby, items: titles, children: [
            "299": [item("299", 1), item("299", 2)], "300": [item("300", 1)]
        ], history: history)
        let result = try await UpcomingFeedLoader.load(
            accounts: [.init(account: Account(id: "account", from: provider.session), provider: provider)],
            watchlist: [], regionCode: nil, interval: Self.interval, now: Self.interval.start,
            requestedTitles: { [] }, isCurrent: { true },
            schedule: { item, _ in ["299", "300"].contains(item.id) ? [release] : [] }
        )
        XCTAssertEqual(result.failedSourceCount, 0)
        XCTAssertEqual(Set(result.releases.map(\.item.id)), ["299", "300"])
        let home = UpcomingHomeReleases(result.releases, now: Self.interval.start)
        XCTAssertEqual(home.upcoming.map(\.item.id), ["300"])
        let pages = await provider.pages
        let reads = await provider.childReads
        XCTAssertEqual(pages, [0, 200])
        XCTAssertEqual(reads, 3, "Only the scheduled successor, paused episode and its remaining watch-state check")
    }

    func testBlockedTrackerRostersDoNotBlockRemainingScheduleRequestsOrPublishEarly() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let titles = (1...12).map { MediaItem(id: "\($0)", title: "Show \($0)", kind: .series, providerIDs: ["Tvdb": "\($0)"]) }
        let watches = try titles.map { item in
            try TrackerHistoryObservation(recordID: item.id, kind: .episode,
                identities: [.external(source: "series-tvdb:s1e1", value: item.id)],
                season: 1, episode: 1, fact: .watched(at: Self.day))
        }
        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer",
                                              observations: watches, expectedCount: watches.count)])
        let gate = UpcomingTestGate()
        let provider = UpcomingFixtureProvider(kind: .emby, items: titles, history: history)
        await provider.holdChildren(until: gate)
        let account = ResolvedAccount(account: Account(id: "one", from: provider.session), provider: provider)
        let scheduled = expectation(description: "Every show scheduled while episode reads are blocked")
        scheduled.expectedFulfillmentCount = titles.count
        let episode = Self.episode()
        var published = 0
        let load = Task {
            try await UpcomingFeedLoader.load(
                accounts: [account], watchlist: [], regionCode: nil, interval: Self.interval, now: Self.interval.start,
                requestedTitles: { [] }, isCurrent: { true }, onProgress: { published += $0.count },
                schedule: { _, _ in scheduled.fulfill(); return [episode] }
            )
        }
        await fulfillment(of: [scheduled], timeout: 2)
        XCTAssertEqual(published, 0)
        await gate.open()
        let result = try await load.value
        XCTAssertEqual(result.releases.count, titles.count)
        XCTAssertEqual(published, titles.count)
    }

    func testDeferredTrackerDenialKeepsOnlyAuthorizedCopiesAndCancellationDoesNotPublish() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let observations = try ["1", "2"].map { id in
            try TrackerHistoryObservation(recordID: id, kind: .episode,
                identities: [.external(source: "series-tvdb:s1e1", value: id)],
                season: 1, episode: 1, fact: .watched(at: Self.day))
        }
        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer",
                                              observations: observations, expectedCount: observations.count)])
        let titles = ["1", "2"].map { MediaItem(id: $0, title: "Show \($0)", kind: .series, providerIDs: ["Tvdb": $0]) }
        let episode = Self.episode()
        for (error, skipFirst) in [(AppError.accessRestricted, false), (.cancelled, false), (.cancelled, true)] {
            let primary = UpcomingFixtureProvider(kind: .emby, items: titles, failingChildID: "1",
                                                  childError: error, skipFirstFailure: skipFirst, history: history)
            let peer = UpcomingFixtureProvider(kind: .plex, items: [titles[0]], history: history)
            let accounts = [
                ResolvedAccount(account: Account(id: "primary", from: primary.session), provider: primary),
                ResolvedAccount(account: Account(id: "peer", from: peer.session), provider: peer)
            ]
            do {
                let result = try await UpcomingFeedLoader.load(
                    accounts: accounts, watchlist: [titles[1].taggingSource("primary")],
                    regionCode: nil, interval: Self.interval, now: Self.interval.start,
                    requestedTitles: { [] }, isCurrent: { true }, onProgress: { releases in
                        XCTAssertEqual(error, .accessRestricted)
                        XCTAssertEqual(releases.flatMap(\.item.allSourceAccountIDs), ["peer"])
                    }, schedule: { _, _ in [episode] }
                )
                XCTAssertEqual(error, .accessRestricted)
                XCTAssertEqual(result.failedAccountIDs, ["primary"])
                XCTAssertEqual(result.releases.flatMap(\.item.allSourceAccountIDs), ["peer"])
            } catch is CancellationError {
                XCTAssertEqual(error, .cancelled)
            }
        }
        let provider = UpcomingFixtureProvider(kind: .emby, items: [titles[0]], failingChildID: "1", history: history)
        let result = try await UpcomingFeedLoader.load(
            accounts: [.init(account: Account(id: "account", from: provider.session), provider: provider)],
            watchlist: [], regionCode: nil, interval: Self.interval, now: Self.interval.start,
            requestedTitles: { [] }, isCurrent: { true }, schedule: { _, _ in [episode] }
        )
        let reads = await provider.childReads
        XCTAssertEqual(reads, 2, "A recoverable roster failure must not skip the separate watch-state check")
        XCTAssertEqual(result.releases.map(\.item.id), ["1"])
        XCTAssertEqual(result.failedEpisodeStateTitles, Set(result.releases.map(\.titleKey)))
    }

    func testCancelledRosterDoesNotMaskPeerDenialOrConfirmPartialDates() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let watches = try ["1", "2"].map { id in
            try TrackerHistoryObservation(recordID: id, kind: .episode,
                identities: [.external(source: "series-tvdb:s1e1", value: id)],
                season: 1, episode: 1, fact: .watched(at: Self.day))
        }
        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer",
                                              observations: watches, expectedCount: watches.count)])
        let accounts = [("1", AppError.accessRestricted), ("2", .cancelled)].map { id, error in
            let show = MediaItem(id: id, title: "Show \(id)", kind: .series, providerIDs: ["Tvdb": id])
            let provider = UpcomingFixtureProvider(kind: .emby, items: [show], failingChildID: id, childError: error, history: history)
            return ResolvedAccount(account: Account(id: id, from: provider.session), provider: provider)
        }
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = UpcomingFeedCache(directory: directory)
        let saved = ["1", "2"].map { Self.release($0, accountID: $0) }
        await cache.save(releases: saved, failedSourceCount: 0, scope: "viewer", namespace: nil, savedAt: .now)
        let model = UpcomingFeedModel(cache: cache)
        model.trackerHistory = history
        let episode = Self.episode()
        await model.refresh(scope: "viewer", namespace: nil, cacheScope: "viewer", isCurrent: { true }) { progress in
            try await UpcomingFeedLoader.load(
                accounts: accounts, watchlist: [], regionCode: nil, interval: Self.interval, now: Self.interval.start,
                requestedTitles: { [] }, isCurrent: { true }, onProgress: progress, schedule: { _, _ in [episode] }
            )
        }
        XCTAssertNil(model.confirmedReleases)
        XCTAssertEqual(model.visibleReleases, [saved[1]])
        let cached = await cache.load(scope: "viewer", namespace: nil)
        XCTAssertEqual(cached?.releases, [saved[1]])
    }

    func testTrackerOnlyUpcomingDoesNotScanSeriesWhileWaitingForHistory() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let show = MediaItem(id: "returning", title: "Returning", kind: .series, providerIDs: ["Tvdb": "7"])
        let provider = UpcomingFixtureProvider(kind: .emby, items: [show], history: history)
        let account = ResolvedAccount(account: Account(id: "account", from: provider.session), provider: provider)
        let episode = Self.episode()
        func load() async throws -> UpcomingFeedSnapshot {
            try await UpcomingFeedLoader.load(
                accounts: [account], watchlist: [], regionCode: nil, interval: Self.interval,
                requestedTitles: { [] }, isCurrent: { true }, schedule: { _, _ in [episode] }
            )
        }
        let empty = try await load()
        XCTAssertTrue(empty.releases.isEmpty)
        XCTAssertTrue(empty.failedAccountIDs.isEmpty)
        history.refreshFailed = true
        let unavailable = try await load()
        XCTAssertEqual(unavailable.failedAccountIDs, ["account"])
        XCTAssertEqual(unavailable.failedSourceCount, 1)
        history.refreshFailed = false
        let pages = await provider.pages
        XCTAssertTrue(pages.isEmpty)
        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer", observations: [
            .init(recordID: "watch", kind: .episode, identities: [.external(source: "series-tvdb:s1e1", value: "7")],
                  season: 1, episode: 1, fact: .watched(at: Date()))
        ], expectedCount: 1)])
        let result = try await load()
        XCTAssertEqual(result.releases.map(\.item.id), ["returning"])
        let reads = await provider.historyReads
        XCTAssertEqual(reads, 0)
        let events = try upcomingEvents()
        let catalogs = events.compactMap { $0["catalog"] as? [String: Any] }
        XCTAssertEqual(catalogs.suffix(2).compactMap { $0["trackerRecords"] as? Int }, [0, 1])
        XCTAssertEqual(events.compactMap { $0["catalogRead"] as? [String: Any] }.last?["watching"] as? Int, 1)
        XCTAssertEqual(events.compactMap { $0["refreshed"] as? [String: Any] }.last?["releases"] as? Int, 1)
    }

    func testSavedScheduleRecoversServerIDsWithoutChangingWatchlistOrHiddenTitleIdentity() async throws {
        let key = try XCTUnwrap(MediaAliasLocalSourceKey(accountDescriptorID: "account", providerItemID: "second"))
        let record = try XCTUnwrap(MediaAliasRecord(kind: .series, localSources: [key]))
        let first = MediaItem(id: "first", title: "First", kind: .series, providerIDs: ["Tmdb": "1"], sourceAccountID: "account")
        let second = MediaItem(id: record.id.description, title: "Second", kind: .series,
                               watchlistAliasID: record.id, providerIDs: ["Tmdb": "2"], locallyValidatedPlayableSource: false)
        let conflict = MediaItem(id: "third", title: "Third", kind: .series, providerIDs: ["Tmdb": "3"], sourceAccountID: "account")
        let other = MediaItem(id: "first", title: "Other", kind: .series, providerIDs: ["Tmdb": "4"], sourceAccountID: "other")
        let provider = UpcomingFixtureProvider(kind: .jellyfin, items: [
            MediaItem(id: "second", title: "Second", kind: .series, providerIDs: ["Tmdb": "2", "Tvdb": "22"])
        ], libraries: [], seriesIDs: [
            "first": ["Tmdb": "1", "Tvdb": "11"], "third": ["Tmdb": "9", "Tvdb": "99"]
        ])
        let episode = Self.episode()
        let snapshot = try await UpcomingFeedLoader.load(
            accounts: [.init(account: Account(id: "account", from: provider.session), provider: provider)],
            watchlist: [first, second, conflict, other], aliases: .init(records: [record]),
            regionCode: nil, interval: Self.interval, requestedTitles: { [] }, isCurrent: { true },
            schedule: { item, _ in
                guard let tvdb = item.providerID(.tvdb) else { return [] }
                XCTAssertEqual(tvdb, item.providerID(.tmdb) == "1" ? "11" : "22")
                if item.id == "first" { XCTAssertTrue(ContentClassifier.isAnime(item)) }
                return [episode]
            }
        )
        let batches = await provider.identityRequests
        XCTAssertEqual(batches, [["first", "second", "third"]])
        XCTAssertEqual(Set(snapshot.releases.map(\.titleKey)), Set([first, second].map(UpcomingRelease.titleKey)))
        XCTAssertTrue(snapshot.releases.allSatisfy { $0.interests == [.watchlist] && $0.item.providerID(.tvdb) == nil })
        XCTAssertEqual(snapshot.failedSourceCount, 0)
    }

    func testFailedSavedIdentityLookupKeepsOriginalScheduleAndReportsMissingDates() async throws {
        let provider = UpcomingFixtureProvider(kind: .emby, items: [], libraries: [], denyBatch: true)
        let saved = ["1", "2"].map {
            MediaItem(id: $0, title: $0, kind: .series, providerIDs: ["Tmdb": $0], sourceAccountID: "account")
        }
        let episode = Self.episode()
        let snapshot = try await UpcomingFeedLoader.load(
            accounts: [.init(account: Account(id: "account", from: provider.session), provider: provider)],
            watchlist: saved, regionCode: nil, interval: Self.interval, requestedTitles: { [] }, isCurrent: { true },
            schedule: { item, _ in item.id == "1" ? [episode] : [] }
        )
        XCTAssertEqual(snapshot.releases.map(\.item.id), ["1"])
        XCTAssertGreaterThan(snapshot.failedSourceCount, 0)
        XCTAssertEqual(snapshot.failedTitleInterests[UpcomingRelease.titleKey(for: saved[1])], [.watchlist])
    }

    func testWatchlistedAndRequestedShowsAndMoviesCarryTheirInterests() async throws {
        let film = MediaItem(id: "saved", title: "Film", kind: .movie, providerIDs: ["Tmdb": "17"])
        let request = MediaItem(id: "request", title: "Film", kind: .movie, providerIDs: ["Tmdb": "17"])
        let show = MediaItem(id: "unwatched", title: "Unwatched", kind: .series, providerIDs: ["Tvmaze": "42"])
        let date = Self.day
        let episode = Self.episode()
        let result = try await UpcomingFeedLoader.load(
            accounts: [], watchlist: [film, show], regionCode: "US", interval: Self.interval,
            requestedTitles: { [request, show] }, isCurrent: { true },
            schedule: { _, _ in [episode] },
            movieAvailability: { _, region in
                .init(regionCode: region, releaseEvents: [.init(kind: .digital, date: date, regionCode: region)])
            }
        )
        XCTAssertEqual(result.releases.count, 2)
        XCTAssertEqual(Set(result.releases.map(\.item.kind)), [.movie, .series])
        XCTAssertTrue(result.releases.allSatisfy { $0.interests == [.watchlist, .requested] })
        XCTAssertTrue(result.releases.allSatisfy { !$0.interests.contains(.watching) })
        var filters = UpcomingFilters()
        filters.interests = [.watching]
        XCTAssertTrue(result.releases.filter(filters.includes).isEmpty)
        for interest in [UpcomingInterest.watchlist, .requested] {
            filters.interests = [interest]
            XCTAssertEqual(result.releases.filter(filters.includes).count, 2)
        }
    }

    func testSourcesWithoutReleaseLibrariesDoNotLoadUnrelatedHistory() async throws {
        let episode = Self.episode()
        let savedShow = MediaItem(id: "saved-show", title: "Saved show", kind: .series)
        for libraries: [MediaLibrary] in [[], [.init(id: "music", title: "Music", kind: .unknown, isMusic: true)]] {
            for hasSavedShow in [false, true] {
                let provider = UpcomingFixtureProvider(
                    kind: libraries.isEmpty ? .iptv : .subsonic, items: [],
                    failsContinuing: true, libraries: libraries
                )
                let result = try await UpcomingFeedLoader.load(
                    accounts: [.init(account: Account(id: "account", from: provider.session), provider: provider)],
                    watchlist: hasSavedShow ? [savedShow] : [], regionCode: "US", interval: Self.interval,
                    requestedTitles: { hasSavedShow ? [savedShow] : [] }, isCurrent: { true },
                    schedule: { _, _ in [episode] }
                )
                XCTAssertEqual(result.releases.map(\.item.id), hasSavedShow ? [savedShow.id] : [])
                if hasSavedShow {
                    XCTAssertEqual(result.releases.first?.interests, [.watchlist, .requested])
                }
                XCTAssertEqual(result.failedSourceCount, 0)
                XCTAssertTrue(result.failedAccountIDs.isEmpty)
                let historyReads = await provider.historyReads
                XCTAssertEqual(historyReads, 0, "A live-only or music-only catalogue has no Upcoming history.")
            }
        }
    }

    func testFailedLibraryDiscoveryRemainsAFailureRatherThanAnEmptyCatalogue() async throws {
        let provider = UpcomingFixtureProvider(kind: .iptv, items: [], failsLibraries: true)
        let result = try await UpcomingFeedLoader.load(
            accounts: [.init(account: Account(id: "account", from: provider.session), provider: provider)],
            watchlist: [], regionCode: "US", interval: Self.interval,
            requestedTitles: { [] }, isCurrent: { true }
        )
        XCTAssertTrue(result.releases.isEmpty)
        XCTAssertEqual(result.failedSourceCount, 1)
        XCTAssertEqual(result.failedAccountIDs, ["account"])
    }

    func testWatchedShowAndInProgressMovieMergeWithSavedAndRequestedInterests() async throws {
        var show = MediaItem(id: "watching", title: "Show", kind: .series, providerIDs: ["Tmdb": "42"])
        show.hasBeenPlayed = true
        let savedShow = MediaItem(id: "saved-show", title: "Show", kind: .series, providerIDs: ["Tmdb": "42"])
        var movie = MediaItem(id: "watching-film", title: "Film", kind: .movie, providerIDs: ["Tmdb": "17"])
        movie.resumePosition = 60
        let savedMovie = movie
        let episode = Self.episode()
        let day = Self.day
        for kind in [ProviderKind.jellyfin, .plex] {
            let provider = UpcomingFixtureProvider(kind: kind, items: [show], continuing: [movie])
            let result = try await UpcomingFeedLoader.load(
                accounts: [.init(account: Account(id: "account", from: provider.session), provider: provider)],
                watchlist: [savedShow, savedMovie], regionCode: "US", interval: Self.interval,
                requestedTitles: { [savedShow, savedMovie] }, isCurrent: { true },
                schedule: { _, _ in [episode] },
                movieAvailability: { _, region in
                    .init(regionCode: region, releaseEvents: [.init(kind: .digital, date: day, regionCode: region)])
                }
            )
            XCTAssertEqual(result.releases.count, 2)
            XCTAssertTrue(result.releases.allSatisfy { $0.interests == [.watching, .watchlist, .requested] })
            XCTAssertTrue(result.releases.allSatisfy { $0.item.sourceAccountID == "account" })
            XCTAssertEqual(result.failedSourceCount, 0)
        }
    }

    func testUnstartedShowQualifiesFromEitherWatchlistOrPersonalRequestAlone() async throws {
        let show = MediaItem(id: "unstarted", title: "Show", kind: .series, providerIDs: ["Tmdb": "42"])
        let episode = Self.episode()
        for requested in [false, true] {
            let snapshot = try await UpcomingFeedLoader.load(
                accounts: [], watchlist: requested ? [] : [show], regionCode: nil, interval: Self.interval,
                requestedTitles: { requested ? [show] : [] }, isCurrent: { true },
                schedule: { _, _ in [episode] }
            )
            XCTAssertEqual(snapshot.releases.count, 1)
            XCTAssertEqual(snapshot.releases.first?.interests, requested ? [.requested] : [.watchlist])
            var filters = UpcomingFilters()
            filters.interests.remove(requested ? .requested : .watchlist)
            XCTAssertTrue(snapshot.releases.filter(filters.includes).isEmpty)
        }
    }

    func testInvalidatedIdentityDoesNotReadProviders() async {
        let provider = UpcomingFixtureProvider(kind: .plex, items: [])
        let account = ResolvedAccount(account: Account(from: provider.session), provider: provider)
        do {
            _ = try await UpcomingFeedLoader.load(
                accounts: [account], watchlist: [], regionCode: "US", interval: Self.interval,
                requestedTitles: {
                    XCTFail("Requests must remain fenced")
                    return []
                },
                isCurrent: { false }
            )
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let reads = await provider.libraryReads
        XCTAssertEqual(reads, 0)
    }

    func testDateOutageIsReportedButSuccessfulEmptyReleaseListIsNot() async throws {
        let film = MediaItem(id: "film", title: "Film", kind: .movie, providerIDs: ["Tmdb": "17"])
        for available in [false, true] {
            let result = try await UpcomingFeedLoader.load(
                accounts: [], watchlist: [film], regionCode: "US", interval: Self.interval,
                requestedTitles: { [] }, isCurrent: { true },
                movieAvailability: { _, region in .init(regionCode: region, releaseDatesAvailable: available) }
            )
            XCTAssertEqual(result.failedSourceCount, available ? 0 : 1)
            let schedules = try upcomingEvents().compactMap { $0["scheduleResult"] as? [String: Any] }
            let saved = try XCTUnwrap(schedules.last { $0["watching"] as? Bool == false })
            XCTAssertEqual(saved["noDates"] as? Int, available ? 1 : 0)
            XCTAssertEqual(saved["failures"] as? Int, available ? 0 : 1)
            XCTAssertEqual(
                result.failedTitleInterests,
                available ? [:] : [UpcomingRelease.titleKey(for: film): [.watchlist]]
            )
        }
        let show = MediaItem(id: "show", title: "Show", kind: .series)
        _ = try await UpcomingFeedLoader.load(
            accounts: [], watchlist: [show], regionCode: nil, interval: Self.interval,
            requestedTitles: { [] }, isCurrent: { true }, schedule: { _, _ in throw CancellationError() }
        )
        let schedules = try upcomingEvents().compactMap { $0["scheduleResult"] as? [String: Any] }
        let saved = try XCTUnwrap(schedules.last { $0["watching"] as? Bool == false })
        XCTAssertEqual(saved["cancelled"] as? Int, 1)
        XCTAssertEqual(saved["noDates"] as? Int, 0)
    }

    func testLaterDigitalDateDoesNotReintroduceAnAlreadyReleasedMovie() async throws {
        let film = MediaItem(id: "film", title: "Film", kind: .movie, providerIDs: ["Tmdb": "17"])
        let date = Self.day
        let snapshot = try await UpcomingFeedLoader.load(
            accounts: [], watchlist: [film], regionCode: "US", interval: Self.interval,
            requestedTitles: { [] }, isCurrent: { true },
            movieAvailability: { _, region in
                .init(
                    regionCode: region,
                    releaseEvents: [
                        .init(kind: .digital, date: date.addingTimeInterval(-90 * 86_400), regionCode: region),
                        .init(kind: .digital, date: date, regionCode: region),
                    ])
            }
        )
        XCTAssertTrue(snapshot.releases.isEmpty)
        XCTAssertEqual(snapshot.failedSourceCount, 0)
    }

    func testContinueWatchingFailureDoesNotDiscardConfirmedWatchedSeries() async throws {
        var series = MediaItem(id: "watched", title: "Watched", kind: .series)
        series.hasBeenPlayed = true
        let provider = UpcomingFixtureProvider(kind: .jellyfin, items: [series], failsContinuing: true)
        let episode = Self.episode()
        let snapshot = try await UpcomingFeedLoader.load(
            accounts: [.init(account: Account(id: "account", from: provider.session), provider: provider)],
            watchlist: [], regionCode: "US", interval: Self.interval,
            requestedTitles: { [] }, isCurrent: { true }, schedule: { _, _ in [episode] }
        )
        XCTAssertEqual(snapshot.releases.map(\.item.id), ["watched"])
        XCTAssertEqual(snapshot.failedAccountIDs, ["account"])
        XCTAssertEqual(snapshot.failedSourceCount, 1)
    }

    func testFirstUnfinishedEpisodeEnrollsItsPreviouslyUnplayedSeries() async throws {
        let series = MediaItem(id: "first-show", title: "First", kind: .series)
        var inProgress = MediaItem(id: "episode", title: "Episode", kind: .episode)
        inProgress.seriesID = series.id
        inProgress.resumePosition = 120
        let provider = UpcomingFixtureProvider(kind: .plex, items: [series], continuing: [inProgress])
        let episode = Self.episode()
        let snapshot = try await UpcomingFeedLoader.load(
            accounts: [.init(account: Account(from: provider.session), provider: provider)],
            watchlist: [], regionCode: "US", interval: Self.interval,
            requestedTitles: { [] }, isCurrent: { true }, schedule: { _, _ in [episode] }
        )
        XCTAssertEqual(snapshot.releases.map(\.item.id), ["first-show"])
        let enrolled = try XCTUnwrap(snapshot.releases.first?.item)
        XCTAssertEqual(MediaItemActionCatalog.dropAction(for: enrolled, isDropped: false), .dropShow)
        let playbackReads = await provider.playbackReads
        XCTAssertEqual(playbackReads, 0)
    }

    func testJellyfinNextUpAndUpcomingHandOffWithoutWaitingForAnotherCalendarLoad() async throws {
        let show = MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: "account")
        var eighth = Self.episode()
        eighth.seasonNumber = 3
        eighth.episodeNumber = 8
        eighth.datePrecision = .dateAndTime
        eighth.airDate = Self.day
        var ninth = eighth
        ninth.episodeNumber = 9
        ninth.airDate = eighth.airDate.addingTimeInterval(7 * 86_400)
        let releases = UpcomingReleaseBuilder.episodes([eighth, ninth], for: show)
        let http = RecordingHTTPClient()
        let empty = #"{"Items":[],"TotalRecordCount":0}"#
        http.stub(pathSuffix: "/Items/Resume", json: empty)
        let phases: [(now: Date, next: Int?, upcoming: [Int])] = [
            (eighth.airDate.addingTimeInterval(-60), nil, [8]),
            (eighth.airDate, 8, []),
            (eighth.airDate.addingTimeInterval(3600), nil, [9]),
            (ninth.airDate, 9, []),
            (ninth.airDate.addingTimeInterval(3600), nil, []),
        ]
        for phase in phases {
            http.stub(pathSuffix: "/Shows/NextUp", json: phase.next.map {
                #"{"Items":[{"Id":"e\#($0)","Name":"Episode","Type":"Episode","SeriesId":"show","ParentIndexNumber":3,"IndexNumber":\#($0),"LocationType":"FileSystem","UserData":{"Played":false}}],"TotalRecordCount":1}"#
            } ?? empty)
        }
        let session = UpcomingFixtureProvider(kind: .jellyfin, items: []).session
        let provider = JellyfinProvider(session: session, http: http)
        let model = HomeViewModel(accounts: [], layoutStore: InMemoryHomeLayoutStore())
        defer { model.invalidate() }
        await model.upcoming.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) {
            .init(releases: releases)
        }
        for phase in phases {
            let history = try await provider.continueWatching(limit: .max, includeSeriesRecency: false)
            let content = HomeViewModel.Content(continueWatching: history.map { $0.taggingSource("account") })
            let rows = model.presentationRows(rows: HomeRow.rows(for: content, isLibraryVisible: { _ in true }),
                                              content: content, visibility: .default, now: phase.now)
            let continuing = rows.flatMap { row -> [MediaItem] in
                guard case let .home(home) = row.source, home.kind == .continueWatching else { return [] }
                return home.items
            }
            let upcoming = rows.flatMap { row -> [UpcomingEpisode] in
                guard case let .releases(entries) = row.source else { return [] }
                return entries.flatMap(\.episodes)
            }
            XCTAssertEqual(continuing.compactMap(\.episodeNumber), phase.next.map { [$0] } ?? [])
            XCTAssertEqual(upcoming.compactMap(\.episodeNumber), phase.upcoming)
            XCTAssertEqual(model.upcoming.visibleReleases.flatMap(\.episodes), [eighth, ninth])
            if phase.next == 8 {
                var hiddenHistory = HomeLibraryVisibility.default
                hiddenHistory.setGlobalRowEnabled(false, for: .continueWatching)
                let releases = model.homeReleases(for: content, visibility: hiddenHistory, now: phase.now)
                XCTAssertEqual(releases.upcoming.flatMap(\.episodes), [ninth])
            }
        }
    }

    func testHomeAdvancesPastContinuingAndCompletedEpisodesWithoutChangingTheAgenda() async throws {
        var third = Self.episode()
        third.seasonNumber = 1
        third.episodeNumber = 3
        var fourth = third
        fourth.episodeNumber = 4
        fourth.airDate = third.airDate.addingTimeInterval(86_400)
        let schedule = [third, fourth]
        var show = MediaItem(id: "show", title: "Nine to Six", kind: .series, providerIDs: ["Tvdb": "42"])
        show.hasBeenPlayed = true
        let season = MediaItem(id: "season", title: "Season 1", kind: .season, seasonNumber: 1)
        let saved = MediaItem(id: "requested", title: show.title, kind: .series, providerIDs: show.providerIDs)

        for kind in [ProviderKind.jellyfin, .plex, .emby, .silo, .mediaShare] {
            for state in ["unwatched", "continuing", "watched"] {
                var episode = MediaItem(id: "third", title: "Episode 3", kind: .episode, seasonNumber: 1, episodeNumber: 3)
                episode.seriesID = show.id
                episode.isPlayed = state == "watched"
                var unrelated = episode
                unrelated.seriesID = "another-show"
                unrelated.isPlayed = true
                let provider = UpcomingFixtureProvider(
                    kind: kind, items: [show],
                    continuing: state == "continuing" ? [episode] : [],
                    children: [show.id: [season], season.id: [episode, unrelated]]
                )
                let result = try await UpcomingFeedLoader.load(
                    accounts: [.init(account: Account(id: "account", from: provider.session), provider: provider)],
                    watchlist: [saved], regionCode: nil, interval: Self.interval, now: third.airDate,
                    requestedTitles: { [saved] }, isCurrent: { true }, schedule: { _, _ in schedule }
                )
                XCTAssertEqual(result.failedSourceCount, 0)
                XCTAssertEqual(result.releases.flatMap(\.episodes).compactMap(\.episodeNumber), [3, 4])
                let rows = UpcomingHomeReleases(result.releases, now: third.airDate)
                XCTAssertEqual(rows.upcoming.flatMap(\.episodes).compactMap(\.episodeNumber),
                               state == "unwatched" ? [3] : [4], "\(kind) \(state)")
            }
        }
    }

    func testEpisodeStateFailureKeepsTheLastHomeDecisionButNotAnObsoleteRelease() async throws {
        let model = UpcomingFeedModel()
        var series = MediaItem(id: "show", title: "Show", kind: .series)
        series.hasBeenPlayed = true
        let season = MediaItem(id: "season", title: "Season", kind: .season, seasonNumber: 2)
        var watched = MediaItem(id: "played", title: "Played", kind: .episode, seasonNumber: 2, episodeNumber: 1)
        watched.isPlayed = true
        let first = Self.episode()
        var later = first
        later.episodeNumber = 2
        later.airDate = first.airDate.addingTimeInterval(86_400)
        let originalSchedule = [first, later]

        for step in 0..<3 {
            let provider = UpcomingFixtureProvider(
                kind: .jellyfin, items: [series], children: [series.id: [season], season.id: step == 0 ? [watched] : []],
                failingChildID: step == 1 ? season.id : nil
            )
            let account = ResolvedAccount(account: Account(id: "account", from: provider.session), provider: provider)
            let schedule = step == 0 ? originalSchedule : [first]
            await model.refresh(scope: "viewer", namespace: nil, force: true, isCurrent: { true }) { progress in
                try await UpcomingFeedLoader.load(
                    accounts: [account], watchlist: [], regionCode: nil, interval: Self.interval, now: first.airDate,
                    requestedTitles: { [] }, isCurrent: { true }, onProgress: progress, schedule: { _, _ in schedule }
                )
            }
            XCTAssertEqual(model.failedSourceCount, step == 1 ? 1 : 0)
            XCTAssertEqual(model.releases.flatMap(\.episodes), schedule)
            let home = UpcomingHomeReleases(model.releases, now: first.airDate)
            XCTAssertEqual(home.comingSoon.flatMap(\.episodes), step == 2 ? [first] : [])
            XCTAssertEqual(home.upcoming.flatMap(\.episodes), step == 0 ? [later] : step == 2 ? [first] : [])
        }
    }

    func testUpcomingOnlyHomeIsLoadedUnlessTheRowIsExplicitlyHidden() {
        var visibility = HomeLibraryVisibility()
        let release = Self.release("show")
        let state = HomePresentationRow.displayState(
            .empty, liveTV: .empty, visibility: visibility, upcoming: .init([release], now: release.date))
        guard case .loaded = state else { return XCTFail("Upcoming alone is usable Home content") }
        visibility.rowCustomization = .init(defaults: .combined, hidden: [.global(.upcoming)])
        let hidden = HomePresentationRow.displayState(
            .empty, liveTV: .empty, visibility: visibility, upcoming: .init([release], now: release.date))
        guard case .empty = hidden else { return XCTFail("A hidden Upcoming row does not replace the empty state") }
    }

    func testScopeChangeRejectsOldCompletionEvenWhenLoaderIgnoresCancellation() async throws {
        let model = UpcomingFeedModel()
        let history = TrackerWatchHistory(enabled: true)
        model.trackerHistory = history
        let refresh = UUID()
        history.diagnosticRefresh = refresh
        let gate = UpcomingTestGate()
        let started = expectation(description: "Old load entered")
        let oldRelease = Self.release("old")
        let newRelease = Self.release("new")
        var current = "old"
        let old = Task {
            await model.refresh(scope: "old", namespace: "old", isCurrent: { current == "old" }) { progress in
                started.fulfill()
                await gate.wait()
                await progress([oldRelease])
                return .init(releases: [oldRelease])
            }
        }
        await fulfillment(of: [started], timeout: 2)
        current = "new"
        history.diagnosticRefresh = UUID()
        await model.refresh(scope: "new", namespace: "new", isCurrent: { current == "new" }) {
            .init(releases: [newRelease])
        }
        await gate.open()
        await old.value
        XCTAssertEqual(model.releases.map(\.item.id), ["new"])
        XCTAssertFalse(model.isLoading)
        let events = try upcomingEvents(refresh: refresh)
        XCTAssertTrue(events.contains { $0["superseded"] != nil })
        XCTAssertFalse(events.contains { $0["published"] != nil })

        let cancelled = UUID()
        history.diagnosticRefresh = cancelled
        await model.refresh(scope: "new", namespace: "new", force: true, isCurrent: { true }) {
            throw CancellationError()
        }
        XCTAssertTrue(try upcomingEvents(refresh: cancelled).contains { $0["cancelled"] != nil })
    }

    func testEpisodesPublishWhilePersonalRequestsAreStillLoading() async throws {
        var series = MediaItem(id: "show", title: "Show", kind: .series)
        series.hasBeenPlayed = true
        series.seriesStatus = .returning
        let ended = (0..<4).map {
            var show = MediaItem(id: "ended-\($0)", title: "Ended", seriesStatus: .ended, kind: .series)
            show.hasBeenPlayed = true
            return show
        }
        let provider = UpcomingFixtureProvider(kind: .jellyfin, items: ended + [series])
        let account = ResolvedAccount(account: Account(from: provider.session), provider: provider)
        let model = UpcomingFeedModel()
        let requests = UpcomingTestGate()
        let visible = expectation(description: "Episode visible before requests finish")
        let episode = Self.episode()
        let task = Task {
            await model.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { progress in
                try await UpcomingFeedLoader.load(
                    accounts: [account], watchlist: [], regionCode: "US", interval: Self.interval,
                    requestedTitles: {
                        await requests.wait()
                        return []
                    }, isCurrent: { true },
                    onProgress: {
                        progress($0)
                        visible.fulfill()
                    },
                    schedule: { item, _ in
                        if item.seriesStatus == .ended {
                            await requests.wait()
                            return []
                        }
                        return [episode]
                    }
                )
            }
        }
        await fulfillment(of: [visible], timeout: 2)
        XCTAssertEqual(model.releases.map(\.item.id), ["show"])
        XCTAssertTrue(model.isLoading, "Progress is not a completed refresh")
        await requests.open()
        await task.value
        XCTAssertEqual(model.releases.count, 1)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.failedSourceCount, 0)
    }

    func testSameScopeInvalidationFinishesUsefulWorkThenLoadsLatestInputs() async {
        let model = UpcomingFeedModel()
        let gate = UpcomingTestGate()
        let started = expectation(description: "Original refresh entered")
        let old = Self.release("old")
        let fresh = Self.release("fresh")
        let original = Task {
            await model.refresh(scope: "scope", namespace: nil, isCurrent: { true }) {
                started.fulfill()
                await gate.wait()
                XCTAssertFalse(Task.isCancelled, "A same-viewer change must not restart the full scan")
                return .init(releases: [old])
            }
        }
        await fulfillment(of: [started], timeout: 2)
        model.refreshRevision += 1
        XCTAssertTrue(model.isLoading)
        let latest = Task {
            await model.refresh(scope: "scope", namespace: nil, isCurrent: { true }) {
                .init(releases: [fresh])
            }
        }
        await gate.open()
        await original.value
        await latest.value
        XCTAssertEqual(model.releases.map(\.item.id), ["fresh"])
        XCTAssertFalse(model.isLoading)
    }

    func testPartialFailureDoesNotRescanOnImmediateRevisitButExplicitRetryRecovers() async {
        let model = UpcomingFeedModel()
        let release = Self.release("show")
        await model.refresh(scope: "scope", namespace: nil, isCurrent: { true }) {
            .init(releases: [release], failedSourceCount: 1, failedTitleInterests: ["unavailable": [.watching]])
        }
        await model.refresh(scope: "scope", namespace: nil, isCurrent: { true }) {
            XCTFail("One unavailable title must not repeatedly rescan all viewing history")
            return .init()
        }
        XCTAssertEqual(model.releases.count, 1)
        XCTAssertEqual(model.failedSourceCount, 1)
        model.refreshRevision += 1
        await model.refresh(scope: "scope", namespace: nil, isCurrent: { true }) {
            .init(releases: [release])
        }
        XCTAssertEqual(model.failedSourceCount, 0)
    }

    func testPersonalInterestChangesInvalidateTheRetainedFeedWithoutAMountedTab() async {
        let model = UpcomingFeedModel()
        let saved = Self.release("saved")
        await model.refresh(scope: "scope", namespace: nil, isCurrent: { true }) {
            .init(releases: [saved])
        }
        for notification in [
            Notification.Name.universalWatchlistDidChange, .universalWatchlistCacheDidLoad,
            .personalRequestsDidChange
        ] {
            await model.refresh(scope: "scope", namespace: nil, isCurrent: { true }) {
                XCTFail("A revisit without a mutation should reuse the fresh feed")
                return .init()
            }
            let revision = model.refreshRevision
            NotificationCenter.default.post(name: notification, object: nil)
            XCTAssertGreaterThan(model.refreshRevision, revision)
            let updated = model.releases.isEmpty ? [saved] : []
            await model.refresh(scope: "scope", namespace: nil, isCurrent: { true }) {
                .init(releases: updated)
            }
            XCTAssertEqual(model.releases, updated)
        }
    }

    func testCalendarLayoutRestoresOnlyForItsProfile() async throws {
        let suite = "upcoming-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("week", forKey: SettingsKey.scoped("upcoming.prototypeLayout", namespace: nil))
        let model = UpcomingFeedModel(defaults: defaults)
        await model.refresh(scope: "one", namespace: nil, isCurrent: { true }) { .init() }
        XCTAssertEqual(model.layout, .week)
        model.layout = .month
        await model.refresh(scope: "two", namespace: "other", isCurrent: { true }) { .init() }
        XCTAssertEqual(model.layout, .timeline)
        model.layout = .week
        await model.refresh(scope: "one", namespace: nil, isCurrent: { true }) { .init() }
        XCTAssertEqual(model.layout, .month)
    }

    func testPartialRefreshRetainsOnlyFailedSourcesAndHideIsProfileScoped() async throws {
        let suite = "upcoming-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = UpcomingFeedModel(defaults: defaults)
        let old = Self.release("old", accountID: "failed")
        let removed = Self.release("removed", accountID: "healthy")
        let fresh = Self.release("fresh", accountID: "healthy")
        await model.refresh(scope: "scope", namespace: "alice", isCurrent: { true }) {
            .init(releases: [old, removed])
        }
        await model.refresh(scope: "scope", namespace: "alice", force: true, isCurrent: { true }) {
            .init(releases: [fresh], failedSourceCount: 1, failedAccountIDs: ["failed"])
        }
        XCTAssertEqual(Set(model.releases.map(\.item.id)), ["old", "fresh"])
        model.hide(old)
        XCTAssertEqual(model.visibleReleases.map(\.item.id), ["fresh"])
        model.undoHide()
        XCTAssertEqual(model.visibleReleases.count, 2)
        model.hide(old)
        await model.refresh(scope: "other", namespace: "bob", isCurrent: { true }) { .init(releases: [old]) }
        XCTAssertEqual(model.visibleReleases.count, 1)
        await model.refresh(scope: "scope", namespace: "alice", isCurrent: { true }) { .init(releases: [old]) }
        XCTAssertTrue(model.visibleReleases.isEmpty)
    }

    func testRemovingSequelBeforeWatchingArrivesHidesTheMergedBatchAndLaterDates() async throws {
        let suite = "upcoming-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = UpcomingFeedModel(defaults: defaults)
        var first = Self.episode()
        first.aniListAiringID = 501
        var second = Self.episode()
        second.episodeNumber = 2
        var later = Self.episode()
        later.episodeNumber = 3
        later.airDate = Self.day.addingTimeInterval(7 * 86_400)
        let show = MediaItem(id: "parent", title: "Series", kind: .series, providerIDs: ["Tvdb": "7"])
        let sequel = MediaItem(id: "season", title: "Season", kind: .series, providerIDs: ["AniList": "42"])
        let saved = UpcomingReleaseBuilder.episodes([first], for: sequel, interests: [.watchlist])
        let watching = UpcomingReleaseBuilder.episodes([first, second, later], for: show)
        await model.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { .init(releases: saved) }
        model.hide(try XCTUnwrap(model.visibleReleases.first))
        for input in [saved + watching, watching + saved] {
            let merged = UpcomingReleaseBuilder.merging(input)
            XCTAssertEqual(merged.map(\.episodes.count), [2, 1])
            XCTAssertEqual(merged.first?.interests, [.watching, .watchlist])
            await model.refresh(scope: "viewer", namespace: nil, force: true, isCurrent: { true }) { .init(releases: merged) }
            XCTAssertTrue(model.visibleReleases.isEmpty)
            XCTAssertTrue(model.homeReleases(now: Self.day).upcoming.isEmpty)
        }
        model.undoHide()
        XCTAssertEqual(model.visibleReleases.map(\.item.id), ["parent", "parent"])
        model.hide(try XCTUnwrap(model.visibleReleases.first))
        await model.refresh(scope: "viewer", namespace: nil, force: true, isCurrent: { true }) { .init(releases: saved) }
        XCTAssertTrue(model.visibleReleases.isEmpty)
        model.undoHide()
        XCTAssertEqual(model.visibleReleases, saved)
    }

    func testRequestFailureRetainsShowInterestWithoutRestoringRemovedWatchlistMembership() async {
        let model = UpcomingFeedModel()
        var original = Self.release("requested")
        original.interests = [.requested, .watchlist]
        let saved = original
        await model.refresh(scope: "scope", namespace: nil, isCurrent: { true }) { .init(releases: [saved]) }
        await model.refresh(scope: "scope", namespace: nil, force: true, isCurrent: { true }) {
            .init(failedSourceCount: 1, requestsFailed: true)
        }
        XCTAssertEqual(model.releases.first?.interests, [.requested])
        var fresh = original
        fresh.interests = [.watching]
        let watching = fresh
        await model.refresh(scope: "scope", namespace: nil, force: true, isCurrent: { true }) {
            .init(releases: [watching], failedSourceCount: 1, requestsFailed: true)
        }
        XCTAssertEqual(model.releases.count, 1)
        XCTAssertEqual(model.releases.first?.interests, [.watching, .requested])
        await model.refresh(scope: "scope", namespace: nil, force: true, isCurrent: { true }) {
            .init(releases: [watching])
        }
        XCTAssertEqual(model.releases.first?.interests, [.watching])
    }

    func testHistoryFailureRetainsInProgressMovieButSuccessfulEmptyClearsIt() async {
        let model = UpcomingFeedModel()
        var movie = MediaItem(id: "film", title: "Film", kind: .movie)
        movie.sourceAccountID = "offline"
        let release = UpcomingReleaseBuilder.movies(
            [.init(kind: .digital, date: Self.day, regionCode: "US")],
            for: movie, interests: [.watching], regionCode: "US"
        )
        await model.refresh(scope: "scope", namespace: nil, isCurrent: { true }) { .init(releases: release) }
        await model.refresh(scope: "scope", namespace: nil, force: true, isCurrent: { true }) {
            .init(failedSourceCount: 1, failedAccountIDs: ["offline"])
        }
        XCTAssertEqual(model.releases, release)
        await model.refresh(scope: "scope", namespace: nil, force: true, isCurrent: { true }) { .init() }
        XCTAssertTrue(model.releases.isEmpty)
    }

    func testMetadataFailureKeepsOnlyCurrentInterestsForRetainedShow() async {
        let model = UpcomingFeedModel()
        var original = Self.release("series")
        original.interests = [.watching, .watchlist, .requested]
        let release = original
        await model.refresh(scope: "scope", namespace: nil, isCurrent: { true }) { .init(releases: [release]) }
        await model.refresh(scope: "scope", namespace: nil, force: true, isCurrent: { true }) {
            .init(failedSourceCount: 1, failedTitleInterests: [release.titleKey: [.requested]])
        }
        XCTAssertEqual(model.releases.count, 1)
        XCTAssertEqual(model.releases.first?.interests, [.requested])
    }

    func testRepeatedHistoryFailuresPreserveSourceWhenRequestMetadataRefreshes() async {
        let model = UpcomingFeedModel()
        let native = Self.release("offline", accountID: "offline")
        var external = native
        external.item.sourceAccountID = nil
        external.interests = [.requested]
        let requested = external
        await model.refresh(scope: "scope", namespace: nil, isCurrent: { true }) { .init(releases: [native]) }
        for _ in 0..<2 {
            await model.refresh(scope: "scope", namespace: nil, force: true, isCurrent: { true }) {
                .init(releases: [requested], failedSourceCount: 1, failedAccountIDs: ["offline"])
            }
            XCTAssertEqual(model.releases.count, 1)
            XCTAssertEqual(model.releases.first?.interests, [.watching, .requested])
            XCTAssertEqual(model.releases.first?.item.sourceAccountID, "offline")
        }
    }

    private static func release(_ id: String, accountID: String? = nil) -> UpcomingRelease {
        var item = MediaItem(id: id, title: id, kind: .series)
        item.sourceAccountID = accountID
        return UpcomingReleaseBuilder.episodes([episode()], for: item)[0]
    }

    func testRecreatedModelRestoresScopedCacheWithoutNetworkAndWithoutPersistingCredentials() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = UpcomingFeedCache(directory: directory)
        var release = Self.release("cached", accountID: "account")
        release.item.posterURL = URL(string: "https://example.invalid/art?api_key=secret-fixture")
        let saved = release
        let original = UpcomingFeedModel(cache: cache)
        await original.refresh(scope: "runtime-1", namespace: "alice", cacheScope: "alice-account", isCurrent: { true }) {
            .init(releases: [saved])
        }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let data = try Data(contentsOf: XCTUnwrap(files.first))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("secret-fixture"))

        let restored = UpcomingFeedModel(cache: UpcomingFeedCache(directory: directory))
        await restored.refresh(
            scope: "runtime-2", namespace: "alice", cacheScope: "alice-account",
            rehydrate: { items in
                items.map { item in
                    var item = item
                    item.posterURL = URL(string: "https://example.invalid/art?api_key=current-fixture")
                    return item
                }
            },
            isCurrent: { true }
        ) {
            XCTFail("A fresh disk snapshot must not repeat the server scan")
            return .init()
        }
        XCTAssertEqual(restored.releases.map(\.item.id), ["cached"])
        XCTAssertTrue(try XCTUnwrap(restored.releases.first?.item.posterURL?.absoluteString).contains("current-fixture"))
        restored.refreshIfStale()
        XCTAssertEqual(restored.refreshRevision, 0, "Foreground must retain a fresh cache")
        restored.refreshIfStale(now: Date().addingTimeInterval(7 * 60 * 60))
        XCTAssertEqual(restored.refreshRevision, 1)

        let unauthorized = UpcomingFeedModel(cache: cache)
        await unauthorized.refresh(
            scope: "runtime-3", namespace: "alice", cacheScope: "alice-account", isCurrent: { false }
        ) {
            XCTFail("Locked profiles must neither hydrate nor load")
            return .init()
        }
        XCTAssertTrue(unauthorized.releases.isEmpty)
        let otherScope = await cache.load(scope: "alice-other-account", namespace: "alice")
        let otherProfile = await cache.load(scope: "alice-account", namespace: "bob")
        XCTAssertNil(otherScope)
        XCTAssertNil(otherProfile)
    }

    func testTrackerCacheRestoresForSameAdmissionOnlyAndWaitsForFreshConfirmation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = UpcomingFeedCache(directory: directory)
        let grant = UUID().uuidString
        let session = UpcomingFixtureProvider(kind: .emby, items: []).session
        let account = Account(id: "server", from: session)
        func scope(_ history: TrackerWatchHistory) -> String {
            let provider = UpcomingFixtureProvider(kind: .emby, items: [], history: history)
            return UpcomingFeedLoader.scopeKey(profileID: "profile", accounts: [.init(account: account, provider: provider)],
                requestIdentity: .admin, connectionRevision: nil, language: "en", regionCode: nil, forCache: true)
        }
        let first = TrackerWatchHistory(enabled: true)
        first.configureDismissal(key: grant) { _ in }
        let saved = Self.release("cached")
        await cache.save(releases: [saved], failedSourceCount: 0, scope: scope(first), namespace: nil, savedAt: .now)
        let next = TrackerWatchHistory(enabled: true)
        next.configureDismissal(key: grant) { _ in }
        next.preparingSnapshot = true
        next.upcomingPreview = .init()
        let model = UpcomingFeedModel(cache: cache)
        model.trackerHistory = next
        await model.refresh(scope: "launch", namespace: nil, cacheScope: scope(next), isCurrent: { true }) {
            XCTFail("A restored row should not trigger a speculative catalog scan")
            return .init()
        }
        XCTAssertEqual(model.releases.map(\.item.id), ["cached"])
        XCTAssertTrue(model.isLoading)
        XCTAssertNil(model.confirmedReleases)
        next.upcomingPreview = nil
        next.preparingSnapshot = false
        model.historyDidChange(sameViewer: true)
        await model.refresh(scope: "launch", namespace: nil, isCurrent: { true }) { .init() }
        XCTAssertEqual(model.confirmedReleases, [])
        next.configureDismissal(key: UUID().uuidString) { _ in }
        let disconnected = await cache.load(scope: scope(next), namespace: nil)
        XCTAssertNil(disconnected)
        let retained = await cache.load(scope: scope(first), namespace: nil)
        XCTAssertEqual(retained?.releases.map(\.item.id), ["cached"])
        let reopened = UpcomingFeedModel(cache: cache)
        reopened.trackerHistory = first
        let live = Self.release("live")
        await reopened.refresh(scope: "current", namespace: nil, cacheScope: scope(first), isCurrent: { true }) {
            let displayed = await reopened.releases
            XCTAssertEqual(displayed, [saved])
            return .init(releases: [live])
        }
        XCTAssertEqual(reopened.confirmedReleases, [live])
    }

    func testSupersededRestoreRetriesForSameViewerBeforeHistorySettles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = UpcomingFeedCache(directory: directory)
        let saved = Self.release("cached", accountID: "one")
        await cache.save(releases: [saved], failedSourceCount: 0, scope: "grant", namespace: nil, savedAt: .now)
        let model = UpcomingFeedModel(cache: cache)
        let history = TrackerWatchHistory(enabled: true)
        model.trackerHistory = history
        history.preparingSnapshot = true
        history.upcomingPreview = .init()
        var current = true
        await model.refresh(scope: "viewer", namespace: nil, cacheScope: "grant", isCurrent: {
            defer { current = false }
            return current
        }) {
            XCTFail("Superseded work cannot load the calendar")
            return .init()
        }
        XCTAssertTrue(model.visibleReleases.isEmpty)
        model.refreshRevision += 1
        await model.refresh(scope: "viewer", namespace: nil, cacheScope: "grant", isCurrent: { true }) {
            let visible = await model.visibleReleases
            XCTAssertEqual(visible, [saved])
            return .init()
        }
        XCTAssertEqual(model.visibleReleases, [saved])
        XCTAssertNil(model.confirmedReleases)
    }

    func testPreviewReplaysChangedInterestsAndKeepsCalendarLoading() async {
        let history = TrackerWatchHistory(enabled: true)
        history.preparingSnapshot = true
        let model = UpcomingFeedModel()
        model.trackerHistory = history
        let gate = UpcomingTestGate()
        let started = expectation(description: "First Watchlist lookup started")
        var old = Self.release("old")
        old.interests = [.watchlist]
        let removed = old
        let original = Task {
            await model.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { progress in
                started.fulfill()
                await gate.wait()
                await progress([removed])
                return .init(releases: [removed])
            }
        }
        await fulfillment(of: [started], timeout: 2)
        model.refreshRevision += 1
        var new = Self.release("new")
        new.interests = [.requested]
        let requested = new
        let replaced = expectation(description: "Current interests load without waiting for obsolete preview work")
        let latest = Task {
            await model.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) {
                replaced.fulfill()
                return .init(releases: [requested])
            }
        }
        await fulfillment(of: [replaced], timeout: 2)
        await gate.open()
        await original.value
        await latest.value
        XCTAssertEqual(model.visibleReleases.map(\.item.id), ["new"])
        XCTAssertNil(model.confirmedReleases)
        XCTAssertTrue(model.isLoading)
        history.preparingSnapshot = false
        XCTAssertFalse(model.isLoading)
    }

    func testCancelledConfirmationWithdrawsProvisionalDates() async throws {
        let history = TrackerWatchHistory(enabled: true)
        history.preparingSnapshot = true
        history.upcomingPreview = .init()
        let model = UpcomingFeedModel()
        model.trackerHistory = history
        let provisional = Self.release("preview", accountID: "one")
        await model.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { progress in
            await progress([provisional])
            return .init()
        }
        let watch = try TrackerHistoryObservation(recordID: "1", kind: .episode,
            identities: [.external(source: "series-tvdb:s1e1", value: "1")],
            season: 1, episode: 1, fact: .watched(at: Self.day))
        history.install(.init(reads: [.partialTrakt(connectionID: "viewer", observations: [watch])]))
        history.upcomingPreview = nil
        history.preparingSnapshot = false
        model.historyDidChange(sameViewer: true)
        XCTAssertEqual(model.visibleReleases, [provisional])
        await model.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) {
            throw CancellationError()
        }
        XCTAssertFalse(model.isLoading)
        XCTAssertTrue(model.visibleReleases.isEmpty)
        XCTAssertTrue(model.homeReleases(now: Self.interval.start).upcoming.isEmpty)
        XCTAssertNil(model.confirmedReleases)
    }

    func testHistoryPreviewArrivingDuringRefreshCannotConfirmOrPersistUpcoming() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = UpcomingFeedCache(directory: directory)
        let model = UpcomingFeedModel(cache: cache)
        let history = TrackerWatchHistory(enabled: true)
        model.trackerHistory = history
        let release = Self.release("unconfirmed")
        await model.refresh(scope: "runtime", namespace: nil, cacheScope: "scope", isCurrent: { true }) { progress in
            await history.install(.init([]), recentPreviewAfter: .distantPast)
            await progress([release])
            return .init(releases: [release])
        }
        XCTAssertTrue(model.releases.isEmpty)
        XCTAssertNil(model.confirmedReleases)
        let saved = await cache.load(scope: "scope", namespace: nil)
        XCTAssertNil(saved)
    }

    func testPreviewLoadsIndependentDatesWithoutReadingOrConfirmingTrackerHistory() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let watch = try TrackerHistoryObservation(recordID: "1", kind: .episode,
            identities: [.external(source: "series-tvdb:s1e1", value: "1")],
            season: 1, episode: 1, fact: .watched(at: Self.day))
        history.install(.init(reads: [.partialTrakt(connectionID: "viewer", observations: [watch])]),
                        recentPreviewAfter: .distantPast)
        let shows = (1...3).map { MediaItem(id: "\($0)", title: "Show \($0)", kind: .series, providerIDs: ["Tvdb": "\($0)"]) }
        let provider = UpcomingFixtureProvider(kind: .emby, items: shows, history: history)
        let account = ResolvedAccount(account: Account(id: "one", from: provider.session), provider: provider)
        let model = UpcomingFeedModel()
        model.trackerHistory = history
        let episode = Self.episode()
        await model.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { progress in
            try await UpcomingFeedLoader.load(
                accounts: [account], watchlist: [shows[1]], regionCode: nil, interval: Self.interval,
                requestedTitles: { [shows[2]] }, isCurrent: { true }, onProgress: progress, schedule: { _, _ in [episode] }
            )
        }
        XCTAssertEqual(Set(model.releases.map(\.item.id)), ["2", "3"])
        XCTAssertNil(model.confirmedReleases)
        let pages = await provider.pages
        XCTAssertTrue(pages.isEmpty)
    }

    func testColdUpcomingRequiresVerifiedShowAndAuthorizedRosterWithoutConfirmingTheFeed() async throws {
        enum Case: CaseIterable { case eligible, watched, conflicting, denied, cachedDenial, revoked, caughtUp, mismatch, incomplete }
        for scenario in Case.allCases {
            let history = TrackerWatchHistory(enabled: true)
            history.preparingSnapshot = true
            let preview = TrackerWatchHistory.UpcomingPreview()
            history.upcomingPreview = preview
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let cache = UpcomingFeedCache(directory: directory)
            let model = UpcomingFeedModel(cache: cache)
            model.trackerHistory = history
            if scenario == .denied || scenario == .cachedDenial {
                let previous = Self.release("previous", accountID: "one")
                if scenario == .cachedDenial {
                    await cache.save(releases: [previous], failedSourceCount: 0, scope: "viewer", namespace: nil, savedAt: .now)
                }
                await model.refresh(scope: "viewer", namespace: nil, cacheScope: "viewer", isCurrent: { true }) { progress in
                    await progress([previous])
                    return .init()
                }
                XCTAssertEqual(model.visibleReleases.map(\.item.id), ["previous"])
                model.refreshRevision += 1
            }
            let ids: [MediaIdentity] = [.external(source: "tvdb", value: "7"), .external(source: "tmdb", value: "5")]
            let season = scenario == .watched ? 2 : 1
            let watch = try TrackerHistoryObservation(recordID: "watch", kind: .episode,
                identities: [.external(source: "tvdb:s\(season)e1", value: "123"),
                             .external(source: "series-tvdb:s\(season)e1", value: "7"),
                             .external(source: "series-tmdb:s\(season)e1", value: "5")],
                season: season, episode: 1, requiresExactEpisodeIdentity: true, fact: .watched(at: Self.interval.start))
            preview.publish(.init(shows: [ids]) { _ in
                if scenario == .revoked { await MainActor.run { history.upcomingPreview = nil } }
                return [watch]
            })
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "/Views", json: #"{"Items":[{"Id":"tv","Name":"TV","CollectionType":"tvshows"}]}"#)
            let tmdb = scenario == .conflicting ? "6" : "5"
            http.stub(pathSuffix: "/Items", json: """
                {"Items":[{"Id":"series","Type":"Series","Name":"Show","ProviderIds":{"Tvdb":"7","Tmdb":"\(tmdb)"}}],"TotalRecordCount":1}
                """)
            let roster: String
            if [.caughtUp, .mismatch, .incomplete].contains(scenario) {
                roster = """
                    {"Items":[{"Id":"play","Type":"Episode","SeriesId":"series","ParentIndexNumber":1,"IndexNumber":1,
                    "ProviderIds":{"Tvdb":"\(scenario == .mismatch ? "456" : "123")"}}],"TotalRecordCount":\(scenario == .incomplete ? 2 : 1)}
                    """
            } else {
                roster = #"{"Items":[],"TotalRecordCount":0}"#
            }
            http.stub(pathSuffix: "/Items", json: roster, status: [.denied, .cachedDenial].contains(scenario) ? 403 : 200)
            let session = UpcomingFixtureProvider(kind: .emby, items: []).session
            let provider = JellyfinProvider(session: session, accountID: "one", trackerWatchHistory: history, http: http)
            let account = ResolvedAccount(account: Account(id: "one", from: session), provider: provider)
            let episode = Self.episode()
            await model.refresh(scope: "viewer", namespace: nil, cacheScope: "viewer", isCurrent: { true }) { progress in
                try await UpcomingFeedLoader.load(
                    accounts: [account], watchlist: [], regionCode: nil, interval: Self.interval, now: Self.interval.start,
                    requestedTitles: { [] }, isCurrent: { true }, onProgress: progress, schedule: { _, _ in
                        XCTAssertNotEqual(scenario, .conflicting)
                        return [episode]
                    }
                )
            }
            let expected = scenario == .eligible || scenario == .caughtUp ? ["series"] : []
            XCTAssertEqual(model.homeReleases(now: Self.interval.start).upcoming.map(\.item.id), expected, "\(scenario)")
            XCTAssertTrue(model.isLoading)
            XCTAssertNil(model.confirmedReleases)
            XCTAssertTrue(model.releases.isEmpty)
            let cached = await cache.load(scope: "viewer", namespace: nil)
            XCTAssertTrue(cached?.releases.isEmpty ?? true)
            model.invalidate()
            XCTAssertTrue(model.visibleReleases.isEmpty)
        }
    }

    func testUpcomingSkipsUnverifiedFirstMatchAndPublishesBeforeSlowSchedulesDrain() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let preview = TrackerWatchHistory.UpcomingPreview()
        history.upcomingPreview = preview
        history.preparingSnapshot = true
        let first = UpcomingTestGate()
        let slow = UpcomingTestGate()
        let started = UpcomingTestGate()
        let published = expectation(description: "Verified release appears while another schedule is blocked")
        let ids: [[MediaIdentity]] = ["1", "2", "3"].map { [.external(source: "tvdb", value: $0)] }
        let watch = try TrackerHistoryObservation(
            recordID: "watch", kind: .episode, identities: [.external(source: "series-tvdb:s1e1", value: "2")],
            season: 1, episode: 1, fact: .watched(at: Self.interval.start)
        )
        preview.publish(.init(shows: ids) { show in
            if show == ids[0] {
                await first.open()
                await slow.wait()
                return []
            }
            XCTAssertEqual(show, ids[1])
            return [watch]
        })
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/Views", json: """
            {"Items":[{"Id":"mixed","Name":"Mixed","CollectionType":"mixed","Type":"CollectionFolder"},
                      {"Id":"tv","Name":"TV","CollectionType":"tvshows"}]}
            """)
        http.stub(pathSuffix: "/Items", json: """
            {"Items":[{"Id":"a","Type":"Series","Name":"A","ProviderIds":{"Tvdb":"1"}},
                      {"Id":"b","Type":"Series","Name":"B","ProviderIds":{"Tvdb":"2"}},
                      {"Id":"c","Type":"Series","Name":"C","ProviderIds":{"Tvdb":"3"}}],"TotalRecordCount":3}
            """)
        http.stub(pathSuffix: "/Items", json: #"{"Items":[],"TotalRecordCount":0}"#)
        let session = UpcomingFixtureProvider(kind: .emby, items: []).session
        let provider = JellyfinProvider(session: session, accountID: "one", trackerWatchHistory: history, http: http)
        let account = ResolvedAccount(account: Account(id: "one", from: session), provider: provider)
        let episode = Self.episode()
        let load = Task {
            try await UpcomingFeedLoader.load(
                accounts: [account], watchlist: [], regionCode: nil, interval: Self.interval, now: Self.interval.start,
                requestedTitles: { [] }, isCurrent: { true }, onProgress: { releases in
                    XCTAssertEqual(releases.map(\.item.id), ["b"])
                    published.fulfill()
                }, schedule: { item, _ in
                    switch item.id {
                    case "a": await started.wait()
                    case "b": await first.wait()
                    default:
                        await started.open()
                        await slow.wait()
                        return []
                    }
                    return [episode]
                }
            )
        }
        await fulfillment(of: [published], timeout: 2)
        await slow.open()
        await first.open()
        let snapshot = try await load.value
        let catalog = try XCTUnwrap(http.sent.first { $0.path.hasSuffix("/Items") })
        XCTAssertEqual(catalog.queryItems.first { $0.name == "ParentId" }?.value, "tv")
        XCTAssertTrue(snapshot.releases.isEmpty)
    }

    func testStaleCachePublishesBeforeRefreshAndSuccessfulEmptyReplacesIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = UpcomingFeedCache(directory: directory)
        await cache.save(
            releases: [Self.release("cached")], failedSourceCount: 0, scope: "scope", namespace: nil,
            savedAt: Date().addingTimeInterval(-7 * 60 * 60)
        )
        let model = UpcomingFeedModel(cache: cache)
        let gate = UpcomingTestGate()
        let entered = expectation(description: "Stale snapshot rendered before network")
        let refresh = Task {
            await model.refresh(scope: "runtime", namespace: nil, cacheScope: "scope", isCurrent: { true }) {
                entered.fulfill()
                await gate.wait()
                return .init()
            }
        }
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertEqual(model.releases.map(\.item.id), ["cached"])
        XCTAssertTrue(model.isLoading)
        await gate.open()
        await refresh.value
        XCTAssertTrue(model.releases.isEmpty)
        let restored = UpcomingFeedModel(cache: cache)
        await restored.refresh(scope: "runtime", namespace: nil, cacheScope: "scope", isCurrent: { true }) {
            XCTFail("A completed empty result must replace the old cache")
            return .init()
        }
        XCTAssertTrue(restored.releases.isEmpty)
    }

    func testExplicitInvalidationCannotBeSatisfiedByFreshDiskCache() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = UpcomingFeedCache(directory: directory)
        await cache.save(
            releases: [Self.release("old")], failedSourceCount: 0,
            scope: "scope", namespace: nil, savedAt: Date()
        )
        let model = UpcomingFeedModel(cache: cache)
        model.refreshRevision += 1
        let fresh = Self.release("fresh")
        await model.refresh(scope: "runtime", namespace: nil, cacheScope: "scope", isCurrent: { true }) {
            .init(releases: [fresh])
        }
        XCTAssertEqual(model.releases.map(\.item.id), ["fresh"])
    }
}

private actor UpcomingTestGate {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuations.append($0) }
    }
    func open() {
        isOpen = true
        for continuation in continuations { continuation.resume() }
        continuations = []
    }
}

actor UpcomingFixtureProvider: LibraryItemBatchProviding, SeriesScheduleMetadataProviding {
    nonisolated let trackerWatchHistory: TrackerWatchHistory?
    nonisolated let session: UserSession
    nonisolated let kind: ProviderKind
    nonisolated let connectionLocality: SourceLocality = .remote
    private let catalog: [MediaItem]
    private let continuing: [MediaItem]
    private let childItems: [String: [MediaItem]]
    private let failingChildID: String?
    private let childError: AppError
    private var skipFirstFailure: Bool
    private let failsContinuing: Bool
    private let availableLibraries: [MediaLibrary]
    private let failsLibraries: Bool
    private let denyBatch: Bool
    private let seriesIDs: [String: [String: String]]
    private(set) var identityRequests: [[String]] = []
    private(set) var pages: [Int] = []
    private(set) var batches = 0
    private(set) var childReads = 0
    private(set) var libraryReads = 0
    private(set) var playbackReads = 0
    private(set) var historyReads = 0
    private var childGate: UpcomingTestGate?
    fileprivate func holdChildren(until gate: UpcomingTestGate) { childGate = gate }

    init(
        kind: ProviderKind, items: [MediaItem], continuing: [MediaItem] = [], failsContinuing: Bool = false,
        libraries: [MediaLibrary] = [.init(id: "shows", title: "Shows", kind: .series)],
        failsLibraries: Bool = false, children: [String: [MediaItem]] = [:], failingChildID: String? = nil,
        childError: AppError = .invalidResponse, skipFirstFailure: Bool = false, history: TrackerWatchHistory? = nil,
        denyBatch: Bool = false, seriesIDs: [String: [String: String]] = [:]
    ) {
        trackerWatchHistory = history
        self.denyBatch = denyBatch
        self.seriesIDs = seriesIDs
        self.kind = kind
        catalog = items
        self.continuing = continuing
        childItems = children
        self.failingChildID = failingChildID
        self.childError = childError
        self.skipFirstFailure = skipFirstFailure
        self.failsContinuing = failsContinuing
        availableLibraries = libraries
        self.failsLibraries = failsLibraries
        session = UserSession(
            server: .init(
                id: "server", name: "Fixture", baseURL: URL(string: "https://example.invalid")!, provider: kind),
            userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "fixture"
        )
    }
    func libraries() async throws -> [MediaLibrary] {
        libraryReads += 1
        if failsLibraries { throw AppError.invalidResponse }
        return availableLibraries
    }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        pages.append(page.startIndex)
        return .init(
            items: Array(catalog.dropFirst(page.startIndex).prefix(page.limit)),
            startIndex: page.startIndex, totalCount: catalog.count
        )
    }
    func item(id: String) async throws -> MediaItem {
        guard let item = catalog.first(where: { $0.id == id }) else { throw AppError.notFound }
        return item
    }
    func seriesScheduleItems(for ids: [String]) async throws -> [String: MediaItem] {
        identityRequests.append(ids)
        if denyBatch { throw AppError.serverUnreachable }
        return Dictionary(uniqueKeysWithValues: ids.compactMap { id in
            guard let values = seriesIDs[id] else { return nil }
            return (id, MediaItem(id: id, title: id, kind: .series, tags: ["Anime"], providerIDs: values))
        })
    }
    func libraryItems(ids: [String]) async throws -> [MediaItem] {
        batches += 1
        if denyBatch { throw AppError.accessRestricted }
        let wanted = Set(ids)
        return catalog.filter { wanted.contains($0.id) }
    }
    func continueWatching(limit: Int) async throws -> [MediaItem] {
        historyReads += 1
        if failsContinuing { throw AppError.invalidResponse }
        return continuing
    }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func children(of itemID: String) async throws -> [MediaItem] {
        childReads += 1
        await childGate?.wait()
        if itemID == failingChildID {
            if !skipFirstFailure { throw childError }
            skipFirstFailure = false
        }
        return childItems[itemID] ?? []
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest {
        playbackReads += 1
        throw AppError.notFound
    }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    nonisolated func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}
