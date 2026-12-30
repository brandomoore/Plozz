import XCTest
import CoreModels
@testable import FeatureHomeCore

final class SeriesResumeTests: XCTestCase {
    func testLiveResumeReplacesAutomaticCachedSeasonButNotUserSelection() {
        let seasons = [1, 4].map { (number: Int) in
            MediaItem(id: "s\(number)", title: "Season \(number)", kind: .season, seasonNumber: number)
        }
        let resume = MediaItem(
            id: "s4e1", title: "Resume", kind: .episode,
            seasonNumber: 4, episodeNumber: 1, seasonID: "s4"
        )
        for userSelected in [false, true] {
            XCTAssertEqual(
                SeriesResume.openingSeasonID(
                    seasons: seasons,
                    episodes: [],
                    selectedSeasonID: "s1",
                    preserveSelection: userSelected,
                    initialSeasonID: nil,
                    initialEpisode: nil,
                    resumeEpisode: resume
                ),
                userSelected ? "s1" : "s4"
            )
        }
        XCTAssertEqual(
            SeriesResume.openingSeasonID(
                seasons: seasons,
                episodes: [],
                selectedSeasonID: nil,
                preserveSelection: false,
                initialSeasonID: "s1",
                initialEpisode: nil,
                resumeEpisode: resume
            ),
            "s1",
            "An explicit Go to Season destination still takes precedence"
        )
    }

    func testEpisodeNumberFallbackCannotTurnS4E1IntoS1E1() {
        let target = MediaItem(
            id: "resume", title: "Resume", kind: .episode,
            seasonNumber: 4, episodeNumber: 1
        )
        let wrongSeason = MediaItem(
            id: "s1e1", title: "Pilot", kind: .episode,
            seasonNumber: 1, episodeNumber: 1
        )
        XCTAssertNil(SeriesEpisodeEntry.episode(matching: target, in: [wrongSeason]))
    }

    func testPlayableSeedRetainsProgressAndRequiresTheSameLibrarySource() {
        let show = MediaItem(id: "show", title: "Show", kind: .series, sourceAccountID: "plex")
        var target = MediaItem(
            id: "s4e1", title: "Resume", kind: .episode,
            seasonNumber: 4, episodeNumber: 1,
            seriesID: show.id, resumePosition: 867,
            sourceAccountID: "plex"
        )
        XCTAssertEqual(SeriesEpisodeEntry.playableSeed(target, for: show)?.resumePosition, 867)
        target.sourceAccountID = "other"
        XCTAssertNil(SeriesEpisodeEntry.playableSeed(target, for: show))
        target.sourceAccountID = "plex"
        target.seriesID = "other-show"
        XCTAssertNil(SeriesEpisodeEntry.playableSeed(target, for: show))
    }

    func testFirstFrameEpisodeRespectsExplicitEpisodeAndSeasonDestinations() {
        let show = MediaItem(id: "show", title: "Show", kind: .series, sourceAccountID: "plex")
        let resume = MediaItem(
            id: "s4e1", title: "Resume", kind: .episode,
            seasonNumber: 4, episodeNumber: 1,
            seriesID: show.id, sourceAccountID: "plex"
        )
        var tapped = resume
        tapped.id = "s1e2"
        tapped.seasonNumber = 1
        tapped.episodeNumber = 2
        XCTAssertEqual(
            SeriesEpisodeEntry.openingSeed(
                for: show, initialEpisode: tapped, initialSeasonID: nil, resumeEpisode: resume
            )?.id,
            tapped.id
        )
        XCTAssertNil(SeriesEpisodeEntry.openingSeed(
            for: show, initialEpisode: nil, initialSeasonID: "s1", resumeEpisode: resume
        ))
        XCTAssertEqual(
            SeriesEpisodeEntry.openingSeed(
                for: show, initialEpisode: nil, initialSeasonID: nil, resumeEpisode: resume
            )?.id,
            resume.id
        )
    }

