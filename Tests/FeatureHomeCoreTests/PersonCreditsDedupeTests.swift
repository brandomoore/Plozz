import CoreModels
import MetadataKit
import XCTest
@testable import FeatureHomeCore

@MainActor
final class PersonCreditsDedupeTests: XCTestCase {
    private func movie(
        _ id: String,
        _ title: String,
        year: Int?,
        poster: String? = nil
    ) -> MediaItem {
        var item = MediaItem(id: id, title: title, kind: .movie)
        item.productionYear = year
        item.posterURL = poster.flatMap(URL.init(string:))
        return item
    }

    func testCollapsesTheSameTitleReturnedTwiceByOneServer() {
        // The reported case: one server, one film, two library entries.
        let collapsed = PersonDetailViewModel.collapsingDuplicates([
            movie("a", "Deadpool", year: 2016),
            movie("b", "Deadpool 2", year: 2018),
            movie("c", "Deadpool", year: 2016),
            movie("d", "Deadpool 2", year: 2018)
        ])
        XCTAssertEqual(collapsed.map(\.title), ["Deadpool", "Deadpool 2"])
    }

    func testKeepsTheFirstCopySoServerOrderingSurvives() {
        // Which duplicate arrives first is the server's ranking, and the row is
        // ordered from it — so the winner must be the earlier entry.
        let collapsed = PersonDetailViewModel.collapsingDuplicates([
            movie("first", "Free Guy", year: 2021),
            movie("second", "Free Guy", year: 2021)
        ])
        XCTAssertEqual(collapsed.map(\.id), ["first"])
    }

    func testTakesALaterCopysArtworkWhenTheWinnerHasNone() {
        // Which copy came first is arbitrary; a poster is not. A row of grey
        // title tiles is worse than either duplicate.
        let collapsed = PersonDetailViewModel.collapsingDuplicates([
            movie("a", "IF", year: 2024, poster: nil),
            movie("b", "IF", year: 2024, poster: "https://img.example/if.jpg")
        ])
        XCTAssertEqual(collapsed.count, 1)
        XCTAssertEqual(collapsed[0].id, "a")
        XCTAssertEqual(collapsed[0].posterURL?.absoluteString, "https://img.example/if.jpg")
    }

    func testDoesNotMergeSameTitleDifferentYear() {
        // Two genuinely different works that share a name must both survive —
        // the same reason the key carries a year at all.
        let collapsed = PersonDetailViewModel.collapsingDuplicates([
            movie("a", "Dune", year: 1984),
            movie("b", "Dune", year: 2021)
        ])
        XCTAssertEqual(collapsed.count, 2)
    }

    func testNeverMergesEntriesWithNoYear() {
        // Without a year there is no evidence of sameness, and collapsing would
        // silently drop something the viewer owns. Deliberately kept apart.
        let collapsed = PersonDetailViewModel.collapsingDuplicates([
            movie("a", "Untitled Project", year: nil),
            movie("b", "Untitled Project", year: nil)
        ])
        XCTAssertEqual(collapsed.count, 2)
    }

    func testDoesNotMergeAcrossKinds() {
        // TMDb and TheTVDB reuse one id space across films and series, and a
        // remake can share a name with a show — kind has to stay part of the key.
        var series = MediaItem(id: "s", title: "Fargo", kind: .series)
        series.productionYear = 1996
        let collapsed = PersonDetailViewModel.collapsingDuplicates([
            movie("m", "Fargo", year: 1996),
            series
        ])
        XCTAssertEqual(collapsed.count, 2)
    }

    func testLocalizedCreditKeepsTheRankAndRoutesToTheOwnedSeries() throws {
        let native = MediaItem(id: "library-series", title: "女士的法則", kind: .series,
                               providerIDs: ["Tmdb": "201628"], sourceAccountID: "server")
        var catalog = MediaItem(id: "tmdb:tv:201628", title: "Lady of Law",
                                originalTitle: "女士的法則", kind: .series, providerIDs: ["Tmdb": "201628"])
        catalog.availability = .unknown
        let homonym = MediaItem(id: "other", title: "Lady of Law", kind: .series,
                                providerIDs: ["Tmdb": "2"])
        let film = MediaItem(id: "movie", title: "Lady of Law", kind: .movie,
                             providerIDs: ["Tmdb": "201628"])
        let ranked = PersonDetailViewModel.rankedCredits(
            owned: [homonym, film, native],
            external: [PersonCredit(item: catalog, preferredTitle: "Lady of Law")]
        )
        XCTAssertEqual(ranked.map(\.id), ["library-series", "other", "movie"])
        let series = try XCTUnwrap(ranked.first)
        XCTAssertEqual(series.title, "Lady of Law")
        XCTAssertEqual(series.sourceAccountID, "server")
        XCTAssertNil(series.availability)
    }

