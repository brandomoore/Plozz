import XCTest
import CoreModels
import MetadataKit
@testable import FeatureHomeCore

@MainActor
final class SeriesUpcomingTests: XCTestCase {
    private let calendar = Calendar(identifier: .gregorian)
    private let now = Date(timeIntervalSince1970: 1_900_000_000)

    func testHeroBadgeHeadroomEligibilityDoesNotRequireLoadedData() {
        let schedules = HeroScheduleLines()
        for kind: MediaItemKind in [.series, .season, .episode] {
            let item = MediaItem(id: kind.rawValue, title: "Fixture", kind: kind)
            XCTAssertNil(schedules.line(for: item))
            XCTAssertTrue(HeroScheduleLines.canShowLine(for: item))
        }
        for kind: MediaItemKind in [.movie, .video, .folder, .collection, .unknown] {
            var item = MediaItem(id: kind.rawValue, title: "Fixture", kind: kind)
            XCTAssertFalse(HeroScheduleLines.canShowLine(for: item))
            item.availability = .unknown
            XCTAssertEqual(HeroScheduleLines.canShowLine(for: item), kind == .movie || kind == .video)
        }
    }

    private func upcoming(
        season: Int?,
        episode: Int?,
        daysFromNow: Int,
        title: String? = nil,
        precision: AirDatePrecision = .dateOnly
    ) -> UpcomingEpisode {
        UpcomingEpisode(
            seriesIdentity: .external(source: "tvdb", value: "1"),
            seasonNumber: season,
            episodeNumber: episode,
            title: title,
            airDate: now.addingTimeInterval(Double(daysFromNow) * 86_400),
            datePrecision: precision,
            source: .tvdb,
            refreshedAt: now
        )
    }

    private func owned(season: Int, episode: Int) -> MediaItem {
        MediaItem(
            id: "owned-s\(season)e\(episode)",
            title: "Owned \(episode)",
            kind: .episode,
            seasonNumber: season,
            episodeNumber: episode
        )
    }

    // MARK: Placeholders

    func testListsOnlyTheRequestedSeasonsUnairedEpisodes() {
        let items = SeriesUpcoming.placeholders(
            for: 3,
            seriesID: "s1",
            seriesTitle: "Silo",
            ownedEpisodes: [owned(season: 3, episode: 4)],
            schedule: [
                upcoming(season: 3, episode: 5, daysFromNow: 4, title: "Memory"),
                upcoming(season: 3, episode: 6, daysFromNow: 11, title: "The Drive"),
                upcoming(season: 4, episode: 1, daysFromNow: 200, title: "Next season"),
            ]
        )
        XCTAssertEqual(items.map(\.episodeNumber), [5, 6], "A different season's schedule must not leak in")
        XCTAssertTrue(items.allSatisfy { $0.isUpcomingUnaired })
        XCTAssertEqual(items.first?.title, "Memory")
    }

    func testDropsEpisodesTheServerAlreadyHas() {
        let items = SeriesUpcoming.placeholders(
            for: 3,
            seriesID: "s1",
            seriesTitle: "Silo",
            ownedEpisodes: [owned(season: 3, episode: 5)],
            schedule: [upcoming(season: 3, episode: 5, daysFromNow: 2, title: "Memory")]
        )
        XCTAssertTrue(items.isEmpty)
    }

    private func absolute(_ number: Int, daysFromNow: Int) -> UpcomingEpisode {
        UpcomingEpisode(
            seriesIdentity: .external(source: "anilist", value: "1"),
            absoluteEpisodeNumber: number,
            airDate: now.addingTimeInterval(Double(daysFromNow) * 86_400),
            datePrecision: .dateAndTime,
            source: .anilist,
            refreshedAt: now
        )
    }

    func testAcceptsAnAbsoluteEntryThatContinuesAnAbsoluteOrderedLibrary() {
        let items = SeriesUpcoming.placeholders(
            for: 1,
            seriesID: "s1",
            seriesTitle: "One Piece",
            ownedEpisodes: [owned(season: 1, episode: 1086)],
            schedule: [absolute(1087, daysFromNow: 5)]
        )
        XCTAssertEqual(items.map(\.episodeNumber), [1087])
    }

    func testRejectsAnAbsoluteEntryAgainstAPerSeasonLibrary() {
        let items = SeriesUpcoming.placeholders(
            for: 23,
            seriesID: "s1",
            seriesTitle: "One Piece",
            ownedEpisodes: [owned(season: 23, episode: 4)],
            schedule: [absolute(1087, daysFromNow: 5)]
        )
        XCTAssertTrue(items.isEmpty)
    }

