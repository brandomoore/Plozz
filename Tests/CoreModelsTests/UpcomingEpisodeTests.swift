import XCTest
@testable import CoreModels

final class UpcomingEpisodeTests: XCTestCase {
    func testAgendaGroupsSameDaySeasonBatchWithoutChangingDetailIdentity() {
        let series = MediaItem(id: "library-show", title: "Show", kind: .series, providerIDs: ["Tvdb": "42"])
        var first = sample()
        first.seasonNumber = 2
        first.episodeNumber = 1
        first.absoluteEpisodeNumber = nil
        var second = first
        second.episodeNumber = 2
        var refreshed = first
        refreshed.refreshedAt = first.refreshedAt.addingTimeInterval(10)
        let releases = UpcomingReleaseBuilder.episodes([second, first, refreshed], for: series)
        XCTAssertEqual(releases.count, 1)
        XCTAssertEqual(releases.first?.episodes.map(\.episodeNumber), [1, 2])
        XCTAssertEqual(releases.first?.item.id, "library-show")
        XCTAssertEqual(releases.first?.interests, [.watching])
        XCTAssertEqual(releases.first?.datePrecision, .dateOnly)
    }

    func testAgendaDoesNotInventSeasonForAbsoluteEpisodes() throws {
        let release = try XCTUnwrap(UpcomingReleaseBuilder.episodes(
            [sample()], for: MediaItem(id: "anime", title: "Anime", kind: .series)
        ).first)
        XCTAssertNil(release.episodes.first?.seasonNumber)
        XCTAssertNil(release.episodes.first?.episodeNumber)
        XCTAssertEqual(release.episodes.first?.absoluteEpisodeNumber, 1075)
        XCTAssertEqual(release.datePrecision, .dateAndTime)
    }

    func testMoviesShowOnlyTheirFirstRegionalDigitalRelease() {
        let date = sample().airDate
        let movie = MediaItem(id: "film", title: "Film", kind: .movie)
        let events = [
            TitleReleaseEvent(kind: .theatricalLimited, date: date, regionCode: "US"),
            TitleReleaseEvent(kind: .theatrical, date: date, regionCode: "US"),
            TitleReleaseEvent(kind: .physical, date: date, regionCode: "US"),
            TitleReleaseEvent(kind: .premiere, date: date, regionCode: "US"),
            TitleReleaseEvent(kind: .television, date: date, regionCode: "US"),
            TitleReleaseEvent(kind: .digital, date: date.addingTimeInterval(86_400), regionCode: "US"),
            TitleReleaseEvent(kind: .digital, date: date, regionCode: "US"),
            TitleReleaseEvent(kind: .digital, date: date.addingTimeInterval(-86_400), regionCode: "GB")
        ]
        let releases = UpcomingReleaseBuilder.movies(
            events, for: movie, interests: [.watchlist, .requested], regionCode: "US"
        )
        XCTAssertEqual(releases.map(\.date), [date])
        XCTAssertEqual(releases.map(\.kind), [.digital])
        XCTAssertNil(releases.first?.subtitle)
        XCTAssertTrue(releases.allSatisfy { $0.regionCode == "US" && $0.item == movie })
        XCTAssertTrue(UpcomingReleaseBuilder.movies(
            events.filter { $0.kind != .digital }, for: movie, interests: [.watchlist], regionCode: "US"
        ).isEmpty, "Theatrical and other dates must not substitute for an unknown digital date")
    }

    func testHomeKeepsOneFutureReleasePerTitleWhileAgendaRetainsYesterday() {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.startOfDay(for: sample().airDate)
        let series = MediaItem(id: "show", title: "Show", kind: .series)
        let episodes = [-1, 1, 2].map {
            var episode = sample()
            episode.absoluteEpisodeNumber = 100 + $0
            episode.airDate = calendar.date(byAdding: .day, value: $0, to: now)!
            return episode
        }
        let releases = UpcomingReleaseBuilder.episodes(episodes, for: series, calendar: calendar)
        XCTAssertEqual(releases.count, 3)
        let home = UpcomingHomeReleases(releases, now: now, calendar: calendar)
        XCTAssertEqual(home.upcoming.map(\.date), [episodes[1].airDate])
        XCTAssertTrue(home.comingSoon.isEmpty)
        XCTAssertEqual(home.counts.past, 1)
        XCTAssertEqual(home.counts.duplicate, 1)
        XCTAssertEqual(home.counts.remaining, 1)
        let hidden = UpcomingHomeReleases(
            releases, hiddenTitles: [UpcomingRelease.titleKey(for: series)], now: now, calendar: calendar
        )
        XCTAssertTrue(hidden.upcoming.isEmpty)
        XCTAssertEqual(hidden.counts.hidden, 2)
    }

