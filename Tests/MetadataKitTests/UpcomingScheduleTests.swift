import CoreModels
import XCTest

@testable import MetadataKit

final class UpcomingScheduleTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_900_000_000)

    func testLiveTVmazeCalendarMatchesItsCompleteEpisodeListing() async throws {
        guard ProcessInfo.processInfo.environment["PLOZZ_UPCOMING_LIVE"] == "1" else {
            throw XCTSkip("Opt in to the public live scheduling source with PLOZZ_UPCOMING_LIVE=1")
        }
        struct Episode: Decodable {
            let season: Int
            let number: Int?
            let airstamp: String
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: "https://api.tvmaze.com/shows/83/episodes")!)
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let listing = try JSONDecoder().decode([Episode].self, from: data)
        XCTAssertGreaterThan(listing.count, 500)
        let today = Calendar.current.startOfDay(for: Date())
        let interval = DateInterval(
            start: Calendar.current.date(byAdding: .day, value: -30, to: today)!,
            end: Calendar.current.date(byAdding: .day, value: 91, to: today)!
        )
        let formatter = ISO8601DateFormatter()
        let expected = Set(
            listing.compactMap { episode -> String? in
                guard episode.season > 0, let number = episode.number,
                    let date = formatter.date(from: episode.airstamp),
                    date >= interval.start, date < interval.end
                else { return nil }
                return "\(episode.season):\(number)"
            })
        let resolver = SeriesScheduleResolver(
            pipeline: MetadataEnrichmentPipeline(providers: [TVmazeEnrichmentProvider(client: TVmazeClient())])
        )
        let result = try await resolver.calendarEpisodes(
            for: MetadataQuery(
                MediaItem(
                    id: "calendar-live", title: "The Simpsons", kind: .series, providerIDs: ["Tvmaze": "83"]
                )),
            in: interval
        )
        XCTAssertEqual(
            Set(
                result.compactMap { episode -> String? in
                    guard let season = episode.seasonNumber, let number = episode.episodeNumber else { return nil }
                    return "\(season):\(number)"
                }), expected)
        XCTAssertTrue(result.allSatisfy { $0.source == .tvmaze })
    }

    func testCalendarScopeSurvivesQueryRefinementAndDoesNotShareNextEpisodeCacheKey() {
        let item = MediaItem(id: "episode", title: "Episode", kind: .episode)
        let query = MetadataQuery(item).forScheduleStarting(at: day)
        XCTAssertEqual(query.seriesScoped.scheduleStartDate, day)
        XCTAssertEqual(query.mergingProviderIDs(["Tvmaze": "42"]).scheduleStartDate, day)
        XCTAssertEqual(query.offering(titleAlternates: ["Show"]).scheduleStartDate, day)
        XCTAssertNotEqual(query.enrichmentCacheKey, MetadataQuery(item).enrichmentCacheKey)
    }

    func testCalendarCanIncludeYesterdayWithoutOverwritingDetailNextEpisode() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolver = SeriesScheduleResolver(
            pipeline: MetadataEnrichmentPipeline(providers: [CalendarScheduleFixture(day: day)]),
            store: SeriesScheduleStore(directory: directory), now: { Date(timeIntervalSince1970: 1_900_000_000) }
        )
        let query = MetadataQuery(
            MediaItem(
                id: "show", title: "Show", kind: .series, providerIDs: ["Tvmaze": "42"]
            ))
        let normal = await resolver.refresh(query, tier: .visiblePrefetch)
        XCTAssertEqual(normal.upcomingEpisode?.episodeNumber, 2)
        let calendar = try await resolver.calendarEpisodes(
            for: query, in: DateInterval(start: day.addingTimeInterval(-86_400), duration: 3 * 86_400)
        )
        XCTAssertEqual(calendar.map(\.episodeNumber), [1])
        let retained = await resolver.cachedRecord(for: query)
        XCTAssertEqual(retained, normal)
    }

    func testUnavailableDateProvidersAreNotASuccessfulEmptyCalendar() async {
        let resolver = SeriesScheduleResolver(pipeline: MetadataEnrichmentPipeline(providers: []))
        do {
            _ = try await resolver.calendarEpisodes(
                for: MetadataQuery(MediaItem(id: "show", title: "Show", kind: .series)),
                in: DateInterval(start: day, duration: 86_400)
            )
            XCTFail("An unavailable calendar must remain retryable")
        } catch {
            XCTAssertEqual(error as? AppError, .notFound)
        }
    }

    func testSuccessfulEmptyCalendarsStayAvailableOnCacheHits() async throws {
        let client = try CalendarListingFixture()
        for provider in calendarProviders(client) {
            let resolver = SeriesScheduleResolver(
                pipeline: MetadataEnrichmentPipeline(providers: [
                    ResilientEnrichmentProvider(
                        base: provider, breaker: ProviderCircuitBreaker(), cache: ProviderResultCache()
                    )
                ])
            )
            let callsBefore = await client.calls
            let interval = DateInterval(start: day, duration: 86_400)
            let first = try await resolver.calendarEpisodes(for: calendarQuery, in: interval)
            let cached = try await resolver.calendarEpisodes(for: calendarQuery, in: interval)
            XCTAssertTrue(first.isEmpty, "\(provider.id)")
            XCTAssertEqual(cached, first, "\(provider.id)")
            let callsAfter = await client.calls
            XCTAssertEqual(callsAfter, callsBefore + 1, "\(provider.id) must retain successful-empty evidence")
        }
    }

    func testCalendarOutageDoesNotPoisonRetry() async throws {
        let client = try CalendarListingFixture()
        for provider in calendarProviders(client) {
            let resolver = SeriesScheduleResolver(
                pipeline: MetadataEnrichmentPipeline(providers: [
                    ResilientEnrichmentProvider(
                        base: provider, breaker: ProviderCircuitBreaker(), cache: ProviderResultCache()
                    )
                ])
            )
            let callsBefore = await client.calls
            let interval = DateInterval(start: day, duration: 86_400)
            await client.setAvailable(false)
            do {
                _ = try await resolver.calendarEpisodes(for: calendarQuery, in: interval)
                XCTFail("\(provider.id) must not turn an outage into an empty calendar")
            } catch {
                XCTAssertEqual(error as? AppError, .notFound)
            }

            await client.setAvailable(true)
            let recovered = try await resolver.calendarEpisodes(for: calendarQuery, in: interval)
            XCTAssertTrue(recovered.isEmpty, "\(provider.id)")
            let callsAfter = await client.calls
            XCTAssertEqual(callsAfter, callsBefore + 2, "\(provider.id) must retry after an unavailable listing")
        }
    }

    func testCompleteEmptyCalendarStopsFallbackButSingleEpisodeSourceDoesNot() async throws {
        for order: [MetadataSource] in [[.tvmaze, .tvdb], [.anilist, .tvmaze, .tvdb]] {
            let client = try CalendarListingFixture()
            let resolver = SeriesScheduleResolver(pipeline: MetadataEnrichmentPipeline(
                providers: calendarProviders(client),
                config: MetadataEnrichmentConfig(order: order, usesGlobalOrder: true)
            ))
            let result = try await resolver.calendarEpisodes(
                for: calendarQuery, in: DateInterval(start: day, duration: 86_400)
            )
            XCTAssertTrue(result.isEmpty)
            let calls = await client.calls
            XCTAssertEqual(calls, order.first == .anilist ? 2 : 1)
        }
    }

    func testSingleNextSuccessCannotHideCalendarOutagesAndRetryRecovers() async throws {
        for media in [#"{"id":42}"#, #"{"id":42,"nextAiringEpisode":{"airingAt":1900000000,"episode":1}}"#] {
            for order: [MetadataSource] in [[.anilist, .tvdb, .tvmaze], [.tvdb, .anilist, .tvmaze]] {
                let anilist = try CalendarListingFixture(mediaJSON: media)
                let calendars = try CalendarListingFixture()
                await calendars.setAvailable(false)
                let providers: [any MetadataEnrichmentProvider] = [
                    AniListEnrichmentProvider(client: anilist),
                    TVDBEnrichmentProvider(client: calendars),
                    TVmazeEnrichmentProvider(client: calendars),
                ]
                let resolver = SeriesScheduleResolver(pipeline: MetadataEnrichmentPipeline(
                    providers: providers.map {
                        ResilientEnrichmentProvider(
                            base: $0, breaker: ProviderCircuitBreaker(), cache: ProviderResultCache()
                        )
                    },
                    config: MetadataEnrichmentConfig(order: order, usesGlobalOrder: true)
                ))
                let interval = DateInterval(start: day, duration: 86_400)
                do {
                    _ = try await resolver.calendarEpisodes(for: calendarQuery, in: interval)
                    XCTFail("A single-next response must not erase failed full-calendar evidence")
                } catch {
                    XCTAssertEqual(error as? AppError, .notFound)
                }
                await calendars.setAvailable(true)
                let recovered = try await resolver.calendarEpisodes(for: calendarQuery, in: interval)
                XCTAssertTrue(recovered.isEmpty, "The recovered complete calendar supersedes a partial next episode")
            }
        }
    }

    func testAnimeCalendarRejectsAnUnrelatedServerTagWithoutCachingItForTheCorrectTitle() async throws {
        let client = try CalendarListingFixture(mediaJSON: """
        {"id":42,"title":{"romaji":"Series Name"},"synonyms":["Another Name"],"startDate":{"year":2030},
         "nextAiringEpisode":{"id":501,"airingAt":1900000000,"episode":1}}
        """)
        let provider = ResilientEnrichmentProvider(
            base: AniListEnrichmentProvider(client: client), breaker: ProviderCircuitBreaker(), cache: ProviderResultCache()
        )
        let resolver = SeriesScheduleResolver(pipeline: MetadataEnrichmentPipeline(providers: [provider]))
        func query(_ title: String, _ year: Int) -> MetadataQuery {
            MetadataQuery(MediaItem(id: "series", title: title, kind: .series, productionYear: year,
                                    providerIDs: ["Tvdb": "42", "AniList": "42"]))
        }
        func dates(_ title: String, _ year: Int) async throws -> [Date] {
            let episodes = try await resolver.calendarEpisodes(
                for: query(title, year), in: .init(start: day, duration: 86_400)
            )
            return episodes.map(\.airDate)
        }
        let unrelated = try await dates("Documentary", 2027)
        let season = try await dates("Another Name", 2027)
        let localized = try await dates("Localized Title", 2030)
        let corrected = try await dates("Localized Title", 2027)
        XCTAssertTrue(unrelated.isEmpty)
        XCTAssertEqual(season, [day])
        XCTAssertEqual(localized, [day])
        XCTAssertTrue(corrected.isEmpty)

        let listing = try CalendarListingFixture(listing: [
            .init(seasonNumber: 1, episodeNumber: 2, airDate: day.addingTimeInterval(3600), datePrecision: .dateAndTime)
        ])
        let fallback = SeriesScheduleResolver(pipeline: MetadataEnrichmentPipeline(providers: [
            provider, TVmazeEnrichmentProvider(client: listing)
        ]))
        let episodes = try await fallback.calendarEpisodes(
            for: query("Documentary", 2027), in: .init(start: day, duration: 86_400)
        )
        XCTAssertEqual(episodes.map(\.source), [.tvmaze])
        XCTAssertNil(episodes.first?.aniListAiringID)
    }

    func testAnimeCalendarFollowsOnlySeriesSequelsWithoutRetargetingTheShow() async throws {
        let client = try CalendarListingFixture(mediaJSON: """
        {"id":42,"relations":{"edges":[
          {"relationType":"SIDE_STORY","node":{"id":43,"type":"ANIME","format":"TV","status":"RELEASING","nextAiringEpisode":{"airingAt":1900000000,"episode":7}}},
          {"relationType":"SEQUEL","node":{"id":44,"type":"ANIME","format":"MOVIE","status":"NOT_YET_RELEASED","nextAiringEpisode":{"airingAt":1900000000,"episode":1}}},
          {"relationType":"SEQUEL","node":{"id":45,"type":"ANIME","format":"TV","status":"NOT_YET_RELEASED","nextAiringEpisode":{"id":501,"airingAt":1900000060,"episode":1}}}
        ]}}
        """)
        let pipeline = MetadataEnrichmentPipeline(
            providers: calendarProviders(client),
            config: MetadataEnrichmentConfig(order: [.anilist, .tvmaze], usesGlobalOrder: true)
        )
        let detail = await pipeline.enrich(calendarQuery, requesting: [.nextAiringEpisode], tier: .foregroundFill)
        XCTAssertNil(detail.upcomingEpisode)
        let episodes = try await SeriesScheduleResolver(pipeline: pipeline).calendarEpisodes(
            for: calendarQuery, in: DateInterval(start: day, duration: 86_400)
        )
        XCTAssertEqual(episodes.map(\.airDate), [day.addingTimeInterval(60)])
        let premiere = try XCTUnwrap(episodes.first)
        XCTAssertEqual(premiere.seriesIdentity, .external(source: "anilist", value: "42"))
        XCTAssertEqual(premiere.sourceURL?.lastPathComponent, "45")
        XCTAssertNil(premiere.seasonNumber)
        XCTAssertNil(premiere.absoluteEpisodeNumber)
        XCTAssertEqual(premiere.episodeNumber, 1)
        let show = MediaItem(id: "library", title: "Show", kind: .series, providerIDs: ["AniList": "42"])
        var releases = UpcomingReleaseBuilder.episodes(episodes, for: show)
        let previous = MediaItem(id: "previous", title: "Episode", kind: .episode, seasonNumber: 1, episodeNumber: 1)
        releases[0].excludeFromHome(EpisodePresenceIndex(ownedEpisodes: [previous]))
        let home = UpcomingHomeReleases(releases, now: day)
        XCTAssertEqual(home.releases(including: [.seasonPremieres]).map(\.item), [show])
        XCTAssertTrue(home.releases(including: [.seriesPremieres]).isEmpty)

        let saved = MediaItem(id: "saved", title: "Show II", kind: .series, productionYear: 2024,
                              providerIDs: ["AniList": "45", "Tvdb": "42"])
        let direct = try CalendarListingFixture(mediaJSON: """
        {"id":45,"title":{"romaji":"Localized Sequel"},"startDate":{"year":2030},
         "nextAiringEpisode":{"id":501,"airingAt":1900000060,"episode":1},
         "relations":{"edges":[{"relationType":"PREQUEL","node":{"id":42,"type":"ANIME","format":"TV"}}]}}
        """)
        let directResolver = SeriesScheduleResolver(pipeline: MetadataEnrichmentPipeline(
            providers: calendarProviders(direct)
        ))
        let savedEpisodes = try await directResolver.calendarEpisodes(for: MetadataQuery(saved), in: .init(start: day, duration: 86_400))
        let watchlist = UpcomingReleaseBuilder.episodes(savedEpisodes, for: saved, interests: [.watchlist])
        for input in [releases + watchlist, watchlist + releases] {
            let merged = UpcomingReleaseBuilder.merging(input)
            XCTAssertEqual(merged.map(\.item), [show])
            XCTAssertEqual(merged.first?.interests, [.watching, .watchlist])
            XCTAssertEqual(merged.first?.titleKey, UpcomingRelease.titleKey(for: show))
        }
    }

    func testAnimeCalendarTraversesFinishedSeasonsButStopsAtAmbiguousSequels() async throws {
        let first = #"{"id":42,"relations":{"edges":[{"relationType":"SEQUEL","node":{"id":43,"type":"ANIME","format":"TV","status":"FINISHED"}}]}}"#
        let airing = #"{"relationType":"SEQUEL","node":{"id":44,"type":"ANIME","format":"ONA","status":"RELEASING","nextAiringEpisode":{"airingAt":1900000000,"episode":3}}}"#
        let branch = #"{"relationType":"SEQUEL","node":{"id":42,"type":"ANIME","format":"TV","status":"FINISHED"}}"#
        for (edges, expected) in [(airing, [3]), ("\(airing),\(branch)", []), (branch, [])] {
            let client = try CalendarListingFixture(
                mediaJSON: first, linkedJSON: #"{"id":43,"relations":{"edges":[\#(edges)]}}"#
            )
            let resolver = SeriesScheduleResolver(pipeline: MetadataEnrichmentPipeline(
                providers: [AniListEnrichmentProvider(client: client)]
            ))
            let result = try await resolver.calendarEpisodes(for: calendarQuery, in: .init(start: day, duration: 60))
            XCTAssertEqual(result.compactMap(\.episodeNumber), expected)
        }
    }

    func testCancelledSequelLookupDoesNotTripTheBreakerOrCacheAnEmptySeason() async throws {
        let client = try CalendarListingFixture(
            mediaJSON: #"{"id":42,"relations":{"edges":[{"relationType":"SEQUEL","node":{"id":43,"type":"ANIME","format":"TV","status":"FINISHED"}}]}}"#,
            linkedJSON: #"{"id":43,"relations":{"edges":[{"relationType":"SEQUEL","node":{"id":44,"type":"ANIME","format":"TV","status":"RELEASING","nextAiringEpisode":{"id":501,"airingAt":1900000000,"episode":2}}}]}}"#
        )
        let breaker = ProviderCircuitBreaker(policy: .init(failureThreshold: 1))
        let resolver = SeriesScheduleResolver(pipeline: MetadataEnrichmentPipeline(providers: [
            ResilientEnrichmentProvider(
                base: AniListEnrichmentProvider(client: client), breaker: breaker, cache: ProviderResultCache()
            )
        ]))
        let query = calendarQuery
        let interval = DateInterval(start: day, duration: 86_400)
        await client.cancelNextLinkedFetch()
        let cancelled = Task { try await resolver.calendarEpisodes(for: query, in: interval) }
        do {
            _ = try await cancelled.value
            XCTFail("Cancellation is not an empty schedule")
        } catch is CancellationError {}
        let retried = try await resolver.calendarEpisodes(for: query, in: interval)
        XCTAssertEqual(retried.map(\.episodeNumber), [2])
    }

    func testSplitSeasonBroadcastRetainsListingNumbersAndMergesBothInterests() async throws {
        let media = """
        {"id":42,"nextAiringEpisode":{"id":501,"airingAt":1900000000,"episode":1},"relations":{"edges":[
          {"relationType":"PREQUEL","node":{"id":41,"type":"ANIME","format":"TV"}}
        ]}}
        """
        let show = MediaItem(id: "library", title: "Show", kind: .series, providerIDs: ["Tvdb": "42"])
        let saved = MediaItem(id: "saved", title: "Show II", kind: .series, providerIDs: ["AniList": "42"])
        let interval = DateInterval(start: day.addingTimeInterval(-86_400), duration: 10 * 86_400)
        let direct = SeriesScheduleResolver(pipeline: MetadataEnrichmentPipeline(providers: [
            AniListEnrichmentProvider(client: try CalendarListingFixture(mediaJSON: media))
        ]))
        let episodes = try await direct.calendarEpisodes(for: calendarQuery, in: interval)
        let watchlist = UpcomingReleaseBuilder.episodes(episodes, for: saved, interests: [.watchlist])
        for (precision, offset) in [(AirDatePrecision.dateOnly, -9 * 3600), (.dateOnly, 6 * 3600),
                                    (.dateAndTime, 0), (.dateAndTime, 61 * 60)] {
            let date = day.addingTimeInterval(TimeInterval(offset))
            let client = try CalendarListingFixture(mediaJSON: media, listing: [
                .init(seasonNumber: 3, episodeNumber: 13, airDate: date, datePrecision: precision),
                .init(seasonNumber: 3, episodeNumber: 14, airDate: date.addingTimeInterval(7 * 86_400), datePrecision: precision),
            ])
            let resolver = SeriesScheduleResolver(pipeline: MetadataEnrichmentPipeline(
                providers: calendarProviders(client),
                config: MetadataEnrichmentConfig(order: [.anilist, .tvmaze], usesGlobalOrder: true)
            ))
            let listing = try await resolver.calendarEpisodes(for: calendarQuery, in: interval)
            XCTAssertEqual(listing.map(\.episodeNumber), [13, 14])
            let watching = UpcomingReleaseBuilder.episodes(listing, for: show)
            for input in [watchlist + watching, watching + watchlist] {
                let merged = UpcomingReleaseBuilder.merging(input)
                XCTAssertEqual(merged.map(\.item), [show, show])
                XCTAssertEqual(merged.map(\.interests), [[.watching, .watchlist], [.watching]])
                XCTAssertEqual(merged.flatMap(\.episodes), listing)
            }
        }
    }

    func testOnlyAnIsolatedTentativeSeasonOpenerMovesToTheAnnouncedAiring() throws {
        let date = day.addingTimeInterval(7 * 86_400)
        var airing = UpcomingEpisode(
            seriesIdentity: .external(source: "anilist", value: "42"), episodeNumber: 1, airDate: date,
            datePrecision: .dateAndTime, source: .anilist, refreshedAt: day.addingTimeInterval(-86_400)
        )
        airing.aniListAiringID = 501
        let opener = UpcomingEpisode(
            seriesIdentity: .external(source: "tvdb", value: "10"), seasonNumber: 3, episodeNumber: 1,
            airDate: day, datePrecision: .dateOnly, source: .tvdb, refreshedAt: airing.refreshedAt
        )
        var listing = MetadataEnrichment(upcomingEpisodes: [opener])
        listing.calendarScheduleComplete = true
        var result = MetadataEnrichment(upcomingEpisode: airing)
        result.fillMissing(from: listing)
        XCTAssertEqual(result.upcomingEpisodes.map(\.airDate), [date])
        XCTAssertEqual(result.upcomingEpisode?.seasonNumber, 3)

        airing.refreshedAt = day.addingTimeInterval(86_400)
        var later = MetadataEnrichment(upcomingEpisode: airing)
        later.fillMissing(from: listing)
        XCTAssertEqual(later.upcomingEpisodes.map(\.airDate), [day, date])
    }

    func testAnimeListingKeepsHistoryAndUsesSeasonNumbersWithoutDuplicatingTheBroadcast() async throws {
        for (offset, expected) in [(-2, [MetadataSource.tvmaze, .anilist]), (0, [.tvmaze]), (1, [.tvmaze])] {
            let client = try CalendarListingFixture(
                mediaJSON: """
                {"id":42,"nextAiringEpisode":{"id":501,"airingAt":1900000000,"episode":1},"relations":{"edges":[
                  {"relationType":"PREQUEL","node":{"id":41,"type":"ANIME","format":"TV"}}
                ]}}
                """,
                listing: [.init(seasonNumber: offset < 0 ? 1 : 2, episodeNumber: offset < 0 ? 12 : 1,
                                airDate: day.addingTimeInterval(Double(offset) * 86_400),
                                datePrecision: .dateOnly)]
            )
            let resolver = SeriesScheduleResolver(pipeline: MetadataEnrichmentPipeline(
                providers: calendarProviders(client),
                config: MetadataEnrichmentConfig(order: [.anilist, .tvmaze], usesGlobalOrder: true)
            ))
            let result = try await resolver.calendarEpisodes(
                for: calendarQuery, in: .init(start: day.addingTimeInterval(-172_800), duration: 4 * 86_400)
            )
            XCTAssertEqual(result.map(\.source), expected)
            XCTAssertEqual(result.last?.episodeNumber, 1)
            XCTAssertNil(result.last?.absoluteEpisodeNumber)
        }
    }

    func testSingleNextEpisodeRemainsUsableWithoutAFullCalendarProvider() async throws {
        let client = try CalendarListingFixture(
            mediaJSON: #"{"id":42,"nextAiringEpisode":{"airingAt":1900000000,"episode":1}}"#
        )
        let resolver = SeriesScheduleResolver(pipeline: MetadataEnrichmentPipeline(
            providers: [AniListEnrichmentProvider(client: client)]
        ))
        let result = try await resolver.calendarEpisodes(
            for: calendarQuery, in: DateInterval(start: day, duration: 86_400)
        )
        XCTAssertEqual(result.map(\.absoluteEpisodeNumber), [1])
    }

    func testUnmatchedTitleIsNotAnOutageButMalformedOrFailedRequestsRemainRetryable() async throws {
        let query = MetadataQuery(MediaItem(id: "unknown", title: "Unlisted show", kind: .series))
        for reply: PublicFeedDiscoveryTestTransport.Reply in [
            .response("", 404, [:]), .response("", 503, [:]), .response("", 429, [:]),
            .json("not a show"), .networkFailure
        ] {
            let fixture = PublicFeedDiscoveryTestTransport([reply])
            let resolver = SeriesScheduleResolver(pipeline: MetadataEnrichmentPipeline(providers: [
                TVmazeEnrichmentProvider(client: TVmazeClient(http: fixture.http))
            ]))
            do {
                let result = try await resolver.calendarEpisodes(for: query, in: DateInterval(start: day, duration: 86_400))
                XCTAssertTrue(result.isEmpty)
                guard case .response(_, 404, _) = reply else {
                    return XCTFail("Only an authoritative unmatched title is a successful empty lookup")
                }
            } catch {
                if case .response(_, 404, _) = reply { XCTFail("An unlisted title is not a source outage") }
            }
        }
    }

    func testKnownTVmazeIdentityOnlyFetchesTheCalendarListing() async throws {
        let fixture = PublicFeedDiscoveryTestTransport([.json("[]")])
        let resolver = SeriesScheduleResolver(pipeline: MetadataEnrichmentPipeline(providers: [
            TVmazeEnrichmentProvider(client: TVmazeClient(http: fixture.http))
        ]))
        let result = try await resolver.calendarEpisodes(for: calendarQuery, in: DateInterval(start: day, duration: 86_400))
        XCTAssertTrue(result.isEmpty)
        let requests = await fixture.requests
        XCTAssertEqual(requests.compactMap { $0.url?.path }, ["/shows/42/episodes"])
    }

    func testUnmatchedProviderCannotHideFallbackOutage() async throws {
        let fixture = PublicFeedDiscoveryTestTransport([.response("", 404, [:]), .response("", 404, [:])])
        let unavailable = try CalendarListingFixture()
        await unavailable.setAvailable(false)
        let resolver = SeriesScheduleResolver(pipeline: MetadataEnrichmentPipeline(
            providers: [
                TVmazeEnrichmentProvider(client: TVmazeClient(http: fixture.http)),
                ResilientEnrichmentProvider(
                    base: TVDBEnrichmentProvider(client: unavailable),
                    breaker: ProviderCircuitBreaker(), cache: ProviderResultCache()
                )
            ],
            config: MetadataEnrichmentConfig(order: [.tvmaze, .tvdb], usesGlobalOrder: true)
        ))
        let query = MetadataQuery(MediaItem(id: "show", title: "Unlisted show", kind: .series, providerIDs: ["Tvdb": "42"]))
        do {
            _ = try await resolver.calendarEpisodes(for: query, in: DateInterval(start: day, duration: 86_400))
            XCTFail("A fallback outage must not be hidden by an unmatched primary lookup")
        } catch {
            XCTAssertEqual(error as? AppError, .notFound)
        }
    }

    private var calendarQuery: MetadataQuery {
        MetadataQuery(
            contentType: .anime, kind: .series, title: "Show", alternateTitle: nil, year: nil,
            seasonNumber: nil, episodeNumber: nil, animeIDs: AnimeIDs(),
            providerIDs: ["Tvmaze": "42", "Tvdb": "42", "AniList": "42"]
        )
    }

    private func calendarProviders(_ client: CalendarListingFixture) -> [any MetadataEnrichmentProvider] {
        [
            TVmazeEnrichmentProvider(client: client),
            TVDBEnrichmentProvider(client: client),
            AniListEnrichmentProvider(client: client),
        ]
    }
}