    func testAcceptsAnAbsoluteEntryForASingleSeasonAnime() {
        let items = SeriesUpcoming.placeholders(
            for: 1,
            seriesID: "s1",
            seriesTitle: "Cour Anime",
            ownedEpisodes: (1...4).map { owned(season: 1, episode: $0) },
            schedule: [absolute(5, daysFromNow: 6)]
        )
        XCTAssertEqual(items.map(\.episodeNumber), [5])
    }

    func testRejectsAnAbsoluteEntryWhenNothingIsOwned() {
        let items = SeriesUpcoming.placeholders(
            for: 1,
            seriesID: "s1",
            seriesTitle: "Anime",
            ownedEpisodes: [],
            schedule: [absolute(5, daysFromNow: 3)]
        )
        XCTAssertTrue(items.isEmpty)
    }

    func testPerSeasonEntriesStillWinWhenBothNumberingsAreOffered() {
        let items = SeriesUpcoming.placeholders(
            for: 1,
            seriesID: "s1",
            seriesTitle: "Anime",
            ownedEpisodes: (1...4).map { owned(season: 1, episode: $0) },
            schedule: [
                upcoming(season: 1, episode: 5, daysFromNow: 6, title: "Per season"),
                absolute(5, daysFromNow: 6),
            ]
        )
        XCTAssertEqual(items.first?.title, "Per season")
    }

    func testPlaceholdersAreNeverPlayable() {
        let items = SeriesUpcoming.placeholders(
            for: 1,
            seriesID: "s1",
            seriesTitle: "Show",
            ownedEpisodes: [],
            schedule: [upcoming(season: 1, episode: 2, daysFromNow: 5)]
        )
        let item = try? XCTUnwrap(items.first)
        XCTAssertNotNil(item?.scheduledAirDate)
        XCTAssertTrue(item?.isUpcomingUnaired == true)
    }

    func testUsesTheEpisodeNumberWhenAProviderGivesNoTitle() {
        let items = SeriesUpcoming.placeholders(
            for: 1,
            seriesID: "s1",
            seriesTitle: "Show",
            ownedEpisodes: [],
            schedule: [upcoming(season: 1, episode: 7, daysFromNow: 5)]
        )
        XCTAssertEqual(items.first?.title, "Episode 7")
    }

    // MARK: Hero line

    func testFreshCachedHeroSchedulePaintsImmediately() {
        let record = SeriesScheduleRecord(
            seriesKey: "show",
            upcomingEpisode: upcoming(
                season: 3,
                episode: 5,
                daysFromNow: 20
            ),
            cadence: AirCadence(weekdays: [6]),
            refreshedAt: now,
            refreshDueAt: now.addingTimeInterval(3_600)
        )

        XCTAssertEqual(
            english(HeroScheduleLines.cachedLine(from: record, now: now)),
            "New episodes on Friday"
        )
    }

    func testExpiredCachedHeroScheduleWaitsForRefresh() {
        let record = SeriesScheduleRecord(
            seriesKey: "show",
            upcomingEpisode: upcoming(
                season: 3,
                episode: 5,
                daysFromNow: 20
            ),
            cadence: AirCadence(weekdays: [6]),
            refreshedAt: now.addingTimeInterval(-7_200),
            refreshDueAt: now.addingTimeInterval(-1)
        )

        XCTAssertNil(HeroScheduleLines.cachedLine(from: record, now: now))
    }