    func testOnDeckSeriesUsesParentIdentityBeforeTheHomeLimit() {
        let now = sample().airDate
        let show = MediaItem(id: "42", title: "Series", kind: .series, sourceAccountID: "one")
        var saved = MediaItem(id: "saved", title: "Saved", kind: .series, providerIDs: ["Tvdb": "123"])
        var other = show
        other.sourceAccountID = "two"
        var next = sample()
        next.absoluteEpisodeNumber = 8
        next.datePrecision = .dateOnly
        var later = next
        later.airDate = now.addingTimeInterval(86_400)
        let history = MediaItem(id: "ep", title: "Episode", kind: .episode, seriesID: "42",
                                providerIDs: ["SeriesTvdb": "123", "Tvdb": "999"], sourceAccountID: "one")
        let releases = [show, saved].flatMap { UpcomingReleaseBuilder.episodes([next], for: $0) }
            + UpcomingReleaseBuilder.episodes([later], for: other)
        let home = UpcomingHomeReleases(releases, continuingEpisodes: [history], now: now, limit: 1)
        XCTAssertEqual(home.counts.continuing, 2)
        XCTAssertEqual(home.upcoming.map(\.item.stablePresentationID), [other.stablePresentationID])
        saved.providerIDs = ["Tvdb": "999"]
        var virtual = history
        virtual.locallyValidatedPlayableSource = false
        let controls = [saved, show].flatMap { UpcomingReleaseBuilder.episodes([next], for: $0) }
        XCTAssertEqual(UpcomingHomeReleases(controls, continuingEpisodes: [virtual], now: now).upcoming.count, 2)
        XCTAssertEqual(UpcomingHomeReleases(controls, continuingEpisodes: [history], now: now).upcoming.map(\.item.id), ["saved"])
    }

