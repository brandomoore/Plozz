import XCTest
import CoreModels
@testable import FeatureSearchCore

final class SearchPolicyTests: XCTestCase {
    func testMusicSearchMatchesArtistAndTitleInEitherOrderBeforeRelatedHits() {
        let song = MusicSearchHit.track(.init(id: "s", title: "Echo", artistName: "Björk"))
        let album = MusicSearchHit.album(.init(id: "a", title: "Echo", artistName: "Another Artist"))
        for (term, expected) in [("echo bjork", song), ("Björk Echo", song), ("Another Artist Echo", album)] {
            let sections = SearchSection.rankedSections(
                library: [.init(id: "f", title: term + " Story", kind: .movie)], discovery: [],
                query: .init(term), limit: 40, music: [.artist(.init(id: "p", name: term + " Band")), album, song]
            )
            XCTAssertEqual(sections.first?.resultGroups(columns: 2).first?.music.first, expected)
        }
    }

    func testMusicTitlePhrasesOutrankSubstringAndRelatedHitsBeforeTopResultsCutoff() {
        let music: [MusicSearchHit] = [
            .track(.init(id: "1", title: "Daybreak", albumTitle: "Blue Sky")),
            .artist(.init(id: "2", name: "The Blue Skylarks")),
            .album(.init(id: "3", title: "Under a Blue Sky")),
            .track(.init(id: "4", title: "Blue Sky Tonight")),
            .artist(.init(id: "5", name: "Blue Sky"))
        ]
        let sections = SearchSection.rankedSections(
            library: [.init(id: "film", title: "Sky", kind: .movie)], discovery: [],
            query: .init("blue sky"), limit: 40, music: music
        )
        let expected = ["Blue Sky", "Blue Sky Tonight", "Under a Blue Sky", "The Blue Skylarks"]
        XCTAssertEqual(sections.first?.resultGroups(columns: 4).first?.music.map(\.title), expected)
        XCTAssertEqual(sections.first { $0.kind == .music }?.music.map(\.title), expected + ["Daybreak"])
    }

    func testMixedSearchUsesWholeRowsAndKeepsMusicNextToTitleFilters() throws {
        let videos = [
            MediaItem(id: "film", title: "Blue", kind: .movie),
            MediaItem(id: "show", title: "Blue Skies", kind: .series),
            MediaItem(id: "episode", title: "A Blue Moon", kind: .episode)
        ]
        let music = ["Blue", "Blue Sky", "Blue Moon", "Blue River"].map { MusicSearchHit.artist(.init(id: $0, name: $0)) }
        let sections = SearchSection.rankedSections(library: videos, discovery: [], query: .init("Blue"),
                                                    limit: 40, music: music)
        XCTAssertEqual(SearchSection.scopes(in: sections), [.topResults, .movies, .tvShows, .music, .episodes])
        let top = try XCTUnwrap(sections.first)
        let groups = top.resultGroups(columns: 2)
        XCTAssertEqual(groups.map(\.id), [.video, .music, .more])
        XCTAssertEqual(groups.flatMap { top.items[$0.itemRange] }.map(\.id), videos.map(\.id))
        XCTAssertEqual(groups.first?.itemRange, 0..<2)
        XCTAssertEqual(groups.flatMap(\.music), Array(music.prefix(2)))
        XCTAssertEqual(top.resultGroups(columns: 7).map(\.id), [.video, .music])
        XCTAssertEqual(top.resultGroups(columns: 1).flatMap(\.music).count, 3)
        let filter = try XCTUnwrap(sections.first { $0.kind == .music })
        XCTAssertEqual(filter.resultGroups(columns: 2).flatMap(\.music), music)
    }

    func testMusicPrefixBeatsLaterTitleMentionsButNotMatchingVideoPrefixes() {
        for (title, leads) in [("The Northern Lights", true), ("Northern Lights", false)] {
            let sections = SearchSection.rankedSections(
                library: [.init(id: "1", title: title, kind: .series)], discovery: [], query: .init("North"),
                limit: 40, music: [.artist(.init(id: "2", name: "Northbound"))]
            )
            XCTAssertEqual(sections.first?.resultGroups(columns: 3).first?.id, leads ? .music : .video)
        }
    }

    func testSurnameRanksPlayableAndKnownForCreditsBeforeTitleMentionsWithoutHidingExactTitles() {
        let query = LibrarySearchQuery("chalamet")
        let star = MediaPerson(id: "actor", name: "Timothée Chalamet")
        let dune = discoveryItem(438631, "Dune", .movie)
        let wonka = discoveryItem(787699, "Wonka", .movie)
        let person = SearchPerson(person: star, accountID: nil, credits: [dune, wonka])
        let sibling = MediaPerson(id: "sibling", name: "Pauline Chalamet")
        let siblingFilm = MediaItem(id: "sibling-film", title: "Another credit", kind: .movie, people: [sibling])
        let playable = MediaItem(id: "native", title: dune.title, kind: .movie, providerIDs: dune.providerIDs)
        let otherFilm = MediaItem(id: "other", title: "Another film", kind: .movie, people: [star])
        let mention = discoveryItem(2, "I Blame Chalamet", .movie)
        let exact = discoveryItem(3, "Chalamet", .movie)
        let people = [person, SearchPerson(person: sibling, accountID: "library")]
        let sections = SearchSection.rankedSections(library: [siblingFilm, otherFilm, playable], discovery: [mention, exact, dune, wonka],
                                                   query: query, limit: 3, people: people)
        XCTAssertEqual(sections.first?.items.map(\.id), [exact.id, playable.id, otherFilm.id, siblingFilm.id, wonka.id, mention.id])
        XCTAssertEqual(sections.first?.people, people)
        for term in ["Timothée", "Chalam"] {
            let partial = SearchSection.rankedSections(library: [otherFilm], discovery: [exact],
                                                      query: .init(term), limit: 4, people: [person])
            if term == "Chalam" { XCTAssertEqual(partial.first?.items.first?.id, exact.id) }
            XCTAssertFalse(LibrarySearchQuery(term).matchesCompleteSurname(star.name))
        }
        let local = MediaSearchPage(candidates: [mention, otherFilm, exact], query: query, limit: 2)
        XCTAssertEqual(local.items.map(\.id), [exact.id, otherFilm.id])
    }

    func testBroadPersonSearchRetainsCreditEvidencePastTitleLimitAndUsesCatalogOrder() throws {
        let query = LibrarySearchQuery("Jenna")
        let ortega = MediaPerson(id: "actor:16915", name: "Jenna Ortega")
        let other = MediaPerson(id: "different", name: "Jenna Hogan")
        var wednesday = discoveryItem(119051, "Wednesday", .series), x = discoveryItem(760104, "X", .movie)
        wednesday.people = [ortega]
        x.people = [ortega]
        let otherFilms = (1...3).map { index in
            MediaItem(id: "j\(index)", title: "Jenna \(index)", kind: .movie,
                      people: [other], providerIDs: ["Tmdb": String(index)])
        }
        let page = MediaSearchPage(candidates: otherFilms + [wednesday, x],
                                   query: query, limit: 1)
        let library = SearchPerson.candidates(in: page, accountID: "library")
        XCTAssertEqual(SearchPerson.matches(library, query: query, limit: 1).first?.person.id, other.id)
        let catalog = MediaPerson(id: "tmdb:person:974169", name: ortega.name, imageURL: URL(string: "https://example.invalid/portrait"))
        let discovery = SearchPerson.candidates(in: .init(items: [x, wednesday], people: [catalog],
                                                        knownForByPerson: [catalog.id: [wednesday.id, x.id]]), accountID: nil)
        let merged = SearchPerson.matches(library + discovery, query: query, limit: 10)
        XCTAssertEqual(page.items.map(\.id), ["j1"])
        XCTAssertEqual(merged.map(\.person.id), [ortega.id, other.id])
        let first = try XCTUnwrap(merged.first)
        XCTAssertEqual(first.sources.tmdbID, 974169)
        XCTAssertEqual(first.sources.nativeIDs, ["library": [ortega.id]])
        XCTAssertEqual(first.person.imageURL, catalog.imageURL)
        let exact = SearchPerson(person: .init(id: "mononym", name: "Jenna"), accountID: "library")
        XCTAssertEqual(SearchPerson.matches(library + discovery + [exact], query: query, limit: 1).first?.id, exact.id)
    }

    func testCorroboratedLibraryCreditsAndGlobalAliasesOpenOneRoutePerSteveMcQueen() {
        let query = LibrarySearchQuery("Steve McQueen")
        let widows = discoveryItem(401469, "Widows", .movie)
        let slave = discoveryItem(76203, "12 Years a Slave", .movie)
        let bullitt = discoveryItem(916, "Bullitt", .movie)
        func hit(_ id: String, _ account: String?, guid: String? = nil, tmdb: Int? = nil,
                 _ credits: [MediaItem]) -> SearchPerson {
            .init(person: .init(id: id, name: query.text, imageURL: account == nil ? URL(string: "https://example.invalid/\(id)") : nil,
                                externalID: guid, creditIdentity: tmdb.map { "tmdb:person:\($0)" }),
                  accountID: account, credits: credits)
        }
        let plex = hit("director:1", "plex", guid: "p", [widows, slave])
        let role = hit("writer:2", "plex", guid: "p", [])
        let emby = hit("123", "emby", tmdb: 72757, [slave, widows])
        let director = hit("tmdb:person:72757", nil, [slave])
        let actor = hit("tmdb:person:13565", nil, [bullitt])
        let merged = SearchPerson.matches([plex, director, actor, role, emby], query: query, limit: 40)
        XCTAssertEqual(merged.map(\.id), [plex.id, actor.id])
        XCTAssertEqual(merged.map(\.distinguishingCredit), [slave.title, bullitt.title])
        XCTAssertEqual(merged.first?.person.imageURL, director.person.imageURL)
        XCTAssertEqual(merged.first?.sources.nativeIDs, ["plex": ["director:1", "writer:2"], "emby": ["123"]])
        XCTAssertEqual(merged.first?.sources.tmdbID, 72757)
        XCTAssertEqual(merged.last?.sources.knownFor.map(\.title), ["Bullitt"])

        let ambiguous = hit("tmdb:person:13565", nil, [widows, slave])
        XCTAssertEqual(SearchPerson.matches([plex, emby, ambiguous], query: query, limit: 40).count, 3)
        XCTAssertEqual(SearchPerson.matches([plex, hit("local", "other", [widows, widows])], query: query, limit: 40).count, 2)
        XCTAssertEqual(SearchPerson.matches([plex, hit("local", "other", [widows, discoveryItem(76203, "Different show", .series)])],
                                            query: query, limit: 40).count, 2)
    }

    func testTyposRequireOneEditInOneLongWordAndPreserveTheWholeTitle() throws {
        for (query, title) in [("Hallwoeen", "halloween"), ("Hallowen II", "halloween ii"),
                               ("beatlejuice", "beetlejuice"), ("Ratatouillle", "ratatouille")] {
            XCTAssertTrue(try XCTUnwrap(SearchTitleTypo(LibrarySearchQuery(query))).accepts(title), query)
        }
        for query in ["War", "Fargo", "1899", "Ghosts (2019)", "!!!", "Halloween +++"] {
            XCTAssertNil(SearchTitleTypo(LibrarySearchQuery(query)), query)
        }
        let query = try XCTUnwrap(SearchTitleTypo(LibrarySearchQuery("Hallowen II")))
        for other in ["halloween", "halloween iii", "halloween ii returns", "holloween ii", "hallowed 2"] {
            XCTAssertFalse(query.accepts(other), other)
        }
    }

    func testExactTitlesAcrossKindsBeatPrefixAndMetadataBeforeFiltering() {
        let show = MediaItem(id: "show", title: "War", kind: .series)
        let film = MediaItem(id: "film", title: "War", kind: .movie, productionYear: 2007)
        let partial = MediaItem(id: "partial", title: "War Dogs", kind: .movie)
        let collection = MediaItem(id: "box", title: "Action Box Set", kind: .collection)
        let outside = discoveryItem(9, "Warfare", .movie)
        let sections = SearchSection.rankedSections(
            library: [partial, collection, show, film], discovery: [outside],
            query: LibrarySearchQuery("war"), limit: 40
        )
        XCTAssertEqual(SearchSection.results(in: sections, scope: nil).map(\.id),
                       ["show", "film", "partial", outside.id, "box"])
        XCTAssertEqual(SearchSection.results(in: sections, scope: .movies).map(\.id),
                       ["film", "partial", outside.id])
    }

