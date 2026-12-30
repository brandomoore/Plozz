import XCTest
@testable import CoreModels

final class CrossServerMergeEdgeTests: XCTestCase {

    private func item(
        _ id: String,
        title: String,
        kind: MediaItemKind,
        year: Int? = nil,
        account: String,
        ids: [String: String] = [:],
        season: Int? = nil,
        episode: Int? = nil,
        versions: [MediaVersion] = [],
        resume: TimeInterval? = nil,
        played: Bool = false,
        lastPlayed: Date? = nil
    ) -> MediaItem {
        MediaItem(
            id: id,
            title: title,
            kind: kind,
            seasonNumber: season,
            episodeNumber: episode,
            productionYear: year,
            resumePosition: resume,
            isPlayed: played,
            providerIDs: ids,
            sourceAccountID: account,
            versions: versions,
            lastPlayedAt: lastPlayed
        )
    }

    // MARK: Mixed movie / episode safety (criterion 6)

    func testMovieAndEpisodeWithSameTitleAndYearDoNotMerge() {
        let film = item("m", title: "Heat", kind: .movie, year: 1995, account: "plex")
        let episode = item("e", title: "Heat", kind: .episode, year: 1995, account: "jelly")
        let merged = MediaItemMerger.merge([film, episode])
        XCTAssertEqual(Set(merged.map(\.id)), ["m", "e"])
        XCTAssertTrue(merged.allSatisfy { $0.sources.isEmpty })
    }