    func testDateOnlyRechecksBothEndsOfTheLocalAirDayWithoutInventingAnAirTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var episode = sample()
        episode.absoluteEpisodeNumber = 8
        episode.airDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12)))
        episode.datePrecision = .dateOnly
        let releases = UpcomingReleaseBuilder.episodes([episode], for: .init(id: "show", title: "Show", kind: .series),
                                                      calendar: calendar)
        let day = try XCTUnwrap(calendar.dateInterval(of: .day, for: episode.airDate))
        func boundary(_ now: Date, visible: Bool = true) -> Date? {
            UpcomingHomeReleases(releases, now: now, calendar: calendar)
                .nextEpisodeBoundary(after: now, including: visible ? [.otherEpisodes] : [], calendar: calendar)
        }
        XCTAssertEqual(boundary(day.start.addingTimeInterval(-1)), day.start)
        XCTAssertEqual(boundary(day.start), day.end)
        XCTAssertNil(boundary(day.start, visible: false))
        XCTAssertNil(boundary(day.end))
    }

    func testRowFiltersBeforeApplyingItsLimitAndKeepsOneMatchingEventPerTitle() {
        let now = sample().airDate
        func series(_ id: String) -> MediaItem { MediaItem(id: id, title: id, kind: .series) }
        func episode(_ number: Int, after days: Int) -> UpcomingEpisode {
            var episode = sample()
            episode.absoluteEpisodeNumber = number
            episode.airDate = now.addingTimeInterval(Double(days) * 86_400)
            return episode
        }

        let weekly = (0..<25).flatMap {
            UpcomingReleaseBuilder.episodes([episode(4, after: 0)], for: series("ongoing-\($0)"), interests: [.requested])
        }
        let premiere = UpcomingReleaseBuilder.episodes(
            [episode(1, after: 1), episode(2, after: 1), episode(3, after: 8)], for: series("new")
        )
        var seasonOpener = episode(1, after: 3)
        seasonOpener.seasonNumber = 2
        seasonOpener.episodeNumber = 1
        seasonOpener.absoluteEpisodeNumber = nil
        let nextSeason = UpcomingReleaseBuilder.episodes([seasonOpener], for: series("ongoing-0"))
        let movie = UpcomingReleaseBuilder.movies(
            [.init(kind: .digital, date: now.addingTimeInterval(2 * 86_400), regionCode: "US")],
            for: MediaItem(id: "film", title: "Film", kind: .movie), interests: [.requested], regionCode: "US"
        )
        let rows = UpcomingHomeReleases(movie + weekly + premiere + nextSeason, now: now.addingTimeInterval(-1))
        XCTAssertEqual(rows.upcoming.count, 20)
        XCTAssertTrue(rows.upcoming.allSatisfy { $0.item.id.hasPrefix("ongoing-") && $0.interests == [.requested] })
        XCTAssertEqual(rows.comingSoon.map(\.item.id), ["new", "film", "ongoing-0"])
        XCTAssertEqual(rows.comingSoon.first?.episodes.map(\.absoluteEpisodeNumber), [1, 2])
        XCTAssertEqual(rows.releases(including: [.movies]).map(\.item.id), ["film"])
        XCTAssertEqual(rows.releases(including: [.seriesPremieres]).map(\.item.id), ["new"])
        XCTAssertEqual(rows.releases(including: [.seasonPremieres]).map(\.item.id), ["ongoing-0"])
        XCTAssertTrue(UpcomingHomeReleases(premiere, now: now).releases(including: [.otherEpisodes]).isEmpty)
        XCTAssertTrue(rows.releases(including: []).isEmpty)
    }

    func testHomeFiltersIndividualBatchMembersAtTheirAirTimeAndKeepsTheNextCardIdentity() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let day = calendar.startOfDay(for: sample().airDate)
        let series = MediaItem(id: "show", title: "Show", kind: .series)
        let episodes = (1...3).map { number in
            var episode = sample()
            episode.absoluteEpisodeNumber = number
            episode.airDate = day.addingTimeInterval(Double(number) * 3600)
            return episode
        }
        var batch = try XCTUnwrap(UpcomingReleaseBuilder.episodes(episodes, for: series, calendar: calendar).first)
        let continuing = MediaItem(id: "resume", title: "Resume", kind: .episode, seasonNumber: 1, episodeNumber: 2)
        batch.excludeFromHome(.init(ownedEpisodes: [continuing]))

        let before = UpcomingHomeReleases([batch], now: day, calendar: calendar)
        XCTAssertEqual(before.comingSoon.first?.episodes.map(\.absoluteEpisodeNumber), [1, 3])
        let atPremiere = UpcomingHomeReleases([batch], now: episodes[0].airDate, calendar: calendar)
        XCTAssertTrue(atPremiere.comingSoon.isEmpty)
        let remaining = try XCTUnwrap(atPremiere.upcoming.first)
        XCTAssertEqual(remaining.episodes, [episodes[2]])
        XCTAssertEqual(remaining.id, batch.id)
        XCTAssertEqual(remaining.date, episodes[2].airDate)
        XCTAssertEqual(remaining.datePrecision, .dateAndTime)
        XCTAssertTrue(UpcomingHomeReleases([batch], now: episodes[2].airDate, calendar: calendar).upcoming.isEmpty)
        XCTAssertEqual(batch.episodes, episodes)
    }

    func testProgressReplacesAnOldMovieDateWithoutDuplicatingTheTitle() {
        let movie = MediaItem(id: "film", title: "Film", kind: .movie)
        let originalDate = sample().airDate
        let revisedDate = originalDate.addingTimeInterval(86_400)
        let original = UpcomingReleaseBuilder.movies(
            [.init(kind: .digital, date: originalDate, regionCode: "US")],
            for: movie, interests: [.watchlist], regionCode: "US"
        )
        let revised = UpcomingReleaseBuilder.movies(
            [.init(kind: .digital, date: revisedDate, regionCode: "US")],
            for: movie, interests: [.requested], regionCode: "US"
        )

        let merged = UpcomingReleaseBuilder.merging(revised + original)

        XCTAssertEqual(merged.map(\.date), [revisedDate])
        XCTAssertEqual(merged.first?.interests, [.watchlist, .requested])
    }

    func testInterestAndMediaFiltersSelectOnlyMatchingReleases() throws {
        let release = try XCTUnwrap(UpcomingReleaseBuilder.movies(
            [.init(kind: .digital, date: sample().airDate, regionCode: "US")],
            for: MediaItem(id: "saved-film", title: "Saved", kind: .movie),
            interests: [.watchlist], regionCode: "US"
        ).first)
        var filters = UpcomingFilters()
        XCTAssertTrue(filters.includes(release))
        filters.interests = [.requested]
        XCTAssertFalse(filters.includes(release))
        filters.interests = [.watchlist]
        filters.mediaType = .shows
        XCTAssertFalse(filters.includes(release))
    }

    func testWatchingAndRequestedShowsMergeWithoutLosingNativeSourceOrFilterInterests() throws {
        var native = MediaItem(id: "library-show", title: "Show", kind: .series, providerIDs: ["Tmdb": "42"])
        native.sourceAccountID = "server"
        let requested = MediaItem(id: "seer:series:42", title: "Show", kind: .series, providerIDs: ["Tmdb": "42"])
        let history = UpcomingReleaseBuilder.episodes([sample()], for: native)
        let request = UpcomingReleaseBuilder.episodes([sample()], for: requested, interests: [.requested])
        for input in [history + request, request + history] {
            let merged = UpcomingReleaseBuilder.merging(input)
            XCTAssertEqual(merged.count, 1)
            XCTAssertEqual(merged.first?.item.id, native.id)
            XCTAssertEqual(merged.first?.item.sourceAccountID, "server")
            XCTAssertEqual(merged.first?.interests, [.watching, .requested])
        }
    }

    private func sample() -> UpcomingEpisode {
        UpcomingEpisode(
            seriesIdentity: .external(source: "anilist", value: "21"),
            absoluteEpisodeNumber: 1075,
            title: nil,
            airDate: Date(timeIntervalSince1970: 1_900_000_000),
            datePrecision: .dateAndTime,
            source: .anilist,
            sourceURL: URL(string: "https://anilist.co/anime/21"),
            refreshedAt: Date(timeIntervalSince1970: 1_000_000)
        )
    }

    func testUpcomingEpisodeCodableRoundTrip() throws {
        let original = sample()
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(UpcomingEpisode.self, from: data)
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.seriesIdentity, .external(source: "anilist", value: "21"))
        XCTAssertNil(decoded.seasonNumber)
        XCTAssertEqual(decoded.absoluteEpisodeNumber, 1075)
    }

    func testReleaseStateExposesUpcomingExceptWhenPresent() {
        let up = sample()
        XCTAssertEqual(EpisodeReleaseState.upcoming(up).upcomingEpisode, up)
        XCTAssertEqual(EpisodeReleaseState.airedGracePeriod(up).upcomingEpisode, up)
        XCTAssertEqual(EpisodeReleaseState.airedMissing(up).upcomingEpisode, up)
        XCTAssertEqual(EpisodeReleaseState.requested(up).upcomingEpisode, up)

        var item = MediaItem(id: "x", title: "Ep", kind: .episode)
        item.seasonNumber = 1
        item.episodeNumber = 2
        XCTAssertNil(EpisodeReleaseState.present(item: item).upcomingEpisode)
        XCTAssertFalse(EpisodeReleaseState.present(item: item).isAbsent)
        XCTAssertTrue(EpisodeReleaseState.upcoming(up).isAbsent)
    }

    func testNextAiringEpisodeCapabilityCoversField() {
        XCTAssertEqual(MetadataCapability.covering(.nextAiringEpisode), .nextAiringEpisode)
        XCTAssertTrue(MetadataCapability.nextAiringEpisode.coveredFields.contains(.nextAiringEpisode))
    }
}