    func testBroadTitleSearchPutsPlayableFranchiseMatchesBeforeRequestOnlyNamesakes() {
        let show = MediaItem(id: "havens", title: "Avatar: Seven Havens", kind: .series)
        let sequel = MediaItem(id: "sequel", title: "Avatar: The Way of Water", kind: .movie)
        let film = MediaItem(id: "film", title: "Avatar", kind: .movie, productionYear: 2009)
        let mention = MediaItem(id: "mention", title: "The King's Avatar", kind: .series)
        let partial = MediaItem(id: "partial", title: "Avatars", kind: .movie)
        let episode = MediaItem(id: "episode", title: "Avatar", kind: .episode)
        let namesakes = (1...5).map { discoveryItem($0, "Avatar", .movie) }
        let sections = SearchSection.rankedSections(
            library: [mention, partial, episode, show, sequel, film], discovery: namesakes,
            query: .init("Avatar"), limit: 40
        )
        XCTAssertEqual(sections.first?.items.map(\.id),
                       [film.id, show.id, sequel.id] + namesakes.map(\.id) + [partial.id, mention.id, episode.id])
        XCTAssertEqual(SearchSection.results(in: sections, scope: .movies).map(\.id),
                       [film.id, sequel.id] + namesakes.map(\.id) + [partial.id])
        XCTAssertEqual(SearchSection.results(in: sections, scope: .notInLibrary), namesakes)
    }

    func testSpecificCatalogTitleOrYearStillBeatsLibraryPrefix() {
        var original = discoveryItem(1, "Avatar", .movie)
        original.productionYear = 2011
        let sequel = MediaItem(id: "sequel", title: "Avatar 2011 Special", kind: .movie)
        let title = discoveryItem(2, "Avatar: Seven Havens", .series)
        let extra = MediaItem(id: "extra", title: "Avatar: Seven Havens Behind the Scenes", kind: .movie)
        for (term, match) in [("Avatar 2011", original), ("Avatar Seven Havens", title)] {
            let sections = SearchSection.rankedSections(library: [sequel, extra], discovery: [original, title],
                                                        query: .init(term), limit: 40)
            XCTAssertEqual(sections.first?.items.first?.id, match.id)
        }
    }

    func testCompactFranchiseSearchPrefersOwnedFilmsButKeepsAnExplicitDiscoveryMatch() {
        let owned = ["The Amazing Spider-Man", "The Amazing Spider-Man 2", "Spider-Man", "Spider-Man 2", "Spider-Man 3"]
            .map { MediaItem(id: $0, title: $0, kind: .movie) }
        let japanese = discoveryItem(2640, "Japanese Spiderman", .series)
        func top(_ query: String) -> [String] {
            SearchSection.rankedSections(library: owned, discovery: [japanese], query: .init(query), limit: 40)
                .first?.items.map(\.title) ?? []
        }
        XCTAssertEqual(top("spiderman"), ["Spider-Man", "Spider-Man 2", "Spider-Man 3",
                                          "The Amazing Spider-Man", "The Amazing Spider-Man 2", "Japanese Spiderman"])
        XCTAssertEqual(top("spider man").first, "Spider-Man")
        XCTAssertEqual(top("spiderman 2").first, "Spider-Man 2")
        XCTAssertEqual(top("Japanese Spider-Man").first, japanese.title)
        XCTAssertEqual(top("japanese spiderman").first, japanese.title)
        XCTAssertFalse(LibrarySearchQuery("spiderman").matchesSpokenTitle(owned[2]))
    }

    func testCompactTitleBoundariesOriginalTitlesAndExplicitEditions() {
        let items = ["Iron Mankind", "Iron Man 2", "Iron Man", "The Antman", "Ant-Man", "Nine 11", "Rock & Roll"]
            .map { MediaItem(id: $0, title: $0, kind: .movie) }
        XCTAssertEqual(LibrarySearchQuery("ironman").ranked(items).prefix(2).map(\.title), ["Iron Man", "Iron Man 2"])
        XCTAssertEqual(LibrarySearchQuery("antman").ranked(items).first?.title, "Ant-Man")
        XCTAssertFalse(LibrarySearchQuery("rockroll").matchesWholeDisplayTitle(items[6]))
        XCTAssertFalse(LibrarySearchQuery("nine11").matchesWholeDisplayTitle(items[5]))
        let old = MediaItem(id: "old", title: "Spider-Man", kind: .movie, productionYear: 1977)
        var film = MediaItem(id: "film", title: "El hombre araña", kind: .movie, productionYear: 2002)
        film.originalTitle = "Spider-Man"
        let edition = LibrarySearchQuery("spiderman (2002)")
        XCTAssertEqual(edition.ranked([old, film]).first?.id, film.id)
        XCTAssertNil(edition.refinementTitle(after: [film]))
        XCTAssertFalse(edition.matchesSpokenTitle(film))
    }

    func testYearInterpretationPreservesNumericTitlesAndMatchesKnownOriginalTitles() {
        let literal = MediaItem(id: "literal", title: "Blade Runner 2049", kind: .movie)
        let other = MediaItem(id: "other", title: "Blade Runner", kind: .movie, productionYear: 2049)
        XCTAssertEqual(LibrarySearchQuery("Blade Runner 2049").ranked([other, literal]).first?.id, literal.id)
        XCTAssertNil(LibrarySearchQuery("1917").titleWithoutYear)
        let timed = LibrarySearchQuery("Time (2021)")
        var title = MediaItem(id: "time", title: "Tiempo", kind: .series, productionYear: 2021)
        title.originalTitle = "Time"
        XCTAssertEqual(timed.titleWithoutYear, "Time")
        XCTAssertTrue(timed.matchesExplicitYear(title))
        XCTAssertEqual(LibrarySearchQuery("Time").ranked([other, title]).first?.id, title.id)
    }

    func testBroadEpisodeHitsDoNotCrowdOutMovieAndSeriesWordMatches() {
        let episode = MediaItem(id: "episode", title: "War", kind: .episode, parentTitle: "The Crown")
        let lesser = MediaItem(id: "lesser", title: "War Games", kind: .episode)
        let film = MediaItem(id: "film", title: "War Dogs", kind: .movie)
        let show = MediaItem(id: "series", title: "Star Wars", kind: .series)
        let other = MediaItem(id: "other", title: "Howard", kind: .movie)
        let sections = SearchSection.rankedSections(
            library: [episode, lesser, other, show, film], discovery: [], query: LibrarySearchQuery("war"), limit: 40)
        XCTAssertEqual(SearchSection.results(in: sections, scope: .topResults).map(\.id), ["film", "series", "episode", "other", "lesser"])
        XCTAssertEqual(SearchSection.results(in: sections, scope: .episodes).map(\.id), ["episode", "lesser"])
        let exactFilm = MediaItem(id: "exactFilm", title: "War Games", kind: .movie)
        let partialFilm = MediaItem(id: "partialFilm", title: "War Games Live", kind: .movie)
        XCTAssertEqual(LibrarySearchQuery("war games").ranked([lesser, partialFilm, exactFilm]).map(\.id),
                       ["exactFilm", "lesser", "partialFilm"])
    }

    func testSearchFoldingPreservesSymbolOnlyTitlesAndHandlesApostrophesAndAccents() {
        let ids = ["C#", "C++", "!!!", "Schindler’s List", "Amélie"]
        let items = ids.map { MediaItem(id: $0, title: $0, kind: .movie) }
        for (query, expected) in [("!!!", "!!!"), ("C++", "C++"), ("amelie", "Amélie"), ("schindlers list", "Schindler’s List")] {
            XCTAssertEqual(LibrarySearchQuery(query).ranked(items).first?.id, expected)
        }
    }
    func testNormalizedTrimsWhitespace() {
        XCTAssertEqual(SearchPolicy.normalized("  dune \n"), "dune")
        XCTAssertEqual(SearchPolicy.normalized("dune"), "dune")
    }

    func testShouldSearchOnlyForNonEmptyQuery() {
        XCTAssertFalse(SearchPolicy.shouldSearch(""))
        XCTAssertFalse(SearchPolicy.shouldSearch(SearchPolicy.normalized("   ")))
        XCTAssertTrue(SearchPolicy.shouldSearch("dune"))
    }

    func testIsCurrentIgnoresStaleResponses() {
        // Response for "dune" is still current when the live field reads "dune".
        XCTAssertTrue(SearchPolicy.isCurrent(requestedQuery: "dune", liveQuery: "dune"))
        // Whitespace-only differences don't make it stale.
        XCTAssertTrue(SearchPolicy.isCurrent(requestedQuery: "dune", liveQuery: " dune "))
        // The user kept typing: the in-flight "dune" result is now stale.
        XCTAssertFalse(SearchPolicy.isCurrent(requestedQuery: "dune", liveQuery: "dune 2"))
    }
}

final class SearchSectionTests: XCTestCase {
    private func item(_ id: String, _ kind: MediaItemKind) -> MediaItem {
        MediaItem(id: id, title: id, kind: kind)
    }

    func testSectionsGroupByKindInStableOrder() {
        let items = [
            item("e1", .episode),
            item("m1", .movie),
            item("s1", .series),
            item("m2", .movie)
        ]

        let sections = SearchSection.sections(from: items)

        XCTAssertEqual(sections.map(\.kind), [.movies, .tvShows, .episodes])
        XCTAssertEqual(sections[0].items.map(\.id), ["m1", "m2"])
        XCTAssertEqual(sections[1].items.map(\.id), ["s1"])
        XCTAssertEqual(sections[2].items.map(\.id), ["e1"])
    }

    func testSectionsDropEmptyGroupsAndCollectOther() {
        let items = [item("c1", .collection), item("m1", .movie)]

        let sections = SearchSection.sections(from: items)

        XCTAssertEqual(sections.map(\.kind), [.movies, .other])
        XCTAssertEqual(sections.last?.items.map(\.id), ["c1"])
    }

    func testEmptyInputYieldsNoSections() {
        XCTAssertTrue(SearchSection.sections(from: []).isEmpty)
    }

    // MARK: Localization invariants

    /// Resolves a resource in an explicit locale.
    ///
    /// `String(localized:locale:)` takes a `LocalizationValue`, not a
    /// `LocalizedStringResource`; for a resource you set `locale` on the resource
    /// itself and then resolve it.
    private func resolved(_ resource: LocalizedStringResource, in identifier: String) -> String {
        var localized = resource
        localized.locale = Locale(identifier: identifier)
        return String(localized: localized)
    }

    /// A section's identity must not be derived from its displayed title.
    ///
    /// If it were, switching language would change every section's SwiftUI
    /// identity, tearing down and rebuilding the results grid and dropping tvOS
    /// focus mid-browse. Resolving the title in a different locale must therefore
    /// leave `id` untouched.
    func testSectionIdentityIsIndependentOfDisplayedTitle() {
        let sections = SearchSection.sections(from: [item("m1", .movie), item("s1", .series)])

        let idsBefore = sections.map(\.id)
        let spanish = sections.map { resolved($0.title, in: "es") }
        let english = sections.map { resolved($0.title, in: "en") }
        let idsAfter = sections.map(\.id)

        XCTAssertEqual(idsBefore, idsAfter)
        XCTAssertEqual(idsBefore, [.movies, .tvShows])
        XCTAssertEqual(spanish.count, english.count)
    }

    /// Locks the English source copy for the Search slice. Translators work from
    /// these defaults, so a silent edit here is a silent change to every language.
    func testSectionTitlesCarryExpectedEnglishDefaults() {
        let titles = SearchSection.Kind.allCases.map { resolved($0.title, in: "en") }

        XCTAssertEqual(titles, ["Top Results", "Movies", "TV Shows", "Episodes", "Cast & Crew", "Music", "Other", "Not in Your Library"])
    }

    func testAvailabilityCueCarriesExpectedEnglishDefault() {
        var series = MediaItem(id: "s", title: "Show", kind: .series)
        series.availability = .partiallyAvailable

        let cue = SearchSection.availabilityCue(for: series)

        XCTAssertNotNil(cue)
        XCTAssertEqual(cue.map { resolved($0, in: "en") }, "More Seasons")
    }

    // MARK: - Not in Your Library (Seerr discovery) section

    private func discovery(
        _ tmdb: Int,
        _ kind: MediaItemKind,
        availability: MediaAvailabilityStatus = .unknown
    ) -> MediaItem {
        MediaItem(
            id: "seer:\(tmdb)",
            title: "T\(tmdb)",
            kind: kind,
            providerIDs: ["Tmdb": String(tmdb)],
            availability: availability
        )
    }

    func testNotInLibrarySectionCollectsRequestableTitles() {
        let results = [discovery(1, .movie), discovery(2, .series)]
        let section = SearchSection.notInLibrarySection(discoveryResults: results, libraryResults: [])
        XCTAssertEqual(section?.kind, .notInLibrary)
        XCTAssertEqual(section?.items.map(\.id), ["seer:1", "seer:2"], "Seerr relevance order is preserved")
    }