    func testEpisodesWithSameExternalIDMergeAcrossServers() {
        let a = item(
            "a",
            title: "Ozymandias",
            kind: .episode,
            account: "plex",
            ids: ["Tvdb": "4877506"],
            season: 5,
            episode: 14
        )
        let b = item(
            "b",
            title: "Ozymandias",
            kind: .episode,
            account: "jelly",
            ids: ["Tvdb": "4877506"],
            season: 5,
            episode: 14
        )
        let merged = MediaItemMerger.merge([a, b])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].sources.map(\.accountID), ["plex", "jelly"])
    }

    // MARK: Plex global guid (Watchlist ghost-gap regression)

    func testWatchlistShowsWithSamePlexGuidMergeAcrossAccounts() {
        // Plex Watchlist can return the same global GUID across servers without the
        // external Guid array.
        let a = item("g1", title: "Baby Reindeer", kind: .series, account: "acctA",
                     ids: ["PlexGuid": "plex://show/65775ffef0d9d4f00f4d8f4e"])
        let b = item("g1", title: "Baby Reindeer", kind: .series, account: "acctB",
                     ids: ["PlexGuid": "plex://show/65775ffef0d9d4f00f4d8f4e"])
        let merged = MediaItemMerger.merge([a, b])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].sources.map(\.accountID), ["acctA", "acctB"])
    }

    func testDifferentPlexGuidsDoNotMerge() {
        let a = item("g1", title: "Baby Reindeer", kind: .series, account: "acctA",
                     ids: ["PlexGuid": "plex://show/aaaa"])
        let b = item("g2", title: "Severance", kind: .series, account: "acctA",
                     ids: ["PlexGuid": "plex://show/bbbb"])
        let merged = MediaItemMerger.merge([a, b])
        XCTAssertEqual(merged.count, 2)
    }

    func testWatchlistDiscoverStubContributesNoPlayableSource() {
        // A Plex Discover stub uses the tail of its global GUID as its ID, not a server
        // ratingKey that Plex can play.
        let guid = "plex://show/65775ffef0d9d4f00f4d8f4e"
        let stubA = item("65775ffef0d9d4f00f4d8f4e", title: "Baby Reindeer", kind: .series,
                         account: "acctA", ids: ["PlexGuid": guid])
        let stubB = item("65775ffef0d9d4f00f4d8f4e", title: "Baby Reindeer", kind: .series,
                         account: "acctB", ids: ["PlexGuid": guid])
        let libraryRef = MediaSourceRef(accountID: "acctB", itemID: "12860")

        let merged = MediaItemMerger.merge(
            [stubA, stubB],
            identitySources: { _ in [libraryRef] }
        )

        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].sources.map(\.id), ["acctB:12860"],
                       "Only the real library copy is a playable source; the Discover stubs add none")
        XCTAssertFalse(merged[0].sources.contains { $0.itemID == "65775ffef0d9d4f00f4d8f4e" },
                       "No source may point at the un-playable global Discover id")
    }

    func testNonStubPlexItemStillContributesItsSource() {
        let libraryItem = item("12860", title: "Baby Reindeer", kind: .series, account: "acctB",
                               ids: ["PlexGuid": "plex://show/65775ffef0d9d4f00f4d8f4e"])
        let twin = MediaSourceRef(accountID: "acctA", itemID: "999")

        let merged = MediaItemMerger.merge(
            [libraryItem],
            identitySources: { _ in [twin] }
        )

        XCTAssertEqual(merged.count, 1)
        XCTAssertTrue(merged[0].sources.contains { $0.id == "acctB:12860" },
                      "A real library item (id = ratingKey ≠ guid tail) keeps its own source")
    }

    // MARK: Partial / garbage metadata (criterion 6)

    func testMovieMissingYearDoesNotMergeWithYearedTwin() {
        let yeared = item("a", title: "Dune", kind: .movie, year: 2021, account: "plex")
        let noYear = item("b", title: "Dune", kind: .movie, year: nil, account: "jelly")
        XCTAssertEqual(MediaItemMerger.merge([yeared, noYear]).count, 2)
    }

    func testWhitespaceOnlyExternalIDIsIgnored() {
        let a = item("a", title: "A Film", kind: .movie, year: 2000, account: "plex", ids: ["Tmdb": "   "])
        let b = item("b", title: "B Film", kind: .movie, year: 2001, account: "jelly", ids: ["Tmdb": ""])
        let merged = MediaItemMerger.merge([a, b])
        XCTAssertEqual(merged.count, 2, "Blank ids fall back to title identity, which differs here")
        XCTAssertTrue(MediaItemIdentity.identities(for: a).allSatisfy {
            if case .external = $0 { return false }
            return true
        }, "A whitespace external id yields no external identity")
    }

    func testCaseInsensitiveExternalIDsMerge() {
        let a = item("a", title: "Dune", kind: .movie, year: 2021, account: "plex", ids: ["TMDB": "438631"])
        let b = item("b", title: "Dune", kind: .movie, year: 2021, account: "jelly", ids: ["tmdb": "438631"])
        XCTAssertEqual(MediaItemMerger.merge([a, b]).count, 1)
    }

    // MARK: Same external id, different edition (criterion 4 × 1)

    func testSameExternalIDDifferentEditionMergesButKeepsBothEditions() {
        let extended = MediaVersion(id: "ext", name: "Dune (2021) Extended BluRay-2160p", height: 2160)
        let theatrical = MediaVersion(id: "thr", name: "Dune (2021) Theatrical BluRay-2160p", height: 2160)
        let plex = item("p", title: "Dune", kind: .movie, year: 2021, account: "plex",
                        ids: ["Tmdb": "438631"], versions: [extended])
        let jelly = item("j", title: "Dune", kind: .movie, year: 2021, account: "jelly",
                         ids: ["Tmdb": "438631"], versions: [theatrical])

        let merged = MediaItemMerger.merge([plex, jelly])
        XCTAssertEqual(merged.count, 1)
        let card = merged[0]
        XCTAssertEqual(card.sources.count, 2)
        XCTAssertEqual(card.sources[0].versions.first?.editionLabel, "Extended")
        XCTAssertEqual(card.sources[1].versions.first?.editionLabel, "Theatrical")
    }

    // MARK: Split-guard: contradicting external-id false merge (Scream 6/7)

    func testDifferentMoviesSharingBadExternalIDAreSplit() {
        let scream6 = item("s6", title: "Scream 6", kind: .movie, year: 2023, account: "plex", ids: ["Tmdb": "934433"])
        let scream7 = item("s7", title: "Scream 7", kind: .movie, year: 2026, account: "jelly", ids: ["Tmdb": "934433"])
        let merged = MediaItemMerger.merge([scream6, scream7])
        XCTAssertEqual(merged.count, 2, "Two distinct films must not collapse via a single bad shared id")
        XCTAssertEqual(Set(merged.map(\.id)), ["s6", "s7"])
        XCTAssertTrue(merged.allSatisfy { $0.sources.isEmpty }, "Neither should absorb the other as a version")
    }

    func testContradictingMovieSplitEvenWhenImpostorIsPrimary() {
        let scream7 = item("s7", title: "Scream 7", kind: .movie, year: 2026, account: "a", ids: ["Tmdb": "934433"])
        let scream6a = item("s6a", title: "Scream 6", kind: .movie, year: 2023, account: "b", ids: ["Tmdb": "934433"])
        let scream6b = item("s6b", title: "Scream 6", kind: .movie, year: 2023, account: "c", ids: ["Tmdb": "934433"])
        let merged = MediaItemMerger.merge([scream7, scream6a, scream6b])
        XCTAssertEqual(merged.count, 2)
        let byIsScream7 = Dictionary(grouping: merged) { $0.title == "Scream 7" }
        XCTAssertEqual(byIsScream7[true]?.first?.sources.isEmpty, true, "Scream 7 stands alone")
        let scream6Card = byIsScream7[false]?.first
        XCTAssertEqual(scream6Card?.sources.map(\.accountID).sorted(), ["b", "c"], "Both real Scream 6 copies merge")
    }

    func testMatchingYearRescuesSharedIDDespiteDifferentTitles() {
        let a = item("a", title: "Scream", kind: .movie, year: 2022, account: "plex", ids: ["Tmdb": "646385"])
        let b = item("b", title: "Panico", kind: .movie, year: 2022, account: "jelly", ids: ["Tmdb": "646385"])
        XCTAssertEqual(MediaItemMerger.merge([a, b]).count, 1, "A matching year rescues a shared id even when titles differ")
    }

    func testTitleSubtitleVariantStaysMerged() {
        let a = item("a", title: "Dune", kind: .movie, year: 2021, account: "plex", ids: ["Tmdb": "438631"])
        let b = item("b", title: "Dune Part Two", kind: .movie, year: 2021, account: "jelly", ids: ["Tmdb": "438631"])
        XCTAssertEqual(MediaItemMerger.merge([a, b]).count, 1)
    }

    func testSparseMetadataTwinIsNotSplit() {
        let full = item("a", title: "The Batman", kind: .movie, year: 2022, account: "plex", ids: ["Tmdb": "414906"])
        let sparse = item("b", title: "The Batman", kind: .movie, year: nil, account: "jelly", ids: ["Tmdb": "414906"])
        XCTAssertEqual(MediaItemMerger.merge([full, sparse]).count, 1, "A sparse-metadata twin is not split")
    }

    func testBaseTitleVsNumberedSequelSharingBadIDSplitsOnYearConflict() {
        let original = item("a", title: "Scream", kind: .movie, year: 1996, account: "plex", ids: ["Tmdb": "934433"])
        let sixth = item("b", title: "Scream 6", kind: .movie, year: 2023, account: "jelly", ids: ["Tmdb": "934433"])
        XCTAssertEqual(MediaItemMerger.merge([original, sixth]).count, 2, "A base title and its numbered sequel with a hard year conflict must not merge")
    }

    func testIdenticalTitleNeverSplitsEvenWithYearGap() {
        let a = item("a", title: "Halloween", kind: .movie, year: 1978, account: "plex", ids: ["Tmdb": "948"])
        let b = item("b", title: "Halloween", kind: .movie, year: 2018, account: "jelly", ids: ["Tmdb": "948"])
        XCTAssertEqual(MediaItemMerger.merge([a, b]).count, 1, "Identical titles stay merged; year slips must not false-split")
    }

    // MARK: Split-guard: series false merge (One Piece anime vs live-action)

    func testSeriesSharingBadExternalIDWithLargeYearGapAreSplit() {
        let anime = item("a", title: "One Piece", kind: .series, year: 1999, account: "plex", ids: ["Tvdb": "81797"])
        let live = item("l", title: "One Piece", kind: .series, year: 2023, account: "jelly", ids: ["Tvdb": "81797"])
        let merged = MediaItemMerger.merge([anime, live])
        XCTAssertEqual(merged.count, 2, "Anime and live-action must not collapse via a single bad shared id")
        XCTAssertEqual(Set(merged.map(\.id)), ["a", "l"])
        XCTAssertTrue(merged.allSatisfy { $0.sources.isEmpty }, "Neither should absorb the other as a source")
    }

    func testSameShowSeriesWithMatchingYearStaysMerged() {
        let a = item("a", title: "One Piece", kind: .series, year: 1999, account: "plex", ids: ["Tvdb": "81797"])
        let b = item("b", title: "ONE PIECE (Subtitled)", kind: .series, year: 1999, account: "jelly", ids: ["Tvdb": "81797"])
        let merged = MediaItemMerger.merge([a, b])
        XCTAssertEqual(merged.count, 1, "A same-year same-show series must stay merged across differing titles")
        XCTAssertEqual(merged[0].sources.map(\.accountID).sorted(), ["jelly", "plex"])
    }

    func testTransitiveSeriesFalseMergeAcrossThreeServersIsSplit() {
        let animePlex = item("ap", title: "One Piece", kind: .series, year: 1999, account: "plex", ids: ["Tvdb": "81797"])
        let liveJelly = item("lj", title: "One Piece", kind: .series, year: 2023, account: "jelly", ids: ["Tvdb": "81797"])
        let animeJelly = item("aj", title: "One Piece", kind: .series, year: 1999, account: "jelly", ids: ["Tvdb": "81797"])
        let merged = MediaItemMerger.merge([animePlex, liveJelly, animeJelly])
        let byYear = Dictionary(grouping: merged) { $0.productionYear }
        XCTAssertEqual(merged.count, 2, "Exactly two cards: the merged anime and the live-action")
        XCTAssertEqual(byYear[1999]?.first?.sources.map(\.accountID).sorted(), ["jelly", "plex"],
                       "Both 1999 anime copies merge across servers")
        XCTAssertEqual(byYear[2023]?.first?.sources.isEmpty, true, "The 2023 live-action stands alone")
    }

    func testSeriesWithoutYearsNeverSplitOnSharedID() {
        let a = item("a", title: "One Piece", kind: .series, year: nil, account: "plex", ids: ["Tvdb": "81797"])
        let b = item("b", title: "One Piece", kind: .series, year: nil, account: "jelly", ids: ["Tvdb": "81797"])
        XCTAssertEqual(MediaItemMerger.merge([a, b]).count, 1, "A yearless series twin is not split")
    }

    // MARK: - refineComponent / plausiblyContradicts unit edges

    func testSeriesContradictOnlyOnLargeProductionYearGap() {
        let near6 = item("a", title: "Scream", kind: .series, year: 2023, account: "x")
        let near7 = item("b", title: "Scream", kind: .series, year: 2026, account: "y")
        XCTAssertFalse(MediaItemMerger.plausiblyContradicts(near6, near7),
                       "A small year gap between same-named series is not a contradiction")

        let anime = item("c", title: "One Piece", kind: .series, year: 1999, account: "x")
        let live = item("d", title: "One Piece", kind: .series, year: 2023, account: "y")
        XCTAssertTrue(MediaItemMerger.plausiblyContradicts(anime, live),
                      "A large production-year gap between same-named series contradicts")

        let yearless = item("e", title: "One Piece", kind: .series, year: nil, account: "z")
        XCTAssertFalse(MediaItemMerger.plausiblyContradicts(anime, yearless),
                       "A series with no year never contradicts")
    }

    func testRefineComponentKeepsSingleMemberUntouched() {
        let only = item("a", title: "Scream 6", kind: .movie, year: 2023, account: "x")
        XCTAssertEqual(MediaItemMerger.refineComponent([only]).count, 1)
    }

    // MARK: Conflicting progress reconciliation (criterion 5)

    func testConflictingProgressEqualTimestampsResolvesDeterministically() {
        let when = Date(timeIntervalSince1970: 1_000)
        let a = MediaSourceRef(accountID: "a", itemID: "a1", resumePosition: 120, lastPlayedAt: when)
        let b = MediaSourceRef(accountID: "b", itemID: "b1", resumePosition: 600, lastPlayedAt: when)
        let first = MediaItemMerger.unifiedWatchState(from: [a, b])
        let second = MediaItemMerger.unifiedWatchState(from: [a, b])
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.lastPlayedAt, when)
        XCTAssertTrue([120.0, 600.0].contains(first.resumePosition ?? -1))
    }

    func testNewerProgressOnAlternateBeatsOlderProgressOnPrimary() {
        let primary = item("p", title: "Dune", kind: .movie, year: 2021, account: "plex",
                           ids: ["Tmdb": "1"], resume: 60, lastPlayed: Date(timeIntervalSince1970: 10))
        let alternate = item("j", title: "Dune", kind: .movie, year: 2021, account: "jelly",
                             ids: ["Tmdb": "1"], resume: 1_800, lastPlayed: Date(timeIntervalSince1970: 5_000))
        let card = MediaItemMerger.merge([primary, alternate])[0]
        XCTAssertEqual(card.id, "p", "Primary identity is preserved")
        XCTAssertEqual(card.resumePosition, 1_800, "Unified progress reflects the newer alternate play")
        XCTAssertEqual(card.lastPlayedAt, Date(timeIntervalSince1970: 5_000))
    }

    func testMarkWatchedOnAnyServerFoldsToWatchedWhenNewest() {
        let primary = item("p", title: "Dune", kind: .movie, year: 2021, account: "plex",
                           ids: ["Tmdb": "1"], resume: 300, lastPlayed: Date(timeIntervalSince1970: 10))
        let alternate = item("j", title: "Dune", kind: .movie, year: 2021, account: "jelly",
                             ids: ["Tmdb": "1"], played: true, lastPlayed: Date(timeIntervalSince1970: 9_000))
        let card = MediaItemMerger.merge([primary, alternate])[0]
        XCTAssertTrue(card.isPlayed)
        XCTAssertNil(card.resumePosition)
    }

    // MARK: Order / determinism

    func testInterleavedMixOnlyMergesTrueDuplicates() {
        let dunePlex = item("dp", title: "Dune", kind: .movie, year: 2021, account: "plex", ids: ["Tmdb": "1"])
        let arrival = item("ar", title: "Arrival", kind: .movie, year: 2016, account: "plex", ids: ["Tmdb": "2"])
        let duneJelly = item("dj", title: "Dune", kind: .movie, year: 2021, account: "jelly", ids: ["Tmdb": "1"])
        let show = item("sh", title: "Severance", kind: .series, account: "jelly", ids: ["Tvdb": "9"])

        let merged = MediaItemMerger.merge([dunePlex, arrival, duneJelly, show])
        XCTAssertEqual(merged.map(\.id), ["dp", "ar", "sh"], "First-seen order preserved; only Dune collapses")
        XCTAssertEqual(merged[0].sources.map(\.accountID), ["plex", "jelly"])
    }

    // MARK: ID-less row recovery via the identity index (criterion 2/4)

    /// Plex can omit the Guid array from a list response even when the individual metadata
    /// record contains it.
    func testIdlessRowMergesWithExternalTwinViaIndexMembership() {
        let jelly = item("j1", title: "The Matrix", kind: .movie, year: 1999, account: "jelly", ids: ["Imdb": "tt0133093"])
        let plex = item("p1", title: "The Matrix", kind: .movie, account: "plex")

        let snapshot = IdentityIndexSnapshot(byIdentity: [
            .external(source: "imdb", value: "tt0133093"): [
                IndexedSource(accountID: "jelly", itemID: "j1", kind: .movie),
                IndexedSource(accountID: "plex", itemID: "p1", kind: .movie)
            ]
        ])
        let merged = MediaItemMerger.merge(
            [jelly, plex],
            identitySources: { snapshot.sourceRefs(for: $0) }
        )
        XCTAssertEqual(merged.count, 1, "The index knows both are one title, so the id-less row must collapse into the twin")
        XCTAssertEqual(Set(merged[0].sources.map(\.accountID)), ["jelly", "plex"])
    }

    func testIdlessRowStaysSeparateWhenIndexDoesNotKnowIt() {
        let jelly = item("j1", title: "The Matrix", kind: .movie, year: 1999, account: "jelly", ids: ["Imdb": "tt0133093"])
        let plex = item("p1", title: "The Matrix", kind: .movie, account: "plex")

        let snapshot = IdentityIndexSnapshot(byIdentity: [
            .external(source: "imdb", value: "tt0133093"): [
                IndexedSource(accountID: "jelly", itemID: "j1", kind: .movie)
            ]
        ])
        let merged = MediaItemMerger.merge(
            [jelly, plex],
            identitySources: { snapshot.sourceRefs(for: $0) }
        )
        XCTAssertEqual(merged.count, 2, "No index knowledge of the id-less row ⇒ no guess-merge")
    }
}