    private func episode(
        _ id: String,
        number: Int,
        played: Bool = false,
        percentage: Double? = nil,
        resume: TimeInterval? = nil,
        playedAt: Date? = nil
    ) -> MediaItem {
        MediaItem(
            id: id,
            title: "Episode \(number)",
            kind: .episode,
            episodeNumber: number,
            resumePosition: resume,
            playedPercentage: percentage,
            isPlayed: played,
            lastPlayedAt: playedAt
        )
    }

    func testEpisodeEntryUsesLoadedWatchStateInsteadOfTheNavigationSnapshot() throws {
        for initiallyPlayed in [false, true] {
            let tapped = episode("e4", number: 4, played: initiallyPlayed, resume: 120)
            let mutation = MediaItemMutation(
                itemIDs: [tapped.id], played: !initiallyPlayed, resumePosition: 0
            )
            let loaded = mutation.applied(to: tapped)
            let resolved = try XCTUnwrap(SeriesEpisodeEntry.resolvedOpeningEpisode(
                initialEpisode: tapped, initialSeasonID: nil, resumeEpisode: nil, in: [loaded]
            ))
            XCTAssertEqual(resolved.id, tapped.id)
            XCTAssertEqual(resolved.isPlayed, !initiallyPlayed)
            XCTAssertNil(resolved.resumePosition)
        }
    }

    func testEpisodeEntryKeepsLiveResumeProgressWithoutRestoringTheOldSnapshot() throws {
        let tapped = episode("e4", number: 4, resume: 120)
        var liveResume = tapped
        liveResume.resumePosition = 867
        liveResume.playedPercentage = 0.5
        var sparse = tapped
        sparse.resumePosition = nil
        sparse.overview = "Loaded metadata"
        for explicitEpisode in [MediaItem?.none, tapped] {
            let resolved = try XCTUnwrap(SeriesEpisodeEntry.resolvedOpeningEpisode(
                initialEpisode: explicitEpisode, initialSeasonID: nil,
                resumeEpisode: liveResume, in: [sparse]
            ))
            XCTAssertEqual(resolved.resumePosition, 867)
            XCTAssertEqual(resolved.playedPercentage, 0.5)
            XCTAssertEqual(resolved.overview, sparse.overview)
        }
    }

    func testCompletingTheAutomaticResumeEpisodeReleasesPlayButAnExplicitEntryStillWins() {
        let current = episode("e4", number: 4, percentage: 0.4, resume: 600)
        let following = episode("e5", number: 5)
        let finished = MediaItemMutation(
            itemIDs: [current.id], played: true, resumePosition: 0, playedPercentage: 1
        ).applied(to: current)
        let pool = [finished, following]
        XCTAssertNil(SeriesEpisodeEntry.resolvedOpeningEpisode(
            initialEpisode: nil, initialSeasonID: nil, resumeEpisode: finished, in: pool
        ))
        XCTAssertEqual(SeriesResume.nextUp(in: pool)?.id, following.id)
        XCTAssertEqual(SeriesEpisodeEntry.resolvedOpeningEpisode(
            initialEpisode: current, initialSeasonID: nil, resumeEpisode: finished, in: pool
        )?.id, current.id)
    }

    func testEpisodeEntryDoesNotCopyResumeStateFromAnotherEpisodeOrAccount() throws {
        var tapped = episode("e4", number: 4)
        tapped.sourceAccountID = "plex"
        var loaded = tapped
        loaded.isPlayed = true
        var otherEpisode = tapped
        otherEpisode.id = "e5"
        otherEpisode.episodeNumber = 5
        var otherAccount = tapped
        otherAccount.sourceAccountID = "jellyfin"
        for resume in [otherEpisode, otherAccount] {
            let resolved = try XCTUnwrap(SeriesEpisodeEntry.resolvedOpeningEpisode(
                initialEpisode: tapped, initialSeasonID: nil, resumeEpisode: resume, in: [loaded]
            ))
            XCTAssertEqual(resolved.id, loaded.id)
            XCTAssertEqual(resolved.sourceAccountID, loaded.sourceAccountID)
            XCTAssertTrue(resolved.isPlayed)
        }
        XCTAssertNil(SeriesEpisodeEntry.resolvedOpeningEpisode(
            initialEpisode: nil, initialSeasonID: "explicit-season", resumeEpisode: tapped, in: [loaded]
        ))
    }