    func testNotInLibrarySectionExcludesTitlesAlreadyInLibrary() {
        let results = [
            discovery(1, .movie, availability: .available),
            discovery(2, .movie, availability: .partiallyAvailable),
            discovery(3, .movie, availability: .unknown),
            discovery(4, .series, availability: .pending)
        ]
        let section = SearchSection.notInLibrarySection(discoveryResults: results, libraryResults: [])
        // available / partiallyAvailable are in the library already and are dropped;
        // unknown (requestable) and pending (already requested) remain.
        XCTAssertEqual(section?.items.map(\.id), ["seer:3", "seer:4"])
    }

    func testNotInLibrarySectionDropsTitlesTheLibrarySearchAlreadyReturned() {
        let libraryMovie = MediaItem(id: "j1", title: "Dune", kind: .movie, providerIDs: ["Tmdb": "100"])
        let results = [discovery(100, .movie), discovery(200, .movie)]
        let section = SearchSection.notInLibrarySection(discoveryResults: results, libraryResults: [libraryMovie])
        XCTAssertEqual(section?.items.map(\.id), ["seer:200"], "A TMDB match with a library hit is de-duped out")
    }

    func testNotInLibrarySectionCapsToLimit() {
        let results = (1...5).map { discovery($0, .movie) }
        let section = SearchSection.notInLibrarySection(discoveryResults: results, libraryResults: [], limit: 2)
        XCTAssertEqual(section?.items.count, 2)
    }

    func testNotInLibrarySectionNilWhenNothingRequestableRemains() {
        let allOwned = [discovery(1, .movie, availability: .available)]
        XCTAssertNil(SearchSection.notInLibrarySection(discoveryResults: allOwned, libraryResults: []))
        XCTAssertNil(SearchSection.notInLibrarySection(discoveryResults: [], libraryResults: []))
    }

    func testPartialDiscoveryStateMergesOntoPlayableSeriesWithoutDuplicate() {
        let library = MediaItem(
            id: "plex:1",
            title: "The Bear",
            kind: .series,
            providerIDs: ["Tmdb": "136315"]
        )
        let discoveryResult = discovery(136315, .series, availability: .partiallyAvailable)

        let merged = SearchSection.mergingDiscoveryAvailability(
            into: [library],
            discoveryResults: [discoveryResult],
            requestableSeriesKeys: MediaItemIdentity.overlapKeys(for: discoveryResult)
        )

        XCTAssertEqual(merged.first?.id, "plex:1")
        XCTAssertEqual(merged.first?.availability, .partiallyAvailable)
        XCTAssertNotNil(SearchSection.availabilityCue(for: merged[0]))
        XCTAssertNil(
            SearchSection.notInLibrarySection(
                discoveryResults: [discoveryResult],
                libraryResults: merged
            )
        )
    }

    func testAvailabilityCueDoesNotApplyToMoviesOrOrdinaryLibrarySeries() {
        XCTAssertNil(SearchSection.availabilityCue(for: discovery(1, .movie, availability: .partiallyAvailable)))
        XCTAssertNil(SearchSection.availabilityCue(for: MediaItem(id: "s", title: "Show", kind: .series)))
    }
}

@MainActor
final class SearchViewModelTests: XCTestCase {
    func testGlobalSearchIncludesMusicWithoutSelectingAFilter() async throws {
        let first = MusicSearchStub(results: [.init(id: "film", title: "Aurora Borealis", kind: .movie, libraryID: "films")])
        let other = MusicSearchStub(results: [], accountID: "other")
        let accounts = [first, other].map {
            ResolvedAccount(account: Account(id: $0.accountID, from: $0.session), provider: $0)
        }
        let model = SearchViewModel(accounts: accounts, debounceMilliseconds: 0,
                                    disabledLibraryKeys: { ["acct-1:hidden"] },
                                    musicLibraries: { ["acct-1": ["hidden", "music"], "other": ["second"]] })
        model.query = "  Aurora  "
        await model.search()
        let sections = try XCTUnwrap(model.state.value)
        let top = try XCTUnwrap(sections.first)
        XCTAssertEqual(top.kind, .topResults)
        XCTAssertEqual(top.items.map(\.id), ["film"])
        XCTAssertEqual(top.resultGroups(columns: 5).map(\.id), [.music, .video])
        XCTAssertEqual(top.music.map(\.title), ["Aurora", "Runaway", "Infections", "Favorites"])
        XCTAssertEqual(top.music.compactMap(\.accountID), Array(repeating: "acct-1", count: 4))
        XCTAssertEqual(first.librariesSearched, ["music"])
        XCTAssertEqual(other.librariesSearched, ["second"])
        XCTAssertEqual(sections.first { $0.kind == .music }?.music, top.music)
        XCTAssertTrue(sections.first { $0.kind == .movies }?.music.isEmpty == true)
    }

    func testOnlyMusicResultsAndWithdrawnAccess() async throws {
        let source = MusicSearchStub(results: [])
        let account = ResolvedAccount(account: Account(id: source.accountID, from: source.session), provider: source)
        var libraries = [source.accountID: ["music"]]
        let model = SearchViewModel(accounts: [account], debounceMilliseconds: 0, musicLibraries: { libraries })
        model.query = "Aurora"
        await model.search()
        XCTAssertEqual(model.state.value?.first?.music.count, 4)
        libraries = [:]
        XCTAssertNil(model.state.value)
        await model.search()
        XCTAssertEqual(model.state, .empty)
        XCTAssertEqual(source.calls, 1)

        let denied = MusicSearchStub(results: [], error: .unauthorized)
        let rejected = SearchViewModel(accounts: [.init(account: account.account, provider: denied)], debounceMilliseconds: 0,
                                       musicLibraries: { ["acct-1": ["music"]] })
        rejected.query = "Aurora"
        await rejected.search()
        XCTAssertEqual(rejected.state, .failed(.unauthorized))

        let revoked = MusicSearchStub(results: [.init(id: "film", title: "Aurora", kind: .movie)])
        revoked.musicError = .accessRestricted
        let restricted = SearchViewModel(accounts: [.init(account: account.account, provider: revoked)], debounceMilliseconds: 0,
                                         musicLibraries: { ["acct-1": ["music"]] })
        restricted.query = "Aurora"
        await restricted.search()
        XCTAssertEqual(restricted.state, .failed(.accessRestricted))
    }

    func testMusicFailureIsNotAnEmptySearchAndDoesNotHideVideoMatches() async {
        for hasVideo in [false, true] {
            let source = MusicSearchStub(results: hasVideo ? [.init(id: "film", title: "Aurora", kind: .movie)] : [])
            source.musicError = .serverUnreachable
            let account = ResolvedAccount(account: Account(id: source.accountID, from: source.session), provider: source)
            let model = SearchViewModel(accounts: [account], debounceMilliseconds: 0, musicLibraries: { ["acct-1": ["music"]] })
            model.query = "Aurora"
            await model.search()
            if hasVideo { XCTAssertEqual(model.state.value?.first?.items.map(\.id), ["film"]) }
            else { XCTAssertEqual(model.state, .failed(.serverUnreachable)) }
        }
    }

    func testProgressUsesSharedRankingAndWaitsForOtherOwnersBeforeRecovery() async {
        for person in [false, true] {
            let fast = SearchStubProvider(results: [.init(id: "weak", title: "Ironman Triathlon", kind: .series)])
            let slow = SearchStubProvider(results: [], accountID: "slow")
            let release = AsyncStream<Void>.makeStream()
            defer { release.continuation.finish() }
            slow.onSearch = {
                for await _ in release.stream {}
                if person {
                    return [.init(id: "work", title: "Coast", kind: .movie,
                                  people: [.init(id: "cast", name: "Alex Ironman")])]
                }
                return [.init(id: "exact", title: "Ironman", kind: .movie)]
            }
            let model = makeVM(fast, slow)
            model.query = "ironman"
            let hint = MediaItem(id: "hint", title: "Iron Man", kind: .movie).taggingSource(fast.accountID)
            let partial = expectation(description: "Ranked results from first server")
            let task = Task {
                await model.search(knownTitles: [hint]) { sections in
                    XCTAssertEqual(sections.map(\.kind), [.topResults, .tvShows])
                    XCTAssertEqual(sections.first?.items.map(\.id), ["weak"])
                    partial.fulfill()
                }
            }
            await fulfillment(of: [partial], timeout: 5)
            release.continuation.finish()
            await task.value
            XCTAssertEqual([fast.callCount, slow.callCount], [1, 1])
            XCTAssertEqual(model.state.value?.first?.items.map(\.id), [person ? "work" : "exact", "weak"])
            XCTAssertEqual(model.state.value?.first?.people.map(\.person.id), person ? ["cast"] : [])
        }
    }

    func testOnlySuccessfulOwnersRetryAndDeniedCorrectionsCannotRejoinThroughTheIndex() async {
        let failed = SearchStubProvider(results: [], error: .serverUnreachable, accountID: "failed")
        let forbidden = StudioSearchStub(results: [], accountID: "forbidden")
        forbidden.beforeLookup = { throw AppError.accessRestricted }
        let revoked = SearchStubProvider(results: [], accountID: "revoked")
        revoked.onSearch = {
            if revoked.lastQuery == "halloween" { throw AppError.accessRestricted }
            return []
        }
        let healthy = SearchStubProvider(results: [], accountID: "healthy")
        healthy.onSearch = {
            healthy.lastQuery == "halloween" ? [.init(id: "film", title: "Halloween", kind: .movie)] : []
        }
        defer { revoked.onSearch = nil; healthy.onSearch = nil }
        let accounts = [failed, forbidden, revoked, healthy].map {
            ResolvedAccount(account: .init(id: $0.accountID, from: $0.session), provider: $0)
        }
        let model = SearchViewModel(accounts: accounts, debounceMilliseconds: 0, identitySources: { _ in
            accounts.map { MediaSourceRef(accountID: $0.account.id, itemID: "film", libraryID: "films", kind: .movie) }
        }, spellingCorrection: { _ in "halloween" }, disabledLibraryKeys: { ["forbidden:hidden"] })
        model.query = "hallwoeen"
        await model.search()
        XCTAssertTrue(model.hasSourceFailures)
        XCTAssertEqual([failed.callCount, forbidden.callCount, revoked.callCount, healthy.callCount], [1, 1, 2, 2])
        XCTAssertEqual(model.state.value?.first?.items.map(\.id), ["film"])
        XCTAssertEqual(model.state.value?.first?.items.first?.sources.map(\.accountID), ["healthy"])
    }

    func testDunePublishesOneCombinedRankingAcrossLibraries() async {
        let shows = SearchStubProvider(results: [.init(id: "show", title: "Dune: Prophecy", kind: .series)])
        let films = SearchStubProvider(results: [.init(id: "film", title: "Dune", kind: .movie)], accountID: "films")
        let model = makeVM(shows, films)
        model.query = "dune"
        let rankings = await rankedPages(during: model)
        XCTAssertEqual(rankings, [["film", "show"]])
        XCTAssertEqual([shows.callCount, films.callCount], [1, 1])
    }

    func testBroadSearchPrefersPlayableTitlesEvenWithoutAnExactLibraryHit() async {
        let examples: [(String, String, MediaItemKind)] = [
            ("dune", "Dune: Prophecy", .series),
            ("HALLOWEEN", "Halloween II", .movie),
            ("Alien", "Alien: Earth", .series),
            ("ironman", "Iron Man 2", .movie),
            ("cafe", "Café Society", .movie)
        ]
        for (query, title, kind) in examples {
            let library = SearchStubProvider(results: [.init(id: "playable", title: title, kind: kind)])
            let other = SearchStubProvider(results: [.init(id: "mention", title: "Making of \(query)", kind: .movie)],
                                           providerKind: .plex, accountID: "other")
            let model = makeVM(providers: [other, library], seerSearch: { term in
                [discoveryItem(1, term, .movie), discoveryItem(2, term, .series)]
            })
            model.query = query
            let pages = await rankedPages(during: model)
            XCTAssertEqual(pages, [["playable", "seer:1", "seer:2", "mention"]], query)
        }
    }

