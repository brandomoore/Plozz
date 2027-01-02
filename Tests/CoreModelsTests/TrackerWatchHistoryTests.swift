import XCTest
@testable import CoreModels

@MainActor
final class TrackerWatchHistoryTests: XCTestCase {
    func testQuickResumeRefreshRequiresTheRightShowAndDoesNotRegressLocalPlayback() throws {
        let history = TrackerWatchHistory(enabled: true)
        let pause = try TrackerHistoryObservation(
            recordID: "resume/7", kind: .episode, identities: [.external(source: "series-tvdb:s1e2", value: "100")],
            season: 1, episode: 2, requiresExactEpisodeIdentity: true, fact: .pausedProgress(60, at: .now))
        history.install(.init(reads: [.partialTrakt(connectionID: "viewer", observations: [pause])]))
        let episode = MediaItem(id: "a", title: "A", kind: .episode, seasonNumber: 1, episodeNumber: 2,
                                runtime: 1000, providerIDs: ["SeriesTvdb": "100"])
        var other = episode
        other.providerIDs = ["SeriesTvdb": "200"]
        var newer = episode
        newer.resumePosition = 800
        newer.lastPlayedAt = .distantFuture
        var next = episode
        next.episodeNumber = 3
        let cards = history.updatingResumes(in: [other, episode, newer, next], policy: .default)
        XCTAssertEqual(cards.map(\.resumePosition), [nil, 600, 800, nil])
    }

    func testRefreshingTraktProgressReindexesChangedTargetsAndKeepsPriorReadersIsolated() throws {
        let history = TrackerWatchHistory(enabled: true)
        let first = MediaItem(id: "a", title: "A", kind: .movie, runtime: 1000, providerIDs: ["Tmdb": "12"])
        let second = MediaItem(id: "b", title: "B", kind: .movie, runtime: 1000, providerIDs: ["Tmdb": "13"])
        func update(_ id: String, percent: Double) throws -> TrackerWatchHistory.Index {
            let pause = try TrackerHistoryObservation(recordID: "resume/1", kind: .movie,
                identities: [.external(source: "tmdb", value: id)], fact: .pausedProgress(percent, at: .now))
            let index = TrackerWatchHistory.Index(
                reads: [.partialTrakt(connectionID: "viewer", observations: [pause])], reusing: history
            )
            history.install(index)
            return index
        }
        let original = try update("12", percent: 20)
        _ = try update("12", percent: 60)
        XCTAssertEqual(original.project(first).resumePosition, 200)
        XCTAssertEqual(history.project(first).resumePosition, 600)
        _ = try update("13", percent: 80)
        XCTAssertNil(history.project(first).resumePosition)
        XCTAssertEqual(history.project(second).resumePosition, 800)
    }