    func testNamesTheDateForAnImminentEpisodeRatherThanTheCadence() {
        let line = SeriesUpcoming.heroLine(
            nextEpisode: upcoming(season: 3, episode: 5, daysFromNow: 1),
            cadence: AirCadence(weekdays: [6]),
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(english(line), "New episode tomorrow")
    }

    func testUsesTheCadenceForAnEpisodeFurtherOut() {
        let line = SeriesUpcoming.heroLine(
            nextEpisode: upcoming(season: 3, episode: 5, daysFromNow: 20),
            cadence: AirCadence(weekdays: [6]),
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(english(line), "New episodes on Friday")
    }

    func testCallsAFirstEpisodeANewSeason() {
        let line = SeriesUpcoming.heroLine(
            nextEpisode: upcoming(season: 4, episode: 1, daysFromNow: 30),
            cadence: AirCadence(weekdays: [6]),
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(english(line)?.hasPrefix("New season"), true, "A premiere's date is the news, not the cadence")
    }

    func testNamesTheDateWhenAProviderReportsNoCadence() {
        let line = SeriesUpcoming.heroLine(
            nextEpisode: upcoming(season: 3, episode: 5, daysFromNow: 30),
            cadence: nil,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(english(line)?.hasPrefix("New episode "), true)
        XCTAssertFalse(english(line)?.contains("Fridays") == true)
    }

    func testNeverClaimsACadenceForAMultiDayRelease() {
        let line = SeriesUpcoming.heroLine(
            nextEpisode: upcoming(season: 3, episode: 5, daysFromNow: 30),
            cadence: AirCadence(weekdays: [2, 5]),
            now: now,
            calendar: calendar
        )
        XCTAssertFalse(english(line)?.contains("New episodes") == true)
    }

    func testSaysNothingWithoutASchedule() {
        XCTAssertNil(SeriesUpcoming.heroLine(nextEpisode: nil, cadence: nil, now: now, calendar: calendar))
    }

    func testHeroOmitsTimeEvenForExactTimestamp() {
        let episode = upcoming(
            season: 3,
            episode: 5,
            daysFromNow: 2,
            precision: .dateAndTime
        )
        let line = SeriesUpcoming.heroLine(
            nextEpisode: episode,
            cadence: nil,
            schedule: [episode],
            now: now,
            calendar: calendar
        )
        XCTAssertFalse(
            english(line)?.contains(" at ") == true,
            "the hero stays glanceable; exact time belongs on the episode card"
        )
    }

    func testDateOnlyScheduleNeverInventsATimeFromUnzonedCadence() {
        let episode = upcoming(season: 3, episode: 5, daysFromNow: 2)
        let line = SeriesUpcoming.heroLine(
            nextEpisode: episode,
            cadence: AirCadence(weekdays: [6], airsTime: "20:00"),
            schedule: [episode],
            now: now,
            calendar: calendar
        )
        XCTAssertFalse(
            english(line)?.contains(" at ") == true,
            "TheTVDB airsTime has no timezone and cannot be localized safely"
        )
    }

    func testOnlyNearestUpcomingCardShowsExactTime() {
        let schedule = [
            upcoming(
                season: 3,
                episode: 5,
                daysFromNow: 2,
                precision: .dateAndTime
            ),
            upcoming(
                season: 3,
                episode: 6,
                daysFromNow: 9,
                precision: .dateAndTime
            ),
        ]
        let items = SeriesUpcoming.placeholders(
            for: 3,
            seriesID: "s1",
            seriesTitle: "Show",
            ownedEpisodes: [owned(season: 3, episode: 4)],
            schedule: schedule
        )
        XCTAssertEqual(items.map(\.showsScheduledReleaseTime), [true, false])
        let firstCaption = items.first
            .flatMap(\.upcomingReleaseText)
            .map { String(localized: $0) }
        let lastCaption = items.last
            .flatMap(\.upcomingReleaseText)
            .map { String(localized: $0) }
        XCTAssertTrue(firstCaption?.contains(" at ") == true)
        XCTAssertFalse(lastCaption?.contains(" at ") == true)
    }

    // MARK: Card caption

    func testCardCaptionPrefersARelativeDay() {
        let item = SeriesUpcoming.placeholders(
            for: 1,
            seriesID: "s",
            seriesTitle: "Show",
            ownedEpisodes: [],
            schedule: [upcoming(season: 1, episode: 2, daysFromNow: 1)]
        ).first
        XCTAssertEqual(
            item.flatMap { SeriesUpcoming.cardCaption(for: $0, now: now, calendar: calendar) },
            "Tomorrow"
        )
    }

    func testCardCaptionFallsBackToADateFurtherOut() {
        let item = SeriesUpcoming.placeholders(
            for: 1,
            seriesID: "s",
            seriesTitle: "Show",
            ownedEpisodes: [],
            schedule: [upcoming(season: 1, episode: 2, daysFromNow: 40)]
        ).first
        let caption = item.flatMap { SeriesUpcoming.cardCaption(for: $0, now: now, calendar: calendar) }
        XCTAssertNotNil(caption)
        XCTAssertFalse(caption?.contains("Tomorrow") == true)
    }

    func testOrdinaryEpisodesHaveNoAirDateCaption() {
        XCTAssertNil(SeriesUpcoming.cardCaption(for: owned(season: 1, episode: 1), now: now, calendar: calendar))
    }
    // MARK: Batch drops

    func testNamesAFullSeasonDropRatherThanAPremiere() {
        let batch = (1...8).map { upcoming(season: 7, episode: $0, daysFromNow: 40) }
        let line = SeriesUpcoming.heroLine(
            nextEpisode: batch[0],
            cadence: nil,
            schedule: batch,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(english(line)?.hasPrefix("Full season releases"), true)
        XCTAssertFalse(
            english(line)?.contains("available") == true,
            "Plozz reads the viewer's own server; it can't promise the episodes will be in their library"
        )
    }

    func testHomeCaptionDescribesOnlyTheSelectedRelease() throws {
        let show = MediaItem(id: "show", title: "Show", kind: .series)
        func line(_ episodes: [UpcomingEpisode]) throws -> String {
            let release = try XCTUnwrap(UpcomingReleaseBuilder.episodes(episodes, for: show, calendar: calendar).first)
            return String(localized: SeriesUpcoming.releaseLine(for: release, now: now, calendar: calendar))
        }
        let batch = (1...3).map { upcoming(season: 2, episode: $0, daysFromNow: 9) }
        XCTAssertTrue(try line(batch).hasPrefix("First 3 episodes"))
        XCTAssertTrue(try line(Array(batch.dropFirst())).hasPrefix("2 episodes"))
        XCTAssertEqual(try line([upcoming(season: 2, episode: 8, daysFromNow: 1)]), "New episode tomorrow")
        let timed = upcoming(season: 2, episode: 8, daysFromNow: 1, precision: .dateAndTime)
        XCTAssertTrue(try line([timed]).contains(timed.airDate.formatted(.dateTime.hour().minute())))
        XCTAssertTrue(try line([upcoming(season: 1, episode: 1, daysFromNow: 9)]).hasPrefix("Series premiere"))
    }

    func testNamesHowManyEpisodesAStaggeredPremiereOpensWith() {
        var run = (1...3).map { upcoming(season: 4, episode: $0, daysFromNow: 40) }
        run += (4...8).map { upcoming(season: 4, episode: $0, daysFromNow: 40 + ($0 - 3) * 7) }
        let line = SeriesUpcoming.heroLine(
            nextEpisode: run[0],
            cadence: nil,
            schedule: run,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(english(line)?.hasPrefix("First 3 episodes"), true)
    }

    func testStillNamesAFullSeasonDropRatherThanCountingItsEpisodes() {
        let batch = (1...8).map { upcoming(season: 7, episode: $0, daysFromNow: 40) }
        XCTAssertNil(SeriesUpcoming.premiereBatchCount(batch, premiere: batch[0], calendar: calendar))
    }

    func testLeavesALonePremiereAsANewSeason() {
        let run = (1...8).map { upcoming(season: 5, episode: $0, daysFromNow: 40 + ($0 - 1) * 7) }
        let line = SeriesUpcoming.heroLine(
            nextEpisode: run[0],
            cadence: nil,
            schedule: run,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(english(line)?.hasPrefix("New season"), true)
    }

    func testASingleKnownEpisodeIsNotABatch() {
        let only = [upcoming(season: 4, episode: 1, daysFromNow: 30)]
        let line = SeriesUpcoming.heroLine(
            nextEpisode: only[0],
            cadence: nil,
            schedule: only,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(english(line)?.hasPrefix("New season"), true)
    }

    func testABatchOfAnotherSeasonDoesNotChangeThisPremiere() {
        let mixed = [
            upcoming(season: 3, episode: 1, daysFromNow: 40),
            upcoming(season: 4, episode: 1, daysFromNow: 200),
            upcoming(season: 4, episode: 2, daysFromNow: 200),
        ]
        let line = SeriesUpcoming.heroLine(
            nextEpisode: mixed[0],
            cadence: nil,
            schedule: mixed,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(english(line)?.hasPrefix("New season"), true)
    }

    // MARK: Weekly runs

    func testClaimsEveryFridayOnlyWhenTheDatesProveIt() {
        let run = (5...8).map { upcoming(season: 3, episode: $0, daysFromNow: ($0 - 5) * 7 + 10) }
        let line = SeriesUpcoming.heroLine(
            nextEpisode: run[0],
            cadence: nil,
            schedule: run,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(english(line)?.hasPrefix("New episode every "), true)
    }

    func testDoesNotClaimEveryWeekFromASingleRemainingEpisode() {
        let finale = [upcoming(season: 3, episode: 10, daysFromNow: 12)]
        let line = SeriesUpcoming.heroLine(
            nextEpisode: finale[0],
            cadence: nil,
            schedule: finale,
            now: now,
            calendar: calendar
        )
        XCTAssertFalse(english(line)?.contains("every") == true)
    }

    func testDoesNotClaimEveryWeekAcrossAMidSeasonBreak() {
        let broken = [
            upcoming(season: 3, episode: 5, daysFromNow: 10),
            upcoming(season: 3, episode: 6, daysFromNow: 17),
            upcoming(season: 3, episode: 7, daysFromNow: 45),
        ]
        let line = SeriesUpcoming.heroLine(
            nextEpisode: broken[0],
            cadence: nil,
            schedule: broken,
            now: now,
            calendar: calendar
        )
        XCTAssertFalse(english(line)?.contains("every") == true)
    }

    func testFallsBackToTheStatedDayWhenTheRunIsUnproven() {
        let sparse = [upcoming(season: 3, episode: 5, daysFromNow: 20)]
        let line = SeriesUpcoming.heroLine(
            nextEpisode: sparse[0],
            cadence: AirCadence(weekdays: [6]),
            schedule: sparse,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(english(line), "New episodes on Friday")
    }

    private func english(
        _ resource: LocalizedStringResource?
    ) -> String? {
        resource.map { String(localized: $0) }
    }
}