    func testProgressPublishesTheLocalLibraryWhileDiscoveryIsPending() async {
        let local = SearchStubProvider(results: [.init(id: "film", title: "Orbit", kind: .movie)], searchesOnDevice: true)
        let gate = AsyncStream<Void>.makeStream()
        let model = makeVM(providers: [local], seerSearch: { _ in
            for await _ in gate.stream {}
            return [discoveryItem(1, "Orbit Beyond", .movie)]
        })
        model.query = "Orbit"
        let published = expectation(description: "Indexed title did not wait for discovery")
        let task = Task {
            await model.search(knownTitles: []) { sections in
                XCTAssertEqual(sections.first?.items.map(\.id), ["film"])
                published.fulfill()
            }
        }
        await fulfillment(of: [published], timeout: 3)
        XCTAssertEqual(model.state, .loading)
        gate.continuation.finish()
        await task.value
        XCTAssertEqual(model.state.value?.first?.items.map(\.id), ["film", "seer:1"])
    }

    func testLocalStudioSearchSkipsNetworkDebounce() async {
        let provider = StudioSearchStub(results: [], searchesOnDevice: true)
        provider.onPage = { _, library, start in
            .init(items: [.init(id: "up", title: "Up", kind: .movie, libraryID: library)], startIndex: start, totalCount: 1)
        }
        let account = ResolvedAccount(account: .init(id: provider.accountID, from: provider.session), provider: provider)
        let model = SearchViewModel(accounts: [account], debounceMilliseconds: 60_000,
                                    disabledLibraryKeys: { ["\(provider.accountID):hidden"] })
        model.query = "Pixar"
        let finished = expectation(description: "Local title and studio results without waiting for network debounce")
        let search = Task {
            await model.search()
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 3)
        search.cancel()
        await search.value
        XCTAssertEqual(model.state.value?.first?.items.map(\.id), ["up"])
    }

    func testStudioOnlySearchPagesMoviesAcrossEnabledLibrariesWithoutTitleMatches() async throws {
        let providers = ["one", "two"].map { StudioSearchStub(results: [], accountID: $0) }
        let accounts = providers.map { ResolvedAccount(account: .init(id: $0.accountID, from: $0.session), provider: $0) }
        for provider in providers {
            provider.onPage = { studio, library, start in
                XCTAssertEqual(studio.id, "native-\(provider.accountID)")
                XCTAssertEqual(library, "films")
                let movie = MediaItem(id: "\(provider.accountID)-\(start)", title: start == 0 ? "Up" : "Coco",
                                      kind: .movie, providerIDs: ["Tmdb": start == 0 ? "14160" : "354912"], libraryID: library)
                return .init(items: [movie], startIndex: start, totalCount: 2)
            }
        }
        defer { for provider in providers { provider.onPage = nil } }
        let model = SearchViewModel(accounts: accounts, debounceMilliseconds: 0,
                                    disabledLibraryKeys: { ["one:hidden", "two:hidden"] })
        model.query = "Pixar"
        await model.search()
        let sections = try XCTUnwrap(model.state.value)
        XCTAssertEqual(sections.map(\.kind), [.topResults, .movies])
        for section in sections {
            XCTAssertEqual(section.items.map(\.title), ["Up", "Coco"])
            XCTAssertEqual(Set(section.items.first?.sources.map(\.accountID) ?? []), ["one", "two"])
        }
    }

    func testStudioPageCannotPublishAfterLibraryIsHidden() async throws {
        let provider = StudioSearchStub(results: [])
        var hidden = Set<String>()
        let account = ResolvedAccount(account: .init(id: provider.accountID, from: provider.session), provider: provider)
        let model = SearchViewModel(accounts: [account], debounceMilliseconds: 0, disabledLibraryKeys: { hidden })
        hidden.insert("\(provider.accountID):hidden")
        model.query = "Pixar"
        provider.onPage = { _, library, start in
            hidden.insert("\(provider.accountID):\(library)")
            return .init(items: [.init(id: "m", title: "Up", kind: .movie, libraryID: library)], startIndex: start, totalCount: 1)
        }
        defer { provider.onPage = nil }
        await model.search()
        XCTAssertNil(model.state.value)
    }

    func testStudioDenialDropsOnlyThatAccountAndNewSearchRestoresOrdinaryRankedMovies() async throws {
        let exact = MediaItem(id: "exact", title: "Pixar", kind: .movie, libraryID: "films")
        let provider = StudioSearchStub(results: [exact])
        provider.names = ["Pixar", "Pixar Animation Studios"]
        let account = ResolvedAccount(account: .init(id: provider.accountID, from: provider.session), provider: provider)
        let other = SearchStubProvider(results: [.init(id: "short", title: "Pixar Shorts", kind: .movie)], accountID: "other")
        let model = SearchViewModel(accounts: [account, .init(account: .init(id: other.accountID, from: other.session), provider: other)], debounceMilliseconds: 0,
                                    disabledLibraryKeys: { ["\(provider.accountID):hidden"] })
        model.query = "Pixar"
        provider.onPage = { studio, library, start in
            if studio.name != "Pixar" { throw AppError.unauthorized }
            return .init(items: [.init(id: "m", title: "Up", kind: .movie, libraryID: library)], startIndex: start, totalCount: 1)
        }
        await model.search()
        XCTAssertEqual(model.state.value?.first?.items.map(\.id), ["short"])
        provider.onPage = { studio, library, start in
            XCTAssertEqual(start, 0)
            let movie = MediaItem(id: studio.id, title: studio.name == "Pixar" ? "Up" : "Coco", kind: .movie, libraryID: library)
            return .init(items: [movie, exact], startIndex: start, totalCount: 2)
        }
        await model.search()
        let movies = try XCTUnwrap(model.state.value?.first?.items)
        XCTAssertEqual(movies.first?.id, "exact")
        XCTAssertEqual(movies.map(\.title).sorted(), ["Coco", "Pixar", "Pixar Shorts", "Up"])
    }

    func testOptionalStudioFailureDoesNotPreventTitleSpellingRecovery() async {
        let provider = StudioSearchStub(results: [])
        provider.beforeLookup = { throw AppError.invalidResponse }
        provider.onSearch = {
            provider.lastQuery == "halloween" ? [.init(id: "owned", title: "Halloween", kind: .movie, libraryID: "films")] : []
        }
        defer { provider.onSearch = nil }
        let account = ResolvedAccount(account: .init(id: provider.accountID, from: provider.session), provider: provider)
        let model = SearchViewModel(accounts: [account], debounceMilliseconds: 0, spellingCorrection: { _ in "halloween" },
                                    disabledLibraryKeys: { ["\(provider.accountID):hidden"] })
        model.query = "hallwoeen"
        await model.search()
        XCTAssertEqual(model.state.value?.first?.items.map(\.title), ["Halloween"])
    }

    func testDiscoveryAndStudioRunConcurrentlyAndPublishOnlyThePlayableMovie() async {
        let provider = StudioSearchStub(results: [])
        let release = AsyncStream<Void>.makeStream()
        let studio = expectation(description: "Studio lookup in flight")
        let discovery = expectation(description: "Discovery is not waiting for studio credits")
        provider.beforeLookup = {
            studio.fulfill()
            for await _ in release.stream {}
        }
        provider.onPage = { _, library, start in
            .init(items: [.init(id: "up", title: "Up", kind: .movie, providerIDs: ["Tmdb": "14160"], libraryID: library)],
                  startIndex: start, totalCount: 1)
        }
        let account = ResolvedAccount(account: .init(id: provider.accountID, from: provider.session), provider: provider)
        let model = SearchViewModel(accounts: [account], debounceMilliseconds: 0,
                                    disabledLibraryKeys: { ["\(provider.accountID):hidden"] },
                                    seerSearch: { _ in
                                        discovery.fulfill()
                                        return .init(items: [discoveryItem(14160, "Up", .movie)])
                                    })
        model.query = "Pixar"
        let search = Task { await rankedPages(during: model) }
        await fulfillment(of: [studio, discovery], timeout: 5)
        XCTAssertEqual(model.state, .loading)
        release.continuation.finish()
        let rankings = await search.value
        XCTAssertEqual(rankings, [["up"]])
        XCTAssertEqual(model.state.value?.map(\.kind), [.topResults, .movies])
    }

    func testPendingTitleAndStudioResultsAreDiscardedAfterViewerChange() async {
        let provider = StudioSearchStub(results: [])
        let account = ResolvedAccount(account: .init(id: provider.accountID, from: provider.session), provider: provider)
        let release = AsyncStream<Void>.makeStream()
        let waiting = expectation(description: "Studio lookup in flight")
        let titles = expectation(description: "Titles are fetched concurrently")
        provider.onSearch = {
            titles.fulfill()
            return [.init(id: "m", title: "Pixar Shorts", kind: .movie, libraryID: "films")]
        }
        provider.beforeLookup = {
            waiting.fulfill()
            for await _ in release.stream {}
        }
        var current = true
        let model = SearchViewModel(accounts: [account], debounceMilliseconds: 0,
                                    disabledLibraryKeys: { ["\(provider.accountID):hidden"] }, libraryIsCurrent: { current })
        model.query = "Pixar"
        let search = Task { await model.search() }
        await fulfillment(of: [titles, waiting], timeout: 5)
        current = false
        release.continuation.finish()
        await search.value
        current = true
        XCTAssertNil(model.state.value)
    }

    func testWeakHitsRecoverOnlyTheConfirmedSpacedTitleFromItsOwnEnabledLibrary() async {
        let owner = SearchStubProvider(results: [], providerKind: .plex, accountID: "owner")
        let peer = SearchStubProvider(results: [], accountID: "peer")
        let denied = SearchStubProvider(results: [], error: .unauthorized, accountID: "denied")
        let accounts = [owner, peer, denied].map { ResolvedAccount(account: .init(id: $0.accountID, from: $0.session), provider: $0) }
        let rows = accounts.map { IndexedSource(accountID: $0.account.id, itemID: "m", libraryID: "movies", kind: .movie,
                                                normalizedTitle: "iron man") }
        let store = IdentityIndexSnapshotStore(.init(byIdentity: [.external(source: "tmdb", value: "1726"): rows]))
        let movie = MediaItem(id: "film", title: "Iron Man", kind: .movie)
        let weak = MediaItem(id: "weak", title: "Ironman Triathlon", kind: .series)
        owner.onSearch = {
            owner.lastQuery == "iron man" ? [movie, .init(id: "wrong", title: "Iron Man 2", kind: .movie)] : [weak]
        }
        defer { owner.onSearch = nil }
        let outside = discoveryItem(9, "Japanese Ironman", .series)
        let model = SearchViewModel(accounts: accounts, debounceMilliseconds: 0, titleIndex: store,
                                    disabledLibraryKeys: { ["peer:movies"] },
                                    seerSearch: { term in XCTAssertEqual(term, "ironman"); return .init(items: [outside]) })
        model.query = "ironman"
        await model.search()
        XCTAssertEqual(model.state.value?.first?.items.map(\.id), [movie.id, weak.id, outside.id])
        XCTAssertEqual([owner.callCount, peer.callCount, denied.callCount], [2, 1, 1])
        owner.onSearch = { [movie] }
        await model.search()
        XCTAssertEqual(owner.callCount, 3, "A whole-title library hit needs no second lookup")
    }

    func testAmbiguousWordSplitsAreNotGuessedAndStaleIndexHitDoesNotTriggerAThirdLookup() async {
        let provider = SearchStubProvider(results: [])
        let account = ResolvedAccount(account: .init(id: provider.accountID, from: provider.session), provider: provider)
        for titles in [["night shift", "nights hift"], ["night shift"]] {
            let rows = titles.map { IndexedSource(accountID: account.account.id, itemID: $0, libraryID: "on", kind: .movie, normalizedTitle: $0) }
            let store = IdentityIndexSnapshotStore(.init(byIdentity: [.sameItemID("fixture"): rows]))
            let model = SearchViewModel(accounts: [account], debounceMilliseconds: 0, titleIndex: store,
                                        spellingCorrection: { _ in titles.count == 1 ? "nightshifts" : nil })
            let before = provider.callCount
            model.query = "nightshift"
            await model.search()
            if case .empty = model.state {} else { XCTFail("Unverified index rows are not results") }
            XCTAssertEqual(provider.callCount - before, titles.count == 1 ? 2 : 1)
        }
    }