    func testDismissalTargetsOnlyTraktPauseAndHidesSuccessorUntilNewPlayback() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let key = UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let date = Date(timeIntervalSince1970: 100)
        let episode = MediaItem(id: "e", title: "Episode", kind: .episode, seasonNumber: 1, episodeNumber: 2,
                                runtime: 1000, providerIDs: ["SeriesTvdb": "100"])
        let pause = try TrackerHistoryObservation(
            recordID: "resume/7", kind: .episode, identities: [.external(source: "series-tvdb:s1e2", value: "100")],
            season: 1, episode: 2, requiresExactEpisodeIdentity: true, fact: .pausedProgress(30, at: date))
        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "a", observations: [pause], expectedCount: 1)])
        var deliveries: [TrackerHistoryObservation?] = []
        history.configureDismissal(key: key) { deliveries.append($0) }
        let projected = history.project(episode)
        try await history.dismiss(projected)
        XCTAssertEqual(deliveries, [pause])
        XCTAssertTrue(history.visibleEntries([projected, episode]).isEmpty)
        var newer = projected
        newer.lastPlayedAt = Date().addingTimeInterval(60)
        XCTAssertEqual(history.visibleEntries([newer]).count, 1)
        history.configureDismissal(key: nil) { _ in XCTFail() }
        XCTAssertFalse(history.canDismiss(episode))
        XCTAssertEqual(history.visibleEntries([projected]).count, 1)
        history.configureDismissal(key: key) { deliveries.append($0) }
        XCTAssertTrue(history.visibleEntries([episode]).isEmpty)
        try await history.dismiss(episode)
        XCTAssertEqual(deliveries, [pause, nil])
    }

    func testLegacyPreferenceSurvivesToggleAndIsScopedToProfile() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let primary = PlaybackSettingsStore(defaults: defaults)
        defaults.set(Data(#"{"syncWatchAcrossServers":false}"#.utf8), forKey: "com.plozz.playbackSettings")
        let playback = PlaybackSettingsModel(store: primary)
        XCTAssertFalse(playback.trackerWatchHistory.enabled)
        playback.settings.trackerOnlyWatchHistory = true
        XCTAssertTrue(playback.trackerWatchHistory.enabled)
        XCTAssertTrue(PlaybackSettingsModel(store: primary).trackerWatchHistory.enabled)
        XCTAssertFalse(PlaybackSettingsStore(defaults: defaults, namespace: "guest").load().trackerOnlyWatchHistory)
        playback.settings.trackerOnlyWatchHistory = false
        XCTAssertFalse(primary.load().syncWatchAcrossServers)
        playback.settings.syncWatchAcrossServers = true
        playback.settings.trackerOnlyWatchHistory = true
        XCTAssertFalse(PlaybackSettingsStore.currentSyncAcrossServers(defaults: defaults))
        playback.settings.trackerOnlyWatchHistory = false
        XCTAssertTrue(PlaybackSettingsStore.currentSyncAcrossServers(defaults: defaults))
    }

    func testNoTrackerStripsOnlyWatchDataIncludingAlternateSource() {
        var movie = MediaItem(id: "m", title: "Movie", kind: .movie, resumePosition: 85, isPlayed: true)
        movie.isFavorite = true
        movie.isServerWatchHistoryMember = true
        movie.librarySortValues = .init(playCount: 7, watched: true)
        movie.sources = [.init(accountID: "a", itemID: "other", resumePosition: 65, isPlayed: true)]
        let history = TrackerWatchHistory(enabled: true)
        let result = history.project(movie)
        XCTAssertNil(result.resumePosition)
        XCTAssertFalse(result.isPlayed)
        XCTAssertNil(result.sources.first?.resumePosition)
        XCTAssertEqual(result.sources.first?.isPlayed, false)
        XCTAssertFalse(result.isServerWatchHistoryMember)
        XCTAssertEqual(result.librarySortValues?.playCount, 0)
        XCTAssertTrue(result.isFavorite)
        history.setEnabled(false)
        XCTAssertEqual(history.project(movie), movie)
    }

    func testLatestTrackerEvidenceDeterminesResumeRegardlessOfReaderOrder() throws {
        let movie = MediaItem(id: "m", title: "Movie", kind: .movie, runtime: 1_000,
                              resumePosition: 800, providerIDs: ["TMDb": "12"])
        func snapshot(_ name: String, _ fact: TrackerHistoryObservation.Fact) throws -> TrackerHistorySnapshot {
            try .init(trackerID: name, connectionID: "connection", observations: [
                .init(recordID: "r", kind: .movie, identities: [.external(source: "tmdb", value: "12")], fact: fact)
            ], expectedCount: 1)
        }
        let history = TrackerWatchHistory(enabled: true)
        let older = Date(timeIntervalSince1970: 100), newer = Date(timeIntervalSince1970: 200)
        let completed = try snapshot("simkl", .watched(at: older))
        let rewatch = try snapshot("trakt", .pausedPercentage(percent: 15, updatedAt: newer))
        for snapshots in [[rewatch, completed], [completed, rewatch]] {
            history.replace(snapshots: snapshots)
            let projected = history.project(movie)
            XCTAssertEqual(projected.resumePosition, 150)
            XCTAssertEqual(projected.lastPlayedAt, newer)
            XCTAssertTrue(projected.hasBeenPlayed)
            XCTAssertFalse(projected.isPlayed)
        }
        history.replace(snapshots: [rewatch, try snapshot("simkl", .watched(at: newer))])
        XCTAssertTrue(history.project(movie).isPlayed)
        XCTAssertNil(history.project(movie).resumePosition)
        var other = movie
        other.providerIDs = ["TMDb": "13"]
        XCTAssertFalse(history.project(other).hasBeenPlayed)
        XCTAssertNil(history.project(other).resumePosition)
    }

    func testSameMovieAcrossSourcesUsesEachFilesRuntimeInsteadOfItsServersHistory() throws {
        let history = TrackerWatchHistory(enabled: true)
        let ids = [MediaIdentity.external(source: "tmdb", value: "12")]
        let percent = try TrackerHistorySnapshot(trackerID: "trakt", connectionID: "t", observations: [
            .init(recordID: "paused", kind: .movie, identities: ids, fact: .pausedPercentage(percent: 25, updatedAt: nil))
        ], expectedCount: 1)
        let seconds = try TrackerHistorySnapshot(trackerID: "wetrakr", connectionID: "w", observations: [
            .init(recordID: "resume", kind: .movie, identities: ids,
                  fact: .resume(seconds: 600, runtime: 1_000, updatedAt: Date(timeIntervalSince1970: 42)))
        ], expectedCount: 1)
        history.replace(snapshots: [percent, seconds])
        let kinds: [ProviderKind] = [.plex, .jellyfin, .emby, .silo, .mediaShare, .plex]
        for (index, kind) in kinds.enumerated() {
            let runtime: Double = index.isMultiple(of: 2) ? 1_000 : 1_200
            let item = MediaItem(id: "local-\(index)", title: "Movie", kind: .movie, runtime: runtime,
                                 resumePosition: 80, isPlayed: true, providerIDs: ["TMDb": "12"],
                                 sourceAccountID: "\(kind.rawValue)-\(index)")
            let projected = history.project(item)
            XCTAssertFalse(projected.isPlayed)
            XCTAssertEqual(projected.resumePosition, runtime == 1_000 ? 600 : 300)
            XCTAssertEqual(projected.sourceAccountID, item.sourceAccountID)
        }
    }

    func testAnimeProgressUsesTheMatchedSeriesAndUnambiguousNumberingOnly() throws {
        let history = TrackerWatchHistory(enabled: true)
        history.replace(snapshots: [try .init(trackerID: "anilist", connectionID: "a", observations: [
            .init(recordID: "show", kind: .series, identities: [.external(source: "anilist", value: "12")],
                  fact: .animeList(.init(status: .watching, episodesWatched: 3, repeats: nil, score: nil, updatedAt: nil)))
        ], expectedCount: 1)])
        var episode = MediaItem(id: "e", title: "Episode", kind: .episode, seasonNumber: 1, episodeNumber: 3,
                                episodeOrdering: .aired, providerIDs: ["SeriesAniList": "12"])
        XCTAssertTrue(history.project(episode).isPlayed)
        episode.episodeNumber = 4
        XCTAssertFalse(history.project(episode).isPlayed)
        episode.seasonNumber = 2
        episode.episodeNumber = 1
        XCTAssertFalse(history.project(episode).isPlayed)
        episode.seasonNumber = 1
        episode.providerIDs = ["SeriesAniList": "13"]
        XCTAssertFalse(history.project(episode).isPlayed)
    }

    func testParentOnlyTraktAndSimklWatchesAreDisplayEvidenceOnlyForOneNumberedEpisode() throws {
        let history = TrackerWatchHistory(enabled: true)
        let record = try TrackerHistoryObservation(
            recordID: "watch", kind: .episode,
            identities: [.external(source: "series-tmdb:s1e2", value: "100"),
                         .external(source: "series-tvdb:s1e2", value: "101"),
                         .external(source: "tmdb:s1e2", value: "200")],
            season: 1, episode: 2, requiresExactEpisodeIdentity: true, fact: .watched(at: nil)
        )
        var episode = MediaItem(id: "e", title: "Episode", kind: .episode, seasonNumber: 1, episodeNumber: 2,
                                providerIDs: ["SeriesTmdb": "100"])
        for tracker in ["other", "trakt", "simkl"] {
            history.replace(snapshots: [try .init(trackerID: tracker, connectionID: "viewer",
                                                  observations: [record], expectedCount: 1)])
            XCTAssertEqual(history.project(episode).isPlayed, tracker != "other")
            XCTAssertFalse(record.matches(episode), "Display evidence must not authorize a server write")
        }
        episode.episodeNumberEnd = 3
        XCTAssertFalse(history.project(episode).isPlayed)
        episode.episodeNumberEnd = nil
        episode.episodeOrdering = .dvd
        XCTAssertFalse(history.project(episode).isPlayed)
        episode.episodeOrdering = nil
        episode.providerIDs["SeriesTvdb"] = "999"
        XCTAssertFalse(history.project(episode).isPlayed)
        episode.providerIDs = ["SeriesTmdb": "100", "Tmdb": "999"]
        XCTAssertFalse(history.project(episode).isPlayed)
    }

    func testTargetedProgressRequiresCompatibleNumberingAndUnambiguousHistory() throws {
        let history = TrackerWatchHistory(enabled: true)
        let watch = try TrackerHistoryObservation(
            recordID: "watch", kind: .episode,
            identities: [.external(source: "series-tvdb:s1e5", value: "7"),
                         .external(source: "series-tmdb:s1e5", value: "8")],
            season: 1, episode: 5, fact: .watched(at: nil)
        )
        let trakt = try TrackerHistorySnapshot(trackerID: "trakt", connectionID: "viewer",
                                               observations: [watch], expectedCount: 1)
        history.replace(snapshots: [trakt])
        var show = MediaItem(id: "s", title: "Series", kind: .series, providerIDs: ["Tvdb": "7"])
        XCTAssertEqual(history.episodeProgress(for: show)?.watched, .init(season: 1, episode: 5))
        show.providerIDs["Tmdb"] = "9"
        XCTAssertNil(history.episodeProgress(for: show))
        show.providerIDs["Tmdb"] = "8"
        show.episodeOrdering = .dvd
        XCTAssertNil(history.episodeProgress(for: show))
        show.episodeOrdering = nil
        history.replace(snapshots: [trakt, try .init(trackerID: "simkl", connectionID: "other",
                                                      observations: [watch], expectedCount: 1)])
        XCTAssertEqual(history.episodeProgress(for: show)?.watches, [.init(season: 1, episode: 5)])
    }

    func testSeriesProjectionAndProgressKeepConflictingAliasesSeparate() throws {
        let history = TrackerWatchHistory(enabled: true)
        let watches = try (1...3).map { number in
            try TrackerHistoryObservation(recordID: "\(number)", kind: .episode,
                identities: [.external(source: "series-tvdb:s1e\(number)", value: "7"),
                             .external(source: "series-tmdb:s1e\(number)", value: number == 3 ? "9" : "8")],
                season: 1, episode: number, fact: .watched(at: Date(timeIntervalSince1970: Double(number))))
        }
        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer",
                                              observations: watches, expectedCount: watches.count)])
        let show = MediaItem(id: "s", title: "Show", kind: .series, providerIDs: ["Tvdb": "7", "Tmdb": "8"])
        XCTAssertEqual(history.project(show).lastPlayedAt, Date(timeIntervalSince1970: 2))
        XCTAssertEqual(history.episodeProgress(for: show)?.watches.map(\.episode), [2, 1])
    }

    func testEveryTrackerCanTargetItsVerifiedProgressWithoutInventingEpisodes() throws {
        let history = TrackerWatchHistory(enabled: true)
        let show = MediaItem(id: "s", title: "Series", kind: .series, episodeOrdering: .aired,
                             providerIDs: ["Tmdb": "8", "AniList": "9", "MyAnimeList": "10"])
        let date = Date(timeIntervalSince1970: 50)
        var snapshots: [TrackerHistorySnapshot] = []
        for id in ["trakt", "simkl", "mdblist", "publicmetadb", "wetrakr", "anilist", "myanimelist"] {
            let watch: TrackerHistoryObservation
            if id == "anilist" || id == "myanimelist" {
                watch = try .init(recordID: "list/1", kind: .series, identities: [
                    .external(source: id, value: id == "anilist" ? "9" : "10")
                ], fact: .animeList(.init(status: .watching, episodesWatched: 5, repeats: nil, score: nil, updatedAt: date)))
            } else {
                watch = try .init(recordID: "watch/1", kind: .episode,
                                  identities: [.external(source: "series-tmdb:s1e5", value: "8")],
                                  season: 1, episode: 5, fact: .watched(at: date))
            }
            let snapshot = try TrackerHistorySnapshot(trackerID: id, connectionID: id,
                                                      observations: [watch], expectedCount: 1)
            snapshots.append(snapshot)
            history.replace(snapshots: [snapshot])
            XCTAssertEqual(history.episodeProgress(for: show)?.watched, .init(season: 1, episode: 5), id)
        }
        history.replace(snapshots: snapshots)
        XCTAssertEqual(history.episodeProgress(for: show)?.latestActivity, date)
        let count = try TrackerHistoryObservation(recordID: "count", kind: .series,
            identities: [.external(source: "tmdb", value: "8")], fact: .episodeCount(watched: 10, repeats: nil))
        history.replace(snapshots: [try .init(trackerID: "simkl", connectionID: "other",
                                              observations: [count], expectedCount: 1)])
        XCTAssertNil(history.episodeProgress(for: show))
    }

    func testCatalogueTotalIsNotProofOfCompletingALibraryRoster() throws {
        let history = TrackerWatchHistory(enabled: true)
        history.replace(snapshots: [try .init(trackerID: "simkl", connectionID: "viewer", observations: [
            .init(recordID: "count", kind: .series, identities: [.external(source: "tvdb", value: "7")],
                  fact: .episodeCount(watched: 2, repeats: nil))
        ], expectedCount: 1)])
        var show = MediaItem(id: "show", title: "Series", kind: .series, isPlayed: true, providerIDs: ["Tvdb": "7"])
        show.catalogEpisodeCount = 2
        let projected = history.project(show)
        XCTAssertTrue(projected.hasBeenPlayed)
        XCTAssertFalse(projected.isPlayed)
        XCTAssertNil(projected.unwatchedEpisodeCount)
        XCTAssertNil(projected.playedPercentage)
    }

    func testListMembershipNeverMarksAWatchOrCreatesResume() throws {
        let history = TrackerWatchHistory(enabled: true)
        let snapshot = try TrackerHistorySnapshot(trackerID: "simkl", connectionID: "s", observations: [
            .init(recordID: "list", kind: .movie, identities: [.external(source: "tmdb", value: "12")],
                  fact: .listState(.completed))
        ], expectedCount: 1)
        history.replace(snapshots: [snapshot])
        let before = history.revision
        history.replace(snapshots: [snapshot])
        XCTAssertEqual(history.revision, before)
        let item = history.project(MediaItem(id: "m", title: "Movie", kind: .movie, resumePosition: 60,
                                             isPlayed: true, providerIDs: ["TMDb": "12"]))
        XCTAssertFalse(item.isPlayed)
        XCTAssertNil(item.resumePosition)
    }
}