    private func day(_ offset: Int) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + Double(offset) * 86_400)
    }

    func testEpisodeEntryMapsAcrossServerSpecificIDsBySeasonAndEpisodeNumber() {
        let tapped = MediaItem(
            id: "plex-e5",
            title: "Episode 5",
            kind: .episode,
            seasonNumber: 1,
            episodeNumber: 5,
            seriesID: "plex-show",
            seasonID: "plex-season",
            sourceAccountID: "plex"
        )
        let activeSeason = MediaItem(
            id: "jellyfin-season",
            title: "Season 1",
            kind: .season,
            seasonNumber: 1
        )
        let activeEpisodes = [
            episode(tapped.id, number: 4),
            episode("jellyfin-e5", number: 5),
            episode("jellyfin-e6", number: 6),
        ].map { $0.taggingSource("jellyfin") }

        XCTAssertEqual(
            SeriesEpisodeEntry.seasonID(
                initialEpisode: tapped,
                initialSeasonID: tapped.seasonID,
                seasons: [activeSeason]
            ),
            activeSeason.id
        )
        XCTAssertEqual(
            SeriesEpisodeEntry.episode(matching: tapped, in: activeEpisodes)?.id,
            "jellyfin-e5"
        )
    }

    // MARK: nextUp selection

    func testNextUpPicksFirstInProgressByPercentage() {
        let items = [
            episode("e1", number: 1, played: true, percentage: 1),
            episode("e2", number: 2, percentage: 0.4),
            episode("e3", number: 3),
        ]
        XCTAssertEqual(SeriesResume.nextUp(in: items)?.id, "e2")
    }

    func testNextUpPicksInProgressByResumePositionEvenIfNoPercentage() {
        let items = [
            episode("e1", number: 1, played: true),
            episode("e2", number: 2, resume: 600),
            episode("e3", number: 3),
        ]
        XCTAssertEqual(SeriesResume.nextUp(in: items)?.id, "e2")
    }

    func testNextUpFallsBackToFirstUnwatchedWhenNothingInProgress() {
        let items = [
            episode("e131", number: 131, played: true, percentage: 1),
            episode("e132", number: 132),
            episode("e133", number: 133),
        ]
        XCTAssertEqual(SeriesResume.nextUp(in: items)?.id, "e132")
    }

    func testNextUpPrefersInProgressOverEarlierUnwatched() {
        let items = [
            episode("e1", number: 1),
            episode("e2", number: 2, percentage: 0.5),
        ]
        XCTAssertEqual(SeriesResume.nextUp(in: items)?.id, "e2")
    }

    func testNextUpReturnsLastWhenEverythingWatched() {
        let items = [
            episode("e1", number: 1, played: true, percentage: 1),
            episode("e2", number: 2, played: true, percentage: 1),
            episode("e3", number: 3, played: true, percentage: 1),
        ]
        XCTAssertEqual(SeriesResume.nextUp(in: items)?.id, "e3")
    }

    func testNextUpReturnsNilForEmpty() {
        XCTAssertNil(SeriesResume.nextUp(in: []))
    }

    func testPlayedItemIsNotInProgressEvenWithResumePosition() {
        let item = episode("e1", number: 1, played: true, percentage: 0.5, resume: 300)
        XCTAssertFalse(SeriesResume.isInProgress(item))
    }

    func testFullyProgressedItemIsNotInProgress() {
        XCTAssertFalse(SeriesResume.isInProgress(episode("e1", number: 1, percentage: 1)))
    }

    func testZeroProgressItemIsNotInProgress() {
        XCTAssertFalse(SeriesResume.isInProgress(episode("e1", number: 1, percentage: 0, resume: 0)))
    }

    // MARK: container progress

    private func season(
        _ id: String,
        number: Int,
        played: Bool = false,
        percentage: Double? = nil,
        hasBeenPlayed: Bool = false
    ) -> MediaItem {
        MediaItem(
            id: id,
            title: "Season \(number)",
            kind: .season,
            seasonNumber: number,
            playedPercentage: percentage,
            isPlayed: played,
            hasBeenPlayed: hasBeenPlayed
        )
    }

    func testStartedSeasonIsInProgressWithoutPercentageOrResume() {
        XCTAssertTrue(
            SeriesResume.isInProgress(season("s3", number: 3, hasBeenPlayed: true))
        )
    }

    func testUntouchedSeasonIsNotInProgress() {
        XCTAssertFalse(SeriesResume.isInProgress(season("s1", number: 1)))
    }

    func testCompletedSeasonIsNotInProgress() {
        XCTAssertFalse(
            SeriesResume.isInProgress(
                season("s2", number: 2, played: true, percentage: 1, hasBeenPlayed: true)
            )
        )
    }

    func testSeasonsResolveToTheStartedOneNotTheFirstUnwatched() {
        let seasons = [
            season("s1", number: 1),
            season("s2", number: 2, played: true, percentage: 1, hasBeenPlayed: true),
            season("s3", number: 3, hasBeenPlayed: true)
        ]
        XCTAssertEqual(
            SeriesResume.nextUp(in: seasons)?.id, "s3",
            "a started season outranks an earlier never-started one"
        )
    }

    func testPlayedBeforeEpisodeIsNotInProgressWithoutResume() {
        var replayed = episode("e1", number: 1)
        replayed.hasBeenPlayed = true
        XCTAssertFalse(SeriesResume.isInProgress(replayed))
    }

    // MARK: recency

    func testResumesAfterTheMostRecentlyCompletedEpisode() {
        let items = [
            episode("e9", number: 9, played: true, playedAt: day(1)),
            episode("e10", number: 10, played: true, playedAt: day(5)),
            episode("e11", number: 11),
            episode("e12", number: 12)
        ]
        XCTAssertEqual(SeriesResume.nextUp(in: items)?.id, "e11")
    }

    func testOutOfOrderViewingResumesFromTheMostRecentNotTheEarliestGap() {
        let items = [
            episode("e1", number: 1, played: true, playedAt: day(1)),
            episode("e2", number: 2),
            episode("e3", number: 3),
            episode("e4", number: 4, played: true, playedAt: day(2)),
            episode("e5", number: 5, played: true, playedAt: day(9)),
            episode("e6", number: 6)
        ]
        XCTAssertEqual(
            SeriesResume.nextUp(in: items)?.id, "e6",
            "continue from the most recent watch, not the earliest unwatched episode"
        )
    }

    func testMostRecentInProgressWinsOverEarlierInProgress() {
        let items = [
            episode("e2", number: 2, percentage: 0.3, playedAt: day(1)),
            episode("e7", number: 7, percentage: 0.6, playedAt: day(4))
        ]
        XCTAssertEqual(SeriesResume.nextUp(in: items)?.id, "e7")
    }

    func testInProgressBeatsTheEpisodeAfterTheLastCompleted() {
        let items = [
            episode("e1", number: 1, percentage: 0.4, playedAt: day(1)),
            episode("e2", number: 2, played: true, playedAt: day(6)),
            episode("e3", number: 3)
        ]
        XCTAssertEqual(SeriesResume.nextUp(in: items)?.id, "e1")
    }

    func testFallsBackToListOrderWithoutTimestamps() {
        let items = [
            episode("e1", number: 1, played: true),
            episode("e2", number: 2, played: true),
            episode("e3", number: 3)
        ]
        XCTAssertEqual(SeriesResume.nextUp(in: items)?.id, "e3")
    }

    func testFallsBackToTheEarlierGapWhenNothingFollowsTheLastWatched() {
        let items = [
            episode("e1", number: 1),
            episode("e2", number: 2, played: true, playedAt: day(3))
        ]
        XCTAssertEqual(SeriesResume.nextUp(in: items)?.id, "e1")
    }

    // MARK: hasStarted / isFinished / restingHero

    private func show() -> MediaItem {
        MediaItem(id: "show", title: "Test Show", kind: .series)
    }

    func testHasStartedReadsSeasonsNotTheLoadedEpisodePool() {
        let seasons = [
            season("s1", number: 1, played: true, percentage: 1, hasBeenPlayed: true),
            season("s2", number: 2)
        ]
        let loadedSeasonTwoEpisodes = [episode("e1", number: 1), episode("e2", number: 2)]
        XCTAssertTrue(
            SeriesResume.hasStarted(seasons: seasons, episodes: loadedSeasonTwoEpisodes)
        )
    }

    func testEmptyShowIsNotFinished() {
        XCTAssertFalse(SeriesResume.isFinished(seasons: [], episodes: []))
        XCTAssertFalse(SeriesResume.hasStarted(seasons: [], episodes: []))
    }

    func testFinishedShowRestsOnTheSeries() {
        let seasons = [season("s1", number: 1, played: true, percentage: 1, hasBeenPlayed: true)]
        let episodes = [episode("e1", number: 1, played: true, playedAt: day(1))]
        XCTAssertEqual(
            SeriesResume.restingHero(series: show(), seasons: seasons, episodes: episodes).id,
            "show",
            "a finished series starts over — the episode pointer is stale"
        )
    }

    func testUnstartedShowRestsOnTheSeries() {
        let seasons = [season("s1", number: 1)]
        let episodes = [episode("e1", number: 1)]
        XCTAssertEqual(
            SeriesResume.restingHero(series: show(), seasons: seasons, episodes: episodes).id,
            "show"
        )
    }

    func testPartWatchedShowRestsOnTheResumeEpisode() {
        let seasons = [season("s1", number: 1, hasBeenPlayed: true)]
        let episodes = [
            episode("e1", number: 1, played: true, playedAt: day(2)),
            episode("e2", number: 2)
        ]
        XCTAssertEqual(
            SeriesResume.restingHero(series: show(), seasons: seasons, episodes: episodes).id,
            "e2"
        )
    }

    func testFlatShowWithNoSeasonsUsesItsEpisodes() {
        let episodes = [
            episode("e1", number: 1, played: true, playedAt: day(1)),
            episode("e2", number: 2)
        ]
        XCTAssertTrue(SeriesResume.hasStarted(seasons: [], episodes: episodes))
        XCTAssertEqual(
            SeriesResume.restingHero(series: show(), seasons: [], episodes: episodes).id,
            "e2"
        )
    }

    // MARK: season selection by recency

    /// A partially watched episode does not change Jellyfin’s `UnplayedItemCount` or Plex’s
    /// `viewedLeafCount` until it counts as completed.
    func testPicksTheMostRecentlyPlayedSeasonEvenWhenItReportsNoProgress() {
        var s1 = season("s1", number: 1, hasBeenPlayed: true)
        s1.lastPlayedAt = day(1)
        var s3 = season("s3", number: 3)
        s3.lastPlayedAt = day(30)

        XCTAssertEqual(
            SeriesResume.nextUp(in: [s1, season("s2", number: 2), s3])?.id, "s3",
            "the season last played wins over an earlier one that merely has completed episodes"
        )
    }

    func testMostRecentlyPlayedSkipsCompletedSeasons() {
        var s1 = season("s1", number: 1, played: true, percentage: 1, hasBeenPlayed: true)
        s1.lastPlayedAt = day(30)
        var s2 = season("s2", number: 2, hasBeenPlayed: true)
        s2.lastPlayedAt = day(10)

        XCTAssertEqual(SeriesResume.nextUp(in: [s1, s2])?.id, "s2")
    }

    // MARK: rewatching a finished show

    func testRewatchInProgressIsNotFinished() {
        let seasons = [
            season("s1", number: 1, played: true, percentage: 1, hasBeenPlayed: true),
            season("s2", number: 2, played: true, percentage: 1, hasBeenPlayed: true)
        ]
        let episodes = [
            episode("e8", number: 8, played: true, playedAt: day(1)),
            episode("e9", number: 9, percentage: 0.4, playedAt: day(9)),
            episode("e10", number: 10, played: true, playedAt: day(2))
        ]
        XCTAssertFalse(
            SeriesResume.isFinished(seasons: seasons, episodes: episodes),
            "an episode part-way through is a resume point even in a fully-watched show"
        )
    }

    func testRewatchResumesTheInProgressEpisodeNotTheSeries() {
        let seasons = [season("s1", number: 1, played: true, percentage: 1, hasBeenPlayed: true)]
        let episodes = [
            episode("e8", number: 8, played: true, playedAt: day(1)),
            episode("e9", number: 9, percentage: 0.4, playedAt: day(9))
        ]
        XCTAssertEqual(
            SeriesResume.restingHero(series: show(), seasons: seasons, episodes: episodes).id,
            "e9",
            "resume the rewatch, do not offer to start over"
        )
    }

    func testFinishedWithNothingInProgressStillRestsOnTheSeries() {
        let seasons = [season("s1", number: 1, played: true, percentage: 1, hasBeenPlayed: true)]
        let episodes = [
            episode("e1", number: 1, played: true, playedAt: day(1)),
            episode("e2", number: 2, played: true, playedAt: day(2))
        ]
        XCTAssertTrue(SeriesResume.isFinished(seasons: seasons, episodes: episodes))
        XCTAssertEqual(
            SeriesResume.restingHero(series: show(), seasons: seasons, episodes: episodes).id,
            "show"
        )
    }

    // MARK: restart season

    func testRestartSkipsSpecials() {
        let seasons = [
            season("s0", number: 0),
            season("s1", number: 1),
            season("s2", number: 2)
        ]
        XCTAssertEqual(SeriesResume.restartSeason(in: seasons)?.id, "s1")
    }

    func testRestartUsesSpecialsWhenTheyAreAllThereIs() {
        let seasons = [season("s0", number: 0)]
        XCTAssertEqual(SeriesResume.restartSeason(in: seasons)?.id, "s0")
    }

    func testRestartOnEmptySeasonsIsNil() {
        XCTAssertNil(SeriesResume.restartSeason(in: []))
    }

    // MARK: timecode formatting

    func testTimecodeUnderAnHour() {
        XCTAssertEqual(PlaybackTimecode.string(from: 0), "0:00")
        XCTAssertEqual(PlaybackTimecode.string(from: 9), "0:09")
        XCTAssertEqual(PlaybackTimecode.string(from: 65), "1:05")
        XCTAssertEqual(PlaybackTimecode.string(from: 600), "10:00")
        XCTAssertEqual(PlaybackTimecode.string(from: 3599), "59:59")
    }

    func testTimecodeOverAnHour() {
        XCTAssertEqual(PlaybackTimecode.string(from: 3600), "1:00:00")
        XCTAssertEqual(PlaybackTimecode.string(from: 3661), "1:01:01")
        XCTAssertEqual(PlaybackTimecode.string(from: 7325), "2:02:05")
    }

    func testTimecodeTruncatesFractionalSeconds() {
        XCTAssertEqual(PlaybackTimecode.string(from: 65.9), "1:05")
    }

    func testTimecodeClampsNegativeAndNonFinite() {
        XCTAssertEqual(PlaybackTimecode.string(from: -42), "0:00")
        XCTAssertEqual(PlaybackTimecode.string(from: .infinity), "0:00")
        XCTAssertEqual(PlaybackTimecode.string(from: .nan), "0:00")
    }
}