    func testLibrarySpellingStaysWithinItsAccountAndRequiresAFreshWholeTitle() async {
        let owner = SearchStubProvider(results: [], accountID: "owner")
        let peer = SearchStubProvider(results: [], accountID: "peer")
        let denied = SearchStubProvider(results: [], error: .unauthorized, accountID: "denied")
        let accounts = [owner, peer, denied].map { ResolvedAccount(account: .init(id: $0.accountID, from: $0.session), provider: $0) }
        let source = IndexedSource(accountID: "owner", itemID: "known", libraryID: "on", kind: .movie, normalizedTitle: "beetlejuice")
        var hidden = source
        hidden.accountID = "peer"
        hidden.libraryID = "off"
        let store = IdentityIndexSnapshotStore(.init(byIdentity: [.external(source: "tmdb", value: "388"): [source, hidden]]))
        var alias = MediaItem(id: "translated", title: "Fantasma", kind: .movie, libraryID: "on")
        alias.originalTitle = "Beetlejuice"
        let confirmed = alias
        owner.onSearch = {
            guard owner.lastQuery == "beetlejuice" else { return [] }
            return [.init(id: "unrelated", title: "Bubble Boy", kind: .movie, libraryID: "on"),
                    .init(id: "sequel", title: "Beetlejuice Beetlejuice", kind: .movie, libraryID: "on"), confirmed]
        }
        defer { owner.onSearch = nil }
        let model = SearchViewModel(accounts: accounts, debounceMilliseconds: 0, titleIndex: store,
                                    spellingCorrection: { _ in nil }, disabledLibraryKeys: { ["peer:off"] },
                                    seerSearch: { term in XCTAssertEqual(term, "beatlejuice"); return .init() })
        model.query = "beatlejuice"
        await model.search()
        XCTAssertEqual(model.state.value?.first?.items.map(\.id), ["translated"])
        XCTAssertEqual(owner.callCount, 2)
        XCTAssertEqual(peer.callCount, 1)
        XCTAssertEqual(denied.callCount, 1)
    }

    func testAnyNativeResultSuppressesAllTypoLookupsEvenAcrossSources() async {
        let provider = SearchStubProvider(results: [])
        let account = ResolvedAccount(account: .init(id: provider.accountID, from: provider.session), provider: provider)
        let model = SearchViewModel(accounts: [account], debounceMilliseconds: 0,
                                    spellingCorrection: { _ in XCTFail("Literal results must win"); return "halloween" },
                                    seerSearch: { _ in .init(items: [discoveryItem(1, "Local Alias", .movie)]) })
        model.query = "hallwoeen"
        await model.search()
        XCTAssertEqual(model.state.value?.first?.items.map(\.title), ["Local Alias"])
        XCTAssertEqual(provider.callCount, 1)
    }

    func testLateCorrectionCannotReplaceANewerExactQuery() async {
        let waiting = expectation(description: "corrected search reached the provider")
        let release = AsyncStream<Void>.makeStream()
        let model = SearchViewModel(accounts: [], debounceMilliseconds: 0, spellingCorrection: { _ in "halloween" },
                                    seerSearch: { term in
            if term == "halloween" {
                waiting.fulfill()
                for await _ in release.stream {}
                return .init(items: [discoveryItem(1, "Halloween", .movie)])
            }
            return .init(items: term == "Time" ? [discoveryItem(2, "Time", .series)] : [])
        })
        model.query = "hallwoeen"
        let first = Task { await model.search() }
        await fulfillment(of: [waiting], timeout: 5)
        model.query = "Time"
        await model.search()
        release.continuation.finish()
        await first.value
        XCTAssertEqual(model.state.value?.first?.items.map(\.title), ["Time"])
    }

    func testTypoRecoveryCapsMixedResultsAndDoesNotShowCorrectedFranchiseOrMetadataMatches() async {
        let provider = SearchStubProvider(results: [])
        provider.onSearch = {
            provider.lastQuery == "halloween" ? [.init(id: "owned", title: "Halloween", kind: .movie, productionYear: 1978)] : []
        }
        defer { provider.onSearch = nil }
        let account = ResolvedAccount(account: .init(id: provider.accountID, from: provider.session), provider: provider)
        let model = SearchViewModel(accounts: [account], debounceMilliseconds: 0, spellingCorrection: { _ in "halloween" },
                                    seerSearch: { term in
            guard term == "halloween" else { return .init() }
            return .init(items: [discoveryItem(1, "Halloween Ends", .movie), discoveryItem(2, "Unrelated", .series)]
                + (3...8).map { discoveryItem($0, "Halloween", .movie) })
        })
        model.query = "hallwoeen"
        await model.search()
        XCTAssertEqual(model.state.value?.first?.items.map(\.id), ["owned", "seer:3", "seer:4"])
        XCTAssertEqual(model.state.value?.last?.items.map(\.id), ["seer:3", "seer:4"])
    }

    func testRateLimitedDiscoveryIsNotRetriedAfterAnEmptyLibraryResponse() async {
        let model = SearchViewModel(accounts: [], debounceMilliseconds: 0, spellingCorrection: { _ in "halloween" },
                                    seerSearch: { term in
            XCTAssertEqual(term, "hallwoeen")
            throw AppError.rateLimited(retryAfter: 20)
        })
        model.query = "hallwoeen"
        await model.search()
        if case .empty = model.state {} else { XCTFail("No authorized fallback was available") }
    }

    func testSearchJournalRetainsPartialProviderFailureWithoutChangingResults() async throws {
        let journal = SearchDiagnosticJournal()
        journal.start()
        let providers = [
            SearchStubProvider(results: [], error: .unauthorized, providerKind: .silo, accountID: "private-silo"),
            SearchStubProvider(results: makeItems(2), providerKind: .plex, accountID: "private-plex")
        ]
        let accounts = providers.map {
            ResolvedAccount(account: Account(id: $0.accountID, from: $0.session), provider: $0)
        }
        let model = SearchViewModel(
            accounts: accounts, debounceMilliseconds: 0,
            disabledLibraryKeys: { ["private-silo:private-library", "unrelated:library"] },
            searchDiagnostics: journal
        )
        model.query = "private-search-phrase"
        await model.search()
        guard case .loaded = model.state else { return XCTFail("Successful provider must still supply results") }
        let report = journal.export(scope: DiagnosticExportScope())
        let silo = try XCTUnwrap(report.entries.first { $0.facts.provider == .silo })
        let plex = try XCTUnwrap(report.entries.first { $0.facts.provider == .plex })
        XCTAssertEqual(silo.search, plex.search)
        XCTAssertEqual(silo.facts.outcome, .failed)
        XCTAssertEqual(silo.facts.reason, "unauthorized")
        XCTAssertEqual(silo.facts.disabledLibraryCount, 1)
        XCTAssertEqual(plex.facts.disabledLibraryCount, 0)
        XCTAssertEqual(plex.facts.outcome, .results)
        XCTAssertEqual(plex.facts.resultCount, 2)
        let text = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
        for secret in ["private", "Alice", "TOKEN", "host:8096"] {
            XCTAssertFalse(text.contains(secret), secret)
        }
    }

    func testSearchJournalDistinguishesEmptyFailureAndCancellation() async throws {
        for (error, expected): (AppError?, SearchDiagnosticJournal.Outcome) in [
            (nil, .empty), (.invalidResponse, .failed), (.cancelled, .cancelled)
        ] {
            let journal = SearchDiagnosticJournal()
            journal.start()
            let provider = SearchStubProvider(results: [], error: error, providerKind: .silo)
            let account = ResolvedAccount(account: Account(id: provider.accountID, from: provider.session), provider: provider)
            let model = SearchViewModel(accounts: [account], debounceMilliseconds: 0, searchDiagnostics: journal)
            model.query = "movie"
            await model.search()
            XCTAssertEqual(journal.export(scope: DiagnosticExportScope()).entries.first?.facts.outcome, expected)
        }
    }

    func testBlankSearchDoesNotCreateDiagnosticAttempt() async {
        let journal = SearchDiagnosticJournal()
        journal.start()
        let model = SearchViewModel(accounts: [], debounceMilliseconds: 0, searchDiagnostics: journal)
        model.query = " "
        await model.search()
        XCTAssertTrue(journal.export(scope: DiagnosticExportScope()).entries.isEmpty)
    }

    func testSearchDiagnosticsKeepCountsAndOutcomeWithoutQueryOrAccountContent() async throws {
        for error: AppError? in [nil, .serverUnreachable] {
            let diagnostics = PerformanceDiagnostics()
            diagnostics.start()
            let provider = SearchStubProvider(
                results: [.init(id: "private-item", title: "Private title", kind: .movie)],
                error: error, accountID: "private-account"
            )
            let account = ResolvedAccount(account: Account(id: provider.accountID, from: provider.session), provider: provider)
            let model = SearchViewModel(accounts: [account], debounceMilliseconds: 0, diagnostics: diagnostics)
            model.query = "private-search-phrase"
            await model.search()
            let snapshot = try XCTUnwrap(diagnostics.snapshot())
            let record = try XCTUnwrap((snapshot.recent + snapshot.slow).first { $0.operation == .search })
            XCTAssertEqual(record.outcome, error == nil ? .succeeded : .failed)
            XCTAssertEqual(record.metrics.items, error == nil ? 1 : 0)
            XCTAssertEqual(record.metrics.accounts, 1)
            let text = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
            for value in ["private", "Private", "Alice", "TOKEN", "host:8096"] {
                XCTAssertFalse(text.contains(value), value)
            }
        }
    }

    private func rankedPages(during model: SearchViewModel) async -> [[String]] {
        var pages: [[String]] = []
        var recording = true
        @MainActor func track(_ model: SearchViewModel) {
            withObservationTracking {
                if let top = model.state.value?.first { pages.append(top.items.map(\.id)) }
            } onChange: { [weak model] in
                // Observation fires before each write; capture the outgoing page without coalescing updates.
                MainActor.assumeIsolated { if recording, let model { track(model) } }
            }
        }
        track(model)
        await model.search()
        recording = false
        if let top = model.state.value?.first { pages.append(top.items.map(\.id)) }
        return pages
    }

    private func makeVM(_ providers: SearchStubProvider..., debounceMilliseconds: Int = 0) -> SearchViewModel {
        let accounts = providers.map { provider in
            ResolvedAccount(account: Account(id: provider.accountID, from: provider.session), provider: provider)
        }
        return SearchViewModel(accounts: accounts, debounceMilliseconds: debounceMilliseconds)
    }

    /// Builds a view model wired to a Seerr discovery search closure.
    private func makeVM(
        providers: [SearchStubProvider],
        seerSearch: @escaping @Sendable (String) async -> [MediaItem],
        seerRequestAvailability: @escaping @Sendable (MediaItem) async -> MediaRequestAvailability? = { _ in nil },
        debounceMilliseconds: Int = 0
    ) -> SearchViewModel {
        let accounts = providers.map { provider in
            ResolvedAccount(account: Account(id: provider.accountID, from: provider.session), provider: provider)
        }
        return SearchViewModel(
            accounts: accounts,
            debounceMilliseconds: debounceMilliseconds,
            seerSearch: { term in await .init(items: seerSearch(term)) },
            seerRequestAvailability: seerRequestAvailability
        )
    }

    func testBlankQueryResetsToIdleWithoutSearching() async {
        let provider = SearchStubProvider(results: makeItems(3))
        let vm = makeVM(provider)
        vm.query = "   "

        await vm.search()

        if case .idle = vm.state {} else { XCTFail("Expected idle, got \(vm.state)") }
        XCTAssertEqual(provider.callCount, 0)
    }

    func testSameQueryRefreshKeepsCurrentCardsUntilReplacementArrives() async {
        let provider = SearchStubProvider(results: makeItems(2))
        let vm = makeVM(provider)
        vm.query = "movie"
        await vm.search()
        guard case let .loaded(original) = vm.state else { return XCTFail("Expected initial results") }
        vm.query = " movie "
        defer { provider.onSearch = nil }
        provider.onSearch = {
            guard case let .loaded(current) = vm.state else {
                XCTFail("A background refresh must not tear down the result cards")
                return makeItems(3)
            }
            XCTAssertEqual(current, original)
            return makeItems(3)
        }

        await vm.search()

        guard case let .loaded(refreshed) = vm.state else { return XCTFail("Expected refreshed results") }
        XCTAssertEqual(refreshed[0].items.map(\.id), ["i0", "i1", "i2"])
        XCTAssertEqual(provider.callCount, 2)
    }

    func testRefreshWithdrawsDeniedResultsWhileAnotherAccountIsPending() async {
        let denied = SearchStubProvider(results: [.init(id: "private", title: "Dune", kind: .movie)])
        let other = SearchStubProvider(results: [], accountID: "other")
        let model = makeVM(denied, other)
        model.query = "dune"
        await model.search()
        XCTAssertEqual(model.state.value?.first?.items.map(\.id), ["private"])

        let release = AsyncStream<Void>.makeStream()
        other.onSearch = {
            for await _ in release.stream {}
            return [.init(id: "other", title: "Dune: Prophecy", kind: .series)]
        }
        denied.onSearch = { throw AppError.unauthorized }
        let withdrawn = expectation(description: "Previous results withdrawn before the new ranking is ready")
        withObservationTracking { _ = model.state } onChange: { withdrawn.fulfill() }
        let search = Task { await model.search() }
        await fulfillment(of: [withdrawn], timeout: 3)
        XCTAssertEqual(model.state, .loading)
        release.continuation.finish()
        await search.value
        XCTAssertEqual(model.state.value?.first?.items.map(\.id), ["other"])
    }