private struct CalendarScheduleFixture: MetadataEnrichmentProvider {
    let day: Date
    let id: MetadataSource = .tvmaze
    let capabilities: Set<MetadataCapability> = [.nextAiringEpisode]
    let policy = ProviderPolicy()

    func enrich(_ query: MetadataQuery, missing: Set<MetadataField>) async -> MetadataEnrichment {
        let historical = query.scheduleStartDate != nil
        var result = MetadataEnrichment()
        result.upcomingEpisode = .init(
            seriesIdentity: .external(source: "tvmaze", value: "42"),
            seasonNumber: 1, episodeNumber: historical ? 1 : 2,
            airDate: day.addingTimeInterval(historical ? -86_400 : 86_400),
            datePrecision: .dateOnly, source: .tvmaze, refreshedAt: day
        )
        return result
    }
}

private actor CalendarListingFixture: TVmazeEnriching, TVDBEnriching, AniListEnriching {
    private var available = true
    private var cancelLinked = false
    private let media: AniListArtworkProvider.Media
    private let linked: AniListArtworkProvider.Media?
    private let listing: [ProviderNextEpisode]
    private(set) var calls = 0

    init(mediaJSON: String = #"{"id":42}"#, linkedJSON: String? = nil, listing: [ProviderNextEpisode] = []) throws {
        media = try JSONDecoder().decode(AniListArtworkProvider.Media.self, from: Data(mediaJSON.utf8))
        linked = try linkedJSON.map { try JSONDecoder().decode(AniListArtworkProvider.Media.self, from: Data($0.utf8)) }
        self.listing = listing
    }

    func setAvailable(_ available: Bool) { self.available = available }
    func cancelNextLinkedFetch() { cancelLinked = true }

    func upcomingEpisodes(_ query: MetadataQuery, limit: Int) async -> TVmazeUpcoming? {
        calls += 1
        return available ? TVmazeUpcoming(showID: 42, episodes: listing) : nil
    }

    func upcomingEpisodes(byTVDBID id: String, limit: Int) async -> TVDBUpcomingSchedule? {
        calls += 1
        return available ? TVDBUpcomingSchedule(episodes: []) : nil
    }

    func fetchMedia(for query: MetadataQuery) async -> AniListArtworkProvider.Media? {
        calls += 1
        if query.animeIDs.anilist == 43 {
            if cancelLinked {
                cancelLinked = false
                withUnsafeCurrentTask { $0?.cancel() }
                return nil
            }
            return linked
        }
        return available ? media : nil
    }

    func resolve(_ query: MetadataQuery, wantEpisodeStill: Bool, wantOverview: Bool) async -> TVmazeResolved? { nil }
    func nextEpisode(_ query: MetadataQuery) async -> TVmazeNextEpisode? { nil }
    func resolve(byTVDBID id: String, isMovie: Bool) async -> TVDBMetadata? { nil }
    func resolve(titles: [String], year: Int?, isMovie: Bool, episodeHints: [SeriesEpisodeHint]) async -> TVDBMetadata?
    { nil }
    func backdropURL(title: String, year: Int?, isMovie: Bool, tvdbID: String?) async -> URL? { nil }
    func nextAired(byTVDBID id: String) async -> ProviderNextEpisode? { nil }
}
