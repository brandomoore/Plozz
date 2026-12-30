import CoreModels
import XCTest
@testable import MetadataKit

final class RelatedTitleMatcherTests: XCTestCase {

    private func related(
        _ title: String,
        kind: MediaItemKind = .series,
        ids: [String: String]
    ) -> RelatedTitle {
        RelatedTitle(title: title, kind: kind, providerIDs: ids, source: .trakt)
    }

    private func libraryItem(
        _ id: String,
        title: String,
        kind: MediaItemKind = .series,
        ids: [String: String] = [:]
    ) -> MediaItem {
        MediaItem(id: id, title: title, kind: kind, providerIDs: ids)
    }

    // MARK: The rule

    func testAcceptsOnlyWhenAStrongIDAgrees() {
        let wanted = related("Severance", ids: ["Tmdb": "95396"])
        let hit = libraryItem("jf-1", title: "Severance", ids: ["Tmdb": "95396"])
        XCTAssertEqual(RelatedTitleMatcher.match(wanted, in: [hit])?.id, "jf-1")
    }

    func testRejectsASameTitledShowWithADifferentID() {
        let wanted = related("Lucky", ids: ["Tmdb": "278624", "Imdb": "tt34866681"])
        let wrong = libraryItem("jf-2", title: "Lucky!", ids: ["Tmdb": "211787", "Imdb": "tt14527704"])
        XCTAssertNil(RelatedTitleMatcher.match(wanted, in: [wrong]))
    }

    func testRejectsAPerfectTitleMatchCarryingNoIDs() {
        let wanted = related("Dark", ids: ["Tmdb": "70523"])
        let unmatched = libraryItem("jf-3", title: "Dark")
        XCTAssertNil(RelatedTitleMatcher.match(wanted, in: [unmatched]))
    }

    func testRejectsWhenTheRelatedTitleItselfHasNoIDs() {
        let wanted = related("Dark", ids: [:])
        let hit = libraryItem("jf-4", title: "Dark", ids: ["Tmdb": "70523"])
        XCTAssertNil(RelatedTitleMatcher.match(wanted, in: [hit]))
    }

    func testPicksTheVerifiedCandidateOutOfSeveralHits() {
        let wanted = related("The Expanse", ids: ["Imdb": "tt3230854"])
        let hits = [
            libraryItem("jf-a", title: "The Expanse", ids: ["Imdb": "tt9999999"]),
            libraryItem("jf-b", title: "The Expanse (2015)", ids: ["Imdb": "tt3230854"]),
        ]
        XCTAssertEqual(RelatedTitleMatcher.match(wanted, in: hits)?.id, "jf-b")
    }

    // MARK: Kind

    func testAFilmIDNeverMatchesASeriesSharingThatNumber() {
        // A TMDb movie and an unrelated series can share the same numeric ID.
        let wanted = related("Fight Club", kind: .movie, ids: ["Tmdb": "550"])
        let show = libraryItem("jf-5", title: "Some Series", kind: .series, ids: ["Tmdb": "550"])
        XCTAssertNil(RelatedTitleMatcher.match(wanted, in: [show]))
    }

    func testAnEpisodeHitStandsInForItsSeries() {
        let wanted = related("Silo", ids: ["Tvdb": "403245"])
        let episode = libraryItem(
            "jf-6",
            title: "Freedom Day",
            kind: .episode,
            ids: ["Tvdb": "9999", "SeriesTvdb": "403245"]
        )
        XCTAssertEqual(RelatedTitleMatcher.match(wanted, in: [episode])?.id, "jf-6")
    }

    func testAnEpisodesOwnIDIsNotComparedAgainstAShows() {
        let wanted = related("Silo", ids: ["Tvdb": "9999"])
        let episode = libraryItem(
            "jf-7",
            title: "Freedom Day",
            kind: .episode,
            ids: ["Tvdb": "9999", "SeriesTvdb": "403245"]
        )
        XCTAssertNil(RelatedTitleMatcher.match(wanted, in: [episode]))
    }

    // MARK: Recall

    func testIDsAreComparedCaseInsensitively() {
        let wanted = related("Dark", ids: ["Imdb": "TT5753856"])
        let hit = libraryItem("jf-8", title: "Dark", ids: ["Imdb": "tt5753856"])
        XCTAssertNotNil(RelatedTitleMatcher.match(wanted, in: [hit]))
    }

    func testSearchesTheRawTitleFirstThenANormalizedForm() {
        let queries = RelatedTitleMatcher.searchQueries(for: related("The Expanse!", ids: ["Tmdb": "1"]))
        XCTAssertEqual(queries.first, "The Expanse!")
        XCTAssertEqual(queries.count, 2, "a normalized variant widens recall for oddly-stored titles")
    }

    func testABlankTitleYieldsNoQueries() {
        XCTAssertTrue(RelatedTitleMatcher.searchQueries(for: related("   ", ids: ["Tmdb": "1"])).isEmpty)
    }
}