    func testChangedQueryStillReplacesOldCardsWithLoading() async {
        let provider = SearchStubProvider(results: makeItems(2))
        let vm = makeVM(provider)
        vm.query = "movie"
        await vm.search()
        vm.query = "another movie"
        defer { provider.onSearch = nil }
        provider.onSearch = {
            if case .loading = vm.state {} else { XCTFail("New queries must not show unrelated old cards") }
            return makeItems(1)
        }

        await vm.search()

        guard case let .loaded(refreshed) = vm.state else { return XCTFail("Expected new-query results") }
        XCTAssertEqual(refreshed[0].items.map(\.id), ["i0"])
    }

    func testSameQueryRefreshStillSurfacesEmptyAndFailedResults() async {
        for shouldFail in [false, true] {
            let provider = SearchStubProvider(results: makeItems(2))
            let vm = makeVM(provider)
            vm.query = "movie"
            await vm.search()
            defer { provider.onSearch = nil }
            provider.onSearch = {
                if case .loaded = vm.state {} else { XCTFail("Expected existing cards during refresh") }
                if shouldFail { throw AppError.serverUnreachable }
                return []
            }

            await vm.search()

            if shouldFail {
                if case .failed(.serverUnreachable) = vm.state {} else { XCTFail("Expected explicit refresh failure") }
            } else {
                if case .empty = vm.state {} else { XCTFail("Expected the empty refresh result") }
            }
        }
    }

    func testQueryLoadsSectionedResults() async {
        let provider = SearchStubProvider(results: [
            MediaItem(id: "m1", title: "Dune", kind: .movie),
            MediaItem(id: "s1", title: "Dune: Prophecy", kind: .series)
        ])
        let vm = makeVM(provider)
        vm.query = "dune"

        await vm.search()

        guard case let .loaded(sections) = vm.state else {
            return XCTFail("Expected loaded, got \(vm.state)")
        }

        XCTAssertEqual(sections.map(\.kind), [.topResults, .movies, .tvShows])
        XCTAssertEqual(provider.lastQuery, "dune")
    }

    func testCastAndCrewKeepsAccountRoutesAndNamesakesSeparateFromTitles() async throws {
        let director = MediaPerson(id: "12", name: "Alex Rivera", kind: "Director")
        let credits = [director, MediaPerson(id: "23", name: "Alex Rivera", kind: "Actor"),
                       MediaPerson(id: "31", name: "Alexis Jones", role: "Alex Rivera")]
        let provider = SearchStubProvider(results: [
            MediaItem(id: "movie", title: "Sleep Dealer", kind: .movie, people: credits),
            MediaItem(id: "series", title: "Other Work", kind: .series, people: [director])
        ], accountID: "library")
        let model = makeVM(provider)
        model.query = "alex riv"
        await model.search()
        let sections = try XCTUnwrap(model.state.value)
        let people = try XCTUnwrap(sections.first { $0.kind == .castAndCrew })
        XCTAssertTrue(people.items.isEmpty)
        XCTAssertEqual(people.people.map(\.person.id), ["12", "23"])
        XCTAssertEqual(people.people.map(\.accountID), ["library", "library"])
        XCTAssertEqual(sections.first?.people, people.people)
        XCTAssertEqual(SearchSection.results(in: sections, scope: .movies).map(\.id), ["movie"])
    }

    func testPersonOnlyDiscoveryIsLoadedWithoutSpellingRetry() async throws {
        let person = MediaPerson(id: "tmdb:person:17", name: "Charlotte Wells")
        let model = SearchViewModel(accounts: [], debounceMilliseconds: 0,
                                    spellingCorrection: { _ in XCTFail("Person matches are literal results"); return nil },
                                    seerSearch: { _ in .init(people: [person]) })
        model.query = "Charlotte"
        await model.search()
        let sections = try XCTUnwrap(model.state.value)
        XCTAssertEqual(sections.map(\.kind), [.topResults, .castAndCrew])
        XCTAssertEqual(sections[0].people.first?.person, person)
        XCTAssertNil(sections[0].people.first?.accountID)
    }

    func testDiscoveryOnlyPersonSearchPrefersKnownForBeforeCappingButPrefixStillRanksTitles() async throws {
        let credit = discoveryItem(1, "Volver", .movie, availability: .pending)
        let literal = discoveryItem(2, "Pedro Almodóvar", .movie)
        let person = MediaPerson(id: "tmdb:person:55", name: "Pedro Almodóvar")
        let model = SearchViewModel(accounts: [], limit: 1, debounceMilliseconds: 0, seerSearch: { term in
            .init(items: [literal, credit], people: [person],
                  knownForIDs: term == "pedro almodovar" ? [credit.id] : [])
        })
        model.query = "pedro almodovar"
        await model.search()
        XCTAssertEqual(model.state.value?.first?.items, [credit])
        model.query = "Pedro"
        await model.search()
        XCTAssertEqual(model.state.value?.first?.items, [literal])
    }

    func testLibraryDoesNotRepeatSearchWhenRequestedYearOrLiteralTitleAlreadyMatched() async {
        for (query, title, year) in [("Time (2021)", "Time", 2021), ("Blade Runner 2049", "Blade Runner 2049", 2017)] {
            let provider = SearchStubProvider(results: [.init(id: "target", title: title, kind: .movie, productionYear: year)])
            let model = makeVM(provider)
            model.query = query
            await model.search()
            XCTAssertEqual(model.state.value?.first?.items.first?.id, "target")
            XCTAssertEqual(provider.callCount, 1)
        }
    }

    func testNoResultsYieldsEmptyState() async {
        let provider = SearchStubProvider(results: [])
        let vm = makeVM(provider)
        vm.query = "zzz"

        await vm.search()

        if case .empty = vm.state {} else { XCTFail("Expected empty, got \(vm.state)") }
    }

    func testFailureSurfacesError() async {
        let provider = SearchStubProvider(results: [], error: .serverUnreachable)
        let vm = makeVM(provider)
        vm.query = "dune"

        await vm.search()

        if case .failed(.serverUnreachable) = vm.state {} else {
            XCTFail("Expected failed(.serverUnreachable), got \(vm.state)")
        }
    }

    func testMergesAndTagsResultsAcrossAccounts() async {
        let plex = SearchStubProvider(
            results: [MediaItem(id: "p1", title: "Dune", kind: .movie)],
            providerKind: .plex,
            accountID: "acct-plex"
        )
        let jellyfin = SearchStubProvider(
            results: [MediaItem(id: "j1", title: "Dune Part Two", kind: .movie)],
            providerKind: .jellyfin,
            accountID: "acct-jelly"
        )
        let vm = makeVM(plex, jellyfin)
        vm.query = "dune"

        await vm.search()

        guard case let .loaded(sections) = vm.state else {
            return XCTFail("Expected loaded, got \(vm.state)")
        }
        let movies = sections.first { $0.kind == .movies }
        XCTAssertEqual(movies?.items.map(\.id), ["p1", "j1"], "Round-robin interleave keeps account order")
        XCTAssertEqual(movies?.items.first?.sourceAccountID, "acct-plex")
        XCTAssertEqual(movies?.items.last?.sourceAccountID, "acct-jelly")
    }

    func testOneAccountDownStillReturnsTheOtherResults() async {
        let down = SearchStubProvider(results: [], error: .serverUnreachable, accountID: "acct-down")
        let up = SearchStubProvider(
            results: [MediaItem(id: "m1", title: "Dune", kind: .movie)],
            accountID: "acct-up"
        )
        let vm = makeVM(down, up)
        vm.query = "dune"

        await vm.search()

        guard case let .loaded(sections) = vm.state else {
            return XCTFail("Expected loaded despite one account failing, got \(vm.state)")
        }
        XCTAssertEqual(sections.first { $0.kind == .movies }?.items.map(\.id), ["m1"])
    }

    // MARK: - Seerr "Not in Your Library" section

    func testDiscoveryResultsAppendNotInLibrarySection() async {
        let provider = SearchStubProvider(results: [MediaItem(id: "m1", title: "Dune", kind: .movie)])
        let vm = makeVM(providers: [provider], seerSearch: { _ in
            [discoveryItem(1, "Foundation", .series)]
        })
        vm.query = "d"

        await vm.search()

        guard case let .loaded(sections) = vm.state else {
            return XCTFail("Expected loaded, got \(vm.state)")
        }
        XCTAssertEqual(sections.map(\.kind), [.topResults, .movies, .tvShows, .notInLibrary],
                       "Discovery hits form a trailing section after the library sections")
        XCTAssertEqual(sections.last?.items.map(\.id), ["seer:1"])
    }

    func testAvailableDiscoveryTitlesAreNotShownAsNotInLibrary() async {
        let provider = SearchStubProvider(results: [MediaItem(id: "m1", title: "Dune", kind: .movie)])
        let vm = makeVM(providers: [provider], seerSearch: { _ in
            [discoveryItem(1, "Owned", .movie, availability: .available),
             discoveryItem(2, "Wanted", .movie, availability: .unknown)]
        })
        vm.query = "d"

        await vm.search()

        guard case let .loaded(sections) = vm.state else {
            return XCTFail("Expected loaded, got \(vm.state)")
        }
        XCTAssertEqual(sections.last?.kind, .notInLibrary)
        XCTAssertEqual(sections.last?.items.map(\.id), ["seer:2"], "An already-available title isn't listed")
    }

    func testPartialDiscoveryTitleAnnotatesMatchingLibrarySeriesInPlace() async {
        let library = MediaItem(
            id: "library-show",
            title: "The Bear",
            kind: .series,
            providerIDs: ["Tmdb": "136315"]
        )
        let provider = SearchStubProvider(results: [library])
        let vm = makeVM(
            providers: [provider],
            seerSearch: { _ in
                [discoveryItem(136315, "The Bear", .series, availability: .partiallyAvailable)]
            },
            seerRequestAvailability: { _ in
                MediaRequestAvailability(
                    status: .partiallyAvailable,
                    seasons: [
                        MediaSeasonRequestState(number: 1, title: "Season 1", status: .available),
                        MediaSeasonRequestState(number: 2, title: "Season 2", status: .unknown)
                    ]
                )
            }
        )
        vm.query = "bear"

        await vm.search()

        guard case let .loaded(initialSections) = vm.state else {
            return XCTFail("Expected immediate loaded results, got \(vm.state)")
        }
        XCTAssertNil(initialSections[0].items[0].availability, "Cue enrichment must not block initial search publication")

        await vm.waitForAvailabilityCueEnrichment()

        guard case let .loaded(sections) = vm.state else {
            return XCTFail("Expected loaded, got \(vm.state)")
        }
        XCTAssertEqual(sections.map(\.kind), [.topResults, .tvShows])
        XCTAssertEqual(sections[0].items[0].id, "library-show")
        XCTAssertEqual(sections[0].items[0].availability, .partiallyAvailable)
    }

    func testPartialDiscoveryTitleDoesNotAnnotateWhenNoSeasonIsRequestable() async {
        let library = MediaItem(
            id: "library-show",
            title: "The Bear",
            kind: .series,
            providerIDs: ["Tmdb": "136315"]
        )
        let provider = SearchStubProvider(results: [library])
        let vm = makeVM(
            providers: [provider],
            seerSearch: { _ in
                [discoveryItem(136315, "The Bear", .series, availability: .partiallyAvailable)]
            },
            seerRequestAvailability: { _ in
                MediaRequestAvailability(
                    status: .partiallyAvailable,
                    seasons: [
                        MediaSeasonRequestState(number: 1, title: "Season 1", status: .partiallyAvailable)
                    ]
                )
            }
        )
        vm.query = "bear"

        await vm.search()
        await vm.waitForAvailabilityCueEnrichment()

        guard case let .loaded(sections) = vm.state else {
            return XCTFail("Expected loaded, got \(vm.state)")
        }
        XCTAssertNil(sections[0].items[0].availability)
    }

    func testSlowSeasonCueEnrichmentDoesNotDelayLibraryResults() async {
        let library = MediaItem(
            id: "library-show",
            title: "The Bear",
            kind: .series,
            providerIDs: ["Tmdb": "136315"]
        )
        let provider = SearchStubProvider(results: [library])
        let vm = makeVM(
            providers: [provider],
            seerSearch: { _ in
                [discoveryItem(136315, "The Bear", .series, availability: .partiallyAvailable)]
            },
            seerRequestAvailability: { _ in
                try? await Task.sleep(for: .seconds(10))
                return MediaRequestAvailability(status: .partiallyAvailable)
            }
        )
        vm.query = "bear"

        await vm.search()

        guard case let .loaded(sections) = vm.state else {
            return XCTFail("Library results must publish before cue enrichment, got \(vm.state)")
        }
        XCTAssertEqual(sections[0].items.map(\.id), ["library-show"])

        vm.query = ""
        await vm.search()
    }

