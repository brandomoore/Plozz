import XCTest
import CoreModels
@testable import MetadataKit

final class TVmazeShowIdentityTests: XCTestCase {

    private func identity(imdb: String? = nil, tvdb: String? = nil) -> TVmazeClient.ShowIdentity {
        TVmazeClient.ShowIdentity(imdb: imdb, tvdb: tvdb)
    }

    // MARK: Conflicting ids

    func testRejectsASameTitledShowWithADifferentTVDBID() {
        XCTAssertFalse(TVmazeClient.isConsistentIdentity(
            candidateIMDb: "tt34866681",
            candidateTVDB: 457437,
            known: identity(imdb: "tt14527704", tvdb: "427619")
        ))
    }

    func testRejectsOnAnIMDbConflictAloneWhenNoTVDBIDIsKnown() {
        XCTAssertFalse(TVmazeClient.isConsistentIdentity(
            candidateIMDb: "tt34866681",
            candidateTVDB: nil,
            known: identity(imdb: "tt14527704")
        ))
    }

    // MARK: Corroborated and uncorroborated matches

    func testAcceptsWhenTheIDsAgree() {
        XCTAssertTrue(TVmazeClient.isConsistentIdentity(
            candidateIMDb: "TT14527704",
            candidateTVDB: 427619,
            known: identity(imdb: "tt14527704", tvdb: "427619")
        ))
    }

    func testAcceptsACandidateTVmazeCannotCorroborate() {
        XCTAssertTrue(TVmazeClient.isConsistentIdentity(
            candidateIMDb: nil,
            candidateTVDB: nil,
            known: identity(imdb: "tt14527704", tvdb: "427619")
        ))
        XCTAssertTrue(TVmazeClient.isConsistentIdentity(
            candidateIMDb: "",
            candidateTVDB: nil,
            known: identity(imdb: "tt14527704")
        ))
    }

    func testAcceptsWhenTheQueryCarriesNoIDsAtAll() {
        XCTAssertTrue(TVmazeClient.isConsistentIdentity(
            candidateIMDb: "tt34866681",
            candidateTVDB: 457437,
            known: identity()
        ))
    }

    // MARK: Which ids describe the *show*

    func testAnEpisodeReadsItsSeriesIDsRatherThanItsOwn() {
        let query = MetadataQuery(
            contentType: .tvShow,
            kind: .episode,
            title: "Silo",
            alternateTitle: nil,
            year: nil,
            seasonNumber: 2,
            episodeNumber: 3,
            animeIDs: AnimeIDs(),
            providerIDs: [
                "Imdb": "tt21123456",
                "SeriesImdb": "tt14688458",
                "SeriesTvdb": "400458",
            ]
        )
        XCTAssertEqual(
            TVmazeClient.showIdentity(for: query),
            identity(imdb: "tt14688458", tvdb: "400458")
        )
    }

    func testASeriesReadsItsOwnIDs() {
        let query = MetadataQuery(
            contentType: .tvShow,
            kind: .series,
            title: "Lucky!",
            alternateTitle: nil,
            year: nil,
            seasonNumber: nil,
            episodeNumber: nil,
            animeIDs: AnimeIDs(),
            providerIDs: ["Imdb": "tt14527704", "Tvdb": "427619"]
        )
        XCTAssertEqual(
            TVmazeClient.showIdentity(for: query),
            identity(imdb: "tt14527704", tvdb: "427619")
        )
    }
    // MARK: Ill-formed ids

    func testASlugTVDBIDIsIgnoredRatherThanTreatedAsAConflict() {
        // Some servers supply a slug in place of a numeric ID, so a mismatch with TVmaze's
        // integer does not rule out the show.
        XCTAssertTrue(TVmazeClient.isConsistentIdentity(
            candidateIMDb: nil,
            candidateTVDB: 457437,
            known: identity(tvdb: "lucky")
        ))
    }

    func testANonIMDbShapedIDIsIgnored() {
        XCTAssertTrue(TVmazeClient.isConsistentIdentity(
            candidateIMDb: "tt34866681",
            candidateTVDB: nil,
            known: identity(imdb: "plex://show/5d9c08fd")
        ))
    }

    // MARK: Exact lookups

    func testPrefersAnExactIDLookupOverATitleSearch() {
        let urls = TVmazeClient.lookupURLs(for: identity(imdb: "tt14527704", tvdb: "427619"))
            .map(\.absoluteString)
        XCTAssertEqual(urls, [
            "https://api.tvmaze.com/lookup/shows?imdb=tt14527704",
            "https://api.tvmaze.com/lookup/shows?thetvdb=427619",
        ])
    }

    func testSkipsLookupsForIDsThatCannotResolve() {
        XCTAssertEqual(
            TVmazeClient.lookupURLs(for: identity(imdb: "plex://show/5d9c", tvdb: "lucky")),
            []
        )
        XCTAssertEqual(TVmazeClient.lookupURLs(for: identity()), [])
    }

}