    func testTranslationDoesNotOverrideACuratedNameOrBorrowOwnershipOnAWeakMatch() {
        let catalog = MediaItem(id: "tmdb:tv:1399", title: "Game of Thrones",
                                originalTitle: "Game of Thrones", kind: .series, providerIDs: ["Tmdb": "1399"])
        let translated = PersonCredit(item: catalog, preferredTitle: "Juego de tronos")
        var owned = catalog
        owned.title = "My curated name"
        XCTAssertEqual(PersonDetailViewModel.rankedCredits(owned: [owned], external: [translated]).first?.title,
                       "My curated name")
        let weak = MediaItem(id: "local", title: "Game of Thrones", kind: .series)
        let result = PersonDetailViewModel.rankedCredits(owned: [weak], external: [translated])
        XCTAssertEqual(result.map(\.id), ["local"])
        XCTAssertEqual(result.first?.title, "Game of Thrones")
    }

    func testLanguageChangePublishesNewTitleEvenWhenRankAndIdentityDoNotChange() async {
        let model = PersonDetailViewModel(person: MediaPerson(id: "actor", name: "Peter Dinklage"),
                                          provider: nil, creditsProviders: [TranslatedCredits()])
        await model.load()
        let ids = model.libraryCredits.map(\.id)
        XCTAssertEqual(model.libraryCredits.map(\.title), ["Game of Thrones"])
        await model.updateMetadataLanguage("es_ES")
        XCTAssertEqual(model.libraryCredits.map(\.id), ids)
        XCTAssertEqual(model.libraryCredits.map(\.title), ["Juego de tronos"])
    }

    func testSearchPageUsesSelectedIDAndOnlyThatPersonsDiscoveryCredits() async {
        let model = PersonDetailViewModel(
            person: MediaPerson(id: "tmdb:person:224290", name: "Brian Cox"),
            owningSource: nil, otherSources: [],
            searchSources: .init(nativeIDs: [:], tmdbID: 224290, knownFor: [
                MediaItem(id: "seer:series:32374", title: "Wonders of the Solar System", kind: .series)
            ]),
            creditsProviders: [IdentifiedCredits(), TranslatedCredits { XCTFail("Do not query a namesake by name") }]
        )
        await model.load()
        XCTAssertEqual(model.libraryCredits.map(\.title), ["Wonders of the Universe", "Wonders of the Solar System"])
    }

    func testReappearingPersonPageResumesCancelledCreditsInTheSelectedLanguage() async {
        let (requests, started) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { started.finish() }
        let source = TranslatedCredits {
            started.yield(())
            for await _ in gate {}
        }

        let model = PersonDetailViewModel(person: MediaPerson(id: "actor", name: "Peter Dinklage"),
                                          provider: nil, creditsProviders: [source])
        await model.updateMetadataLanguage("es")
        let first = Task { await model.load() }
        var iterator = requests.makeAsyncIterator()
        _ = await iterator.next()
        first.cancel()
        release.finish()
        await first.value

        await model.load()
        XCTAssertTrue(model.creditsAreFinal)
        XCTAssertEqual(model.libraryCredits.map(\.title), ["Juego de tronos"])
    }
}

private struct IdentifiedCredits: IdentifiedPersonCreditsProviding {
    let attribution: String? = nil
    func credits(for name: String, limit: Int) async -> [MediaItem] {
        XCTFail("Do not resolve the most popular person by name")
        return []
    }
    func localizedCredits(tmdbPersonID: Int, limit: Int, language: String) async -> [PersonCredit] {
        XCTAssertEqual(tmdbPersonID, 224290)
        return [.init(item: MediaItem(id: "tmdb:tv:37783", title: "Wonders of the Universe", kind: .series))]
    }
}

private struct TranslatedCredits: PersonCreditsProviding {
    let attribution: String? = nil
    var beforeLookup: @Sendable () async -> Void = {}
    func credits(for name: String, limit: Int) async -> [MediaItem] {
        [MediaItem(id: "tmdb:tv:1399", title: "Game of Thrones", kind: .series, providerIDs: ["Tmdb": "1399"])]
    }
    func localizedCredits(for name: String, limit: Int, language: String) async -> [PersonCredit] {
        await beforeLookup()
        return await credits(for: name, limit: limit).map {
            PersonCredit(item: $0, preferredTitle: LanguageMatch.matches(language, "es") ? "Juego de tronos" : $0.title)
        }
    }
}