    func testClearingDuringDiscoveryDiscardsBothLibraryAndLateDiscoveryHits() async {
        let release = AsyncStream<Void>.makeStream()
        let library = expectation(description: "Library search answered")
        let discovery = expectation(description: "Discovery search in flight")
        let provider = SearchStubProvider(results: [])
        provider.onSearch = {
            library.fulfill()
            return [.init(id: "owned", title: "Time", kind: .series)]
        }
        let model = makeVM(providers: [provider], seerSearch: { _ in
            discovery.fulfill()
            for await _ in release.stream { break }
            return [discoveryItem(8, "Time Bandits", .movie)]
        })
        model.query = "time"
        let search = Task { await model.search() }
        await fulfillment(of: [library, discovery], timeout: 3)
        XCTAssertEqual(model.state, .loading)
        model.query = ""
        await model.search()
        release.continuation.finish()
        await search.value
        XCTAssertEqual(model.state, .idle)
    }

    func testExactPersonSearchKeepsFilmographyAndRouteInAccountOrder() async throws {
        let person = MediaPerson(id: "500", name: "Tom Cruise", creditIdentity: "tmdb:person:500")
        let films = ["Top Gun: Maverick", "Edge of Tomorrow"].map {
            MediaItem(id: $0, title: $0, kind: .movie, people: [person])
        }
        let documentaries = [discoveryItem(2, "Tom Cruise", .movie),
                             discoveryItem(3, "Tom Cruise : la dernière légende d'Hollywood", .series)]
        let lateFilm = MediaItem(id: "late", title: "Collateral", kind: .movie, people: [person])
        let laterLibrary = AsyncStream<Void>.makeStream()
        let slow = SearchStubProvider(results: [], accountID: "slow")
        let fast = SearchStubProvider(results: [])
        let fastAnswered = expectation(description: "Second account answers before the first")
        fast.onSearch = { fastAnswered.fulfill(); return films }
        slow.onSearch = {
            for await _ in laterLibrary.stream { break }
            return [lateFilm]
        }
        let release = AsyncStream<Void>.makeStream()
        let model = makeVM(providers: [slow, fast], seerSearch: { _ in
            for await _ in release.stream { break }
            return documentaries
        })
        model.query = "Tom cruise"
        let search = Task { await model.search() }
        await fulfillment(of: [fastAnswered], timeout: 3)
        laterLibrary.continuation.finish()
        release.continuation.finish()
        await search.value
        let final = try XCTUnwrap(model.state.value)
        let filmography = [lateFilm.title] + films.map(\.title)
        XCTAssertEqual(final.first?.items.map(\.title), filmography)
        XCTAssertEqual(final.first?.people.first?.accountID, "slow")
        XCTAssertEqual(final.first?.people.map(\.person), [person])
        XCTAssertEqual(final.first?.people.first?.sources.nativeIDs, ["acct-1": ["500"], "slow": ["500"]])
        XCTAssertEqual(final.map(\.kind).firstIndex(of: .castAndCrew), 1)
        XCTAssertEqual(SearchSection.results(in: final, scope: .movies).map(\.title), filmography + [documentaries[0].title])
        XCTAssertEqual(SearchSection.results(in: final, scope: .tvShows).map(\.id), [documentaries[1].id])
    }

    func testPartialCueReconcilesOwnedSeasonsAcrossMergedServers() async {
        let plexItem = MediaItem(
            id: "plex-show",
            title: "The Bear",
            kind: .series,
            providerIDs: ["Tmdb": "136315"]
        )
        let jellyfinItem = MediaItem(
            id: "jelly-show",
            title: "The Bear",
            kind: .series,
            providerIDs: ["Tmdb": "136315"]
        )
        let plex = SearchStubProvider(
            results: [plexItem],
            providerKind: .plex,
            accountID: "plex",
            childrenByID: [
                "plex-show": [MediaItem(id: "p-s1", title: "Season 1", kind: .season, seasonNumber: 1)]
            ]
        )
        let jellyfin = SearchStubProvider(
            results: [jellyfinItem],
            providerKind: .jellyfin,
            accountID: "jellyfin",
            childrenByID: [
                "jelly-show": [MediaItem(id: "j-s2", title: "Season 2", kind: .season, seasonNumber: 2)]
            ]
        )
        let vm = makeVM(
            providers: [plex, jellyfin],
            seerSearch: { _ in
                [discoveryItem(136315, "The Bear", .series, availability: .partiallyAvailable)]
            },
            seerRequestAvailability: { _ in
                MediaRequestAvailability(
                    status: .partiallyAvailable,
                    seasons: [
                        MediaSeasonRequestState(number: 1, title: "Season 1", status: .available),
                        MediaSeasonRequestState(number: 2, title: "Season 2", status: .unknown)
                    ]
                )
            }
        )
        vm.query = "bear"

        await vm.search()
        await vm.waitForAvailabilityCueEnrichment()

        guard case let .loaded(sections) = vm.state else {
            return XCTFail("Expected loaded, got \(vm.state)")
        }
        XCTAssertEqual(sections[0].items.count, 1, "Cross-server copies remain merged")
        XCTAssertNil(sections[0].items[0].availability, "Season 2 is owned on Jellyfin, so no More Seasons cue")
    }

    func testLibraryDownButDiscoveryStillShows() async {
        let down = SearchStubProvider(results: [], error: .serverUnreachable)
        let vm = makeVM(providers: [down], seerSearch: { _ in
            [discoveryItem(9, "Severance", .series)]
        })
        vm.query = "sev"

        await vm.search()

        guard case let .loaded(sections) = vm.state else {
            return XCTFail("Expected loaded (discovery survives a library outage), got \(vm.state)")
        }
        XCTAssertEqual(sections.map(\.kind), [.topResults, .tvShows, .notInLibrary])
    }

    func testDiscoveryOnlyResultsLoadWithNoLibraryAccounts() async {
        let vm = SearchViewModel(accounts: [], debounceMilliseconds: 0, seerSearch: { _ in
            .init(items: [discoveryItem(5, "Andor", .series, availability: .pending)])
        })
        vm.query = "andor"

        await vm.search()

        guard case let .loaded(sections) = vm.state else {
            return XCTFail("Expected loaded, got \(vm.state)")
        }
        XCTAssertEqual(sections.map(\.kind), [.topResults, .tvShows, .notInLibrary])
    }
}

/// Minimal `MediaProvider` stub that only implements `search`.
private final class MusicSearchStub: SearchStubProvider, MusicSearchProvider, @unchecked Sendable {
    @MainActor var musicError: AppError?
    @MainActor private(set) var librariesSearched: [String]?
    @MainActor private(set) var calls = 0

    @MainActor func searchMusic(query: String, limit: Int, libraryIDs: [String]?) async throws -> MusicPage {
        librariesSearched = libraryIDs
        calls += 1
        if let musicError { throw musicError }
        guard query == "Aurora" else { throw AppError.invalidResponse }
        return MusicPage(artists: [.init(id: "1", name: "Aurora")], albums: [.init(id: "2", title: "Infections")],
                         tracks: [.init(id: "3", title: "Runaway")], playlists: [.init(id: "4", title: "Favorites")])
    }
    func musicLibraries() async throws -> [MediaLibrary] { [] }
    func musicItems(in containerID: String, kind: MusicItemKind, page: PageRequest) async throws -> MusicPage {
        XCTFail("Search must not scan the browse grid")
        throw AppError.invalidResponse
    }
    func audioPlaybackInfo(for trackID: String, queueContext: [String]?) async throws -> AudioPlaybackRequest { throw AppError.notFound }
}

private final class StudioSearchStub: SearchStubProvider, LibraryStudioProviding, @unchecked Sendable {
    @MainActor var names = ["Pixar"]
    @MainActor var beforeLookup: (@MainActor @Sendable () async throws -> Void)?
    @MainActor var onPage: ((LibraryStudio, String, Int) throws -> MediaPage)?
    func studioLibraries() async throws -> [MediaLibrary] {
        [.init(id: "films", title: "Films", kind: .mixedLibrary), .init(id: "hidden", title: "Hidden", kind: .movie),
         .init(id: "shows", title: "Shows", kind: .series)]
    }
    func movieStudios(matching query: String, in libraryID: String) async throws -> [LibraryStudio] {
        XCTAssertEqual(libraryID, "films")
        if let beforeLookup = await beforeLookup { try await beforeLookup() }
        return await names.map { .init(id: $0 == "Pixar" ? "native-\(accountID)" : $0, name: $0) }
    }
    func studioMovies(_ studio: LibraryStudio, in libraryID: String, page: PageRequest) async throws -> MediaPage {
        try await MainActor.run { try XCTUnwrap(onPage)(studio, libraryID, page.startIndex) }
    }
}

private class SearchStubProvider: MediaProvider, @unchecked Sendable {
    let kind: ProviderKind
    let searchesOnDevice: Bool
    let session: UserSession
    /// The app account id this stub stands in for; the test pins it as the
    /// `Account.id` so source-tagging assertions are deterministic.
    let accountID: String
    private let results: [MediaItem]
    private let error: AppError?
    private let childrenByID: [String: [MediaItem]]
    private(set) var callCount = 0
    private(set) var lastQuery: String?
    @MainActor var onSearch: (@MainActor @Sendable () async throws -> [MediaItem])?

    init(
        results: [MediaItem],
        error: AppError? = nil,
        providerKind: ProviderKind = .jellyfin,
        accountID: String = "acct-1",
        childrenByID: [String: [MediaItem]] = [:],
        searchesOnDevice: Bool = false
    ) {
        self.kind = providerKind
        self.searchesOnDevice = searchesOnDevice
        self.accountID = accountID
        self.results = results
        self.error = error
        self.childrenByID = childrenByID
        self.session = UserSession(
            server: MediaServer(id: "s-\(accountID)", name: "Home", baseURL: URL(string: "http://host:8096")!, provider: providerKind),
            userID: "u-\(accountID)", userName: "Alice", deviceID: "d-\(accountID)", accessToken: "TOKEN"
        )
    }

    func search(query: String, limit: Int) async throws -> [MediaItem] {
        callCount += 1
        lastQuery = query
        if let onSearch = await onSearch { return try await onSearch() }
        if let error { throw error }
        return results
    }

    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { childrenByID[itemID] ?? [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

private func makeItems(_ count: Int) -> [MediaItem] {
    (0..<count).map { MediaItem(id: "i\($0)", title: "Item \($0)", kind: .movie) }
}

/// A Seerr discovery `MediaItem` (synthetic `seer:<tmdb>` id + TMDB provider id +
/// an availability status), mirroring what `SeerMapper` produces. File-scope so it
/// stays nonisolated and is usable inside `@Sendable` search closures.
private func discoveryItem(_ tmdb: Int, _ title: String, _ kind: MediaItemKind, availability: MediaAvailabilityStatus = .unknown) -> MediaItem {
    MediaItem(id: "seer:\(tmdb)", title: title, kind: kind, providerIDs: ["Tmdb": String(tmdb)], availability: availability)
}

final class RecentSearchStoreTests: XCTestCase {
    private func makeDefaults() throws -> UserDefaults {
        let suite = "RecentSearchTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    private func history(_ defaults: UserDefaults, hidden: Set<String> = []) -> RecentSearchStore {
        RecentSearchStore(namespace: nil, audience: .init(
            accounts: [], hiddenLibraries: hidden, kids: false, offline: false,
            discover: true, server: nil, user: nil
        ), accounts: [], defaults: defaults)
    }

    func testRequestedTitleBecomesOnePlayableRecentEvenWhenLibraryYearIsMissing() throws {
        let defaults = try makeDefaults()
        let store = history(defaults)
        let request = MediaItem(id: "seer:movie:42", title: "Queen at Sea", kind: .movie, productionYear: 2026,
                                providerIDs: ["Tmdb": "42"], availability: .pending, locallyValidatedPlayableSource: false)
        let movie = MediaItem(id: "831", title: request.title, kind: .movie,
                              providerIDs: ["TMDB": "42", "Imdb": "tt42"], sourceAccountID: "emby")
        let other = history(defaults, hidden: ["emby:family"])
        try other.record(.item(request))
        try store.record(.item(request))
        try store.record(.item(.init(id: "another", title: "Another", kind: .series)))
        try store.record(.item(movie))
        let reopened = try history(defaults).results()
        XCTAssertEqual(reopened.map(\.id), ["item:account:emby:831", "item:another"])
        guard case let .item(first) = reopened.first else { return XCTFail("Missing playable title") }
        XCTAssertTrue(first.hasPlayableLibraryTarget())
        XCTAssertNil(first.availability)
        XCTAssertEqual(try other.results().map(\.id), ["item:seer:movie:42"])
    }

    func testPreviouslySavedDuplicateKeepsLibraryRouteAtMostRecentPosition() throws {
        let defaults = try makeDefaults()
        let store = history(defaults)
        let request = MediaItem(id: "seer:series:7", title: "Time", kind: .series, providerIDs: ["Tmdb": "7"],
                                availability: .processing, locallyValidatedPlayableSource: false)
        let show = MediaItem(id: "show", title: "Time", kind: .series, providerIDs: ["Tmdb": "7"], sourceAccountID: "plex")
        let key = "com.plozz.search.recentSelections"
        func saved(_ item: MediaItem) throws -> [Any] {
            store.clear()
            try store.record(.item(item))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(defaults.data(forKey: key))) as? [Any])
        }
        // Recreate the old on-disk order without going through the new duplicate check.
        let rows = try saved(request) + saved(.init(id: "other", title: "Other", kind: .movie)) + saved(show)
        defaults.set(try JSONSerialization.data(withJSONObject: rows), forKey: key)
        XCTAssertEqual(try store.results().map(\.id), ["item:account:plex:show", "item:other"])
    }

    func testRecentsKeepNamesakesKindsAndContradictoryCatalogIDsSeparate() throws {
        let store = history(try makeDefaults())
        let request = MediaItem(id: "catalog", title: "Time", kind: .movie, providerIDs: ["Tmdb": "7", "Imdb": "tt1"],
                                availability: .pending, locallyValidatedPlayableSource: false)
        for item in [request,
                     MediaItem(id: "series", title: "Time", kind: .series, providerIDs: ["Tmdb": "7"]),
                     MediaItem(id: "remake", title: "Time", kind: .movie, providerIDs: ["Tmdb": "7", "Imdb": "tt2"]),
                     MediaItem(id: "unknown", title: "Time", kind: .movie)] {
            try store.record(.item(item))
        }
        XCTAssertEqual(try store.results().map(\.id), ["item:unknown", "item:remake", "item:series", "item:catalog"])
    }
}

final class SearchDeduplicatorTests: XCTestCase {
    private func movie(
        _ id: String,
        title: String,
        year: Int? = nil,
        account: String,
        providerIDs: [String: String] = [:]
    ) -> MediaItem {
        MediaItem(
            id: id,
            title: title,
            kind: .movie,
            productionYear: year,
            providerIDs: providerIDs,
            sourceAccountID: account
        )
    }

    private func series(
        _ id: String,
        title: String,
        year: Int? = nil,
        account: String,
        providerIDs: [String: String] = [:]
    ) -> MediaItem {
        MediaItem(
            id: id,
            title: title,
            kind: .series,
            productionYear: year,
            providerIDs: providerIDs,
            sourceAccountID: account
        )
    }

    func testCollapsesSameTitleAcrossServersIntoOneCard() {
        // The exact same movie on a Plex account and a Jellyfin account.
        let plex = movie("p1", title: "Dune", year: 2021, account: "acct-plex")
        let jellyfin = movie("j1", title: "Dune", year: 2021, account: "acct-jelly")

        let merged = SearchDeduplicator.deduplicate([plex, jellyfin])

        XCTAssertEqual(merged.count, 1, "Same title/year/kind on two servers must show once")
        let card = merged[0]
        XCTAssertEqual(card.id, "p1", "First occurrence stays primary")
        XCTAssertEqual(card.sourceAccountID, "acct-plex")
        XCTAssertEqual(card.additionalSourceAccountIDs, ["acct-jelly"], "Alternate server retained for playback")
        XCTAssertEqual(card.allSourceAccountIDs, ["acct-plex", "acct-jelly"])
    }

    func testDoesNotMergeDifferentYears() {
        let original = movie("a", title: "Dune", year: 1984, account: "acct-1")
        let remake = movie("b", title: "Dune", year: 2021, account: "acct-2")

        let merged = SearchDeduplicator.deduplicate([original, remake])

        XCTAssertEqual(merged.map(\.id), ["a", "b"], "A reboot with a different year is a different title")
    }

    func testDoesNotMergeSameTitleWhenYearIsNilAndNoExternalIDs() {
        // Series with the same name and no external IDs must never be collapsed —
        // without an external ID there is no safe way to know they're the same show.
        let anime = series("anime", title: "One Piece", account: "acct-jellyfin")
        let liveAction = series("live", title: "One Piece", account: "acct-plex")

        let merged = SearchDeduplicator.deduplicate([anime, liveAction])

        XCTAssertEqual(merged.map(\.id), ["anime", "live"],
                       "Series without external IDs must never be collapsed by title identity")
    }

    func testDoesNotMergeSeriesWithSameYearButDifferentExternalIDs() {
        // The One Piece scenario: bad metadata gives the live action year=1999
        // (matching the anime's real start year). Both are series — title identity
        // must not be emitted for series at all, so different TMDb IDs keep them apart.
        let liveAction = series("live", title: "One Piece", year: 1999, account: "acct-plex",
                                providerIDs: ["Tmdb": "392768"])  // bad year
        let anime = series("anime", title: "One Piece", year: 1999, account: "acct-jf",
                           providerIDs: ["Tmdb": "37854"])

        let merged = SearchDeduplicator.deduplicate([liveAction, anime])

        XCTAssertEqual(merged.map(\.id), ["live", "anime"],
                       "Series with different external IDs must never be merged even when title+year match")
    }

    func testMergesSeriesWithSameExternalIDAcrossServers() {
        // The same show on Plex and Jellyfin — different internal IDs but shared TMDb.
        let plex = series("p1", title: "One Piece", year: 1999, account: "acct-plex",
                          providerIDs: ["Tmdb": "37854"])
        let jellyfin = series("j1", title: "One Piece", year: 1999, account: "acct-jf",
                              providerIDs: ["Tmdb": "37854"])

        let merged = SearchDeduplicator.deduplicate([plex, jellyfin])

        XCTAssertEqual(merged.count, 1, "Same show on two servers (matched by TMDb) must collapse to one card")
        XCTAssertEqual(merged[0].additionalSourceAccountIDs, ["acct-jf"])
    }

    func testMergesOnSharedExternalIDDespiteTitleDifferences() {
        // Different display titles / years but the same IMDb id ⇒ same film.
        let plex = movie("p1", title: "Spider-Man", account: "acct-plex", providerIDs: ["Imdb": "tt0145487"])
        let jellyfin = movie(
            "j1",
            title: "Spider Man",
            year: 2002,
            account: "acct-jelly",
            providerIDs: ["Imdb": "tt0145487", "Tmdb": "557"]
        )

        let merged = SearchDeduplicator.deduplicate([plex, jellyfin])

        XCTAssertEqual(merged.count, 1)
        let card = merged[0]
        XCTAssertEqual(card.id, "p1")
        XCTAssertEqual(card.additionalSourceAccountIDs, ["acct-jelly"])
        XCTAssertEqual(card.providerIDs["Imdb"], "tt0145487")
        XCTAssertEqual(card.providerIDs["Tmdb"], "557", "External ids are unioned across sources")
    }

    func testTransitiveMergeAcrossThreeServers() {
        // a↔b share an IMDb id ⇒ merged. c shares the same IMDb id too ⇒ all three collapse.
        // (Under the new rules, title identity is suppressed when external IDs are present,
        // so the bridge must come from a shared external ID, not title+year.)
        let a = movie("a", title: "The Matrix", account: "acct-a", providerIDs: ["Imdb": "tt0133093"])
        let b = movie("b", title: "The Matrix", year: 1999, account: "acct-b", providerIDs: ["Imdb": "tt0133093"])
        let c = movie("c", title: "the  matrix", year: 1999, account: "acct-c", providerIDs: ["Imdb": "tt0133093"])

        let merged = SearchDeduplicator.deduplicate([a, b, c])

        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].id, "a")
        XCTAssertEqual(merged[0].additionalSourceAccountIDs, ["acct-b", "acct-c"])
    }


    func testNormalizationIgnoresPunctuationDiacriticsAndCase() {
        let plex = movie("p1", title: "Amélie", year: 2001, account: "acct-plex")
        let jellyfin = movie("j1", title: "amelie", year: 2001, account: "acct-jelly")

        let merged = SearchDeduplicator.deduplicate([plex, jellyfin])

        XCTAssertEqual(merged.count, 1, "Accents and case must not split a duplicate")
    }

    func testPreservesOrderAndLeavesUniqueItemsUntouched() {
        let items = [
            movie("m1", title: "Dune", year: 2021, account: "acct-plex"),
            movie("m2", title: "Arrival", year: 2016, account: "acct-plex"),
            movie("m3", title: "Dune", year: 2021, account: "acct-jelly")
        ]

        let merged = SearchDeduplicator.deduplicate(items)

        XCTAssertEqual(merged.map(\.id), ["m1", "m2"], "Relevance order preserved, duplicate folded into primary")
        XCTAssertEqual(merged[0].additionalSourceAccountIDs, ["acct-jelly"])
        XCTAssertTrue(merged[1].additionalSourceAccountIDs.isEmpty, "Unique item is unchanged")
    }
}

@MainActor
final class SearchViewModelDedupTests: XCTestCase {
    func testSameMovieOnTwoServersShowsSingleCard() async {
        let shared = MediaItem(id: "shared", title: "Blade Runner 2049", kind: .movie, productionYear: 2017)
        let plex = SearchStubProvider(results: [shared], providerKind: .plex, accountID: "acct-plex")
        let jellyfin = SearchStubProvider(results: [shared], providerKind: .jellyfin, accountID: "acct-jelly")
        let accounts = [plex, jellyfin].map {
            ResolvedAccount(account: Account(id: $0.accountID, from: $0.session), provider: $0)
        }
        let vm = SearchViewModel(accounts: accounts, debounceMilliseconds: 0)
        vm.query = "blade"

        await vm.search()

        guard case let .loaded(sections) = vm.state else {
            return XCTFail("Expected loaded, got \(vm.state)")
        }
        let movies = sections.first { $0.kind == .movies }
        XCTAssertEqual(movies?.items.count, 1, "Duplicate across providers collapses to one card")
        XCTAssertEqual(movies?.items.first?.allSourceAccountIDs, ["acct-plex", "acct-jelly"])
    }

    func testSeriesWithSharedExternalIDShowsOneCardAndTwoSources() async {
        // The SAME series hosted on both a Plex and a Jellyfin server: it shares a
        // strong external id (Tmdb 37854 — the One Piece anime) AND the same debut
        // year, because two copies of one show report the same production year.
        // That pair must collapse to one card carrying both sources for the server
        // picker. (A large production-year gap here — e.g. the 1999 anime vs the
        // 2023 live-action sharing one mis-scraped id — is a *different* scenario
        // the merge split-guard deliberately keeps as two cards; see
        // CrossServerMergeEdgeTests. Keep both years equal so this test exercises
        // the genuine same-show twin, not that false-merge case.)
        let plexSeries = MediaItem(
            id: "plex-one-piece",
            title: "One Piece",
            kind: .series,
            productionYear: 1999,
            providerIDs: ["Tmdb": "37854"]
        )
        let jellySeries = MediaItem(
            id: "jelly-one-piece",
            title: "One Piece",
            kind: .series,
            productionYear: 1999,
            providerIDs: ["Tmdb": "37854"]
        )
        let plex = SearchStubProvider(results: [plexSeries], providerKind: .plex, accountID: "acct-plex")
        let jellyfin = SearchStubProvider(results: [jellySeries], providerKind: .jellyfin, accountID: "acct-jelly")
        let accounts = [plex, jellyfin].map {
            ResolvedAccount(account: Account(id: $0.accountID, from: $0.session), provider: $0)
        }
        let vm = SearchViewModel(accounts: accounts, debounceMilliseconds: 0)
        vm.query = "one piece"

        await vm.search()

        guard case let .loaded(sections) = vm.state else {
            return XCTFail("Expected loaded, got \(vm.state)")
        }
        let shows = sections.first { $0.kind == .tvShows }
        XCTAssertEqual(shows?.items.count, 1)
        XCTAssertEqual(shows?.items.first?.sources.count, 2, "Merged hit keeps both sources for the server picker")
        XCTAssertEqual(shows?.items.first?.allSourceAccountIDs, ["acct-plex", "acct-jelly"])
    }
}
