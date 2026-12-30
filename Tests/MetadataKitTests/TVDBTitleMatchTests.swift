import XCTest
@testable import MetadataKit

final class TVDBTitleMatchTests: XCTestCase {

    func testExactTitlesMatch() {
        XCTAssertTrue(TVDBClient.titlesMatch("Mole Hunt", "Mole Hunt"))
    }

    func testCaseAndPunctuationInsensitive() {
        XCTAssertTrue(TVDBClient.titlesMatch("Dial M for Mother", "dial m for mother!"))
        XCTAssertTrue(TVDBClient.titlesMatch("Skorpio", "SKORPIO"))
    }

    func testLeftoverSceneRemnantStillMatchesViaSubset() {
        XCTAssertTrue(TVDBClient.titlesMatch("Training Day", "Training Day proper"))
    }

    func testDifferentTitlesDoNotMatch() {
        XCTAssertFalse(TVDBClient.titlesMatch("Mole Hunt", "The Underground Man"))
    }

    func testDisjointTitlesDoNotMatch() {
        XCTAssertFalse(TVDBClient.titlesMatch("Honeypot", "Skytanic"))
    }

    func testNumericOnlyOverlapDoesNotMatch() {
        XCTAssertFalse(TVDBClient.titlesMatch("Episode 1", "Chapter 1"))
    }

    func testEmptyTitleNeverMatches() {
        XCTAssertFalse(TVDBClient.titlesMatch("", "Mole Hunt"))
        XCTAssertFalse(TVDBClient.titlesMatch("Mole Hunt", "   "))
    }

    // MARK: - normalizedTitleKey (exact-title preference over relevance)

    func testNormalizedTitleKeyFoldsPunctuationAndCase() {
        XCTAssertEqual(
            TVDBClient.normalizedTitleKey("The Witcher Blood Origin"),
            TVDBClient.normalizedTitleKey("The Witcher: Blood Origin")
        )
        XCTAssertNotEqual(
            TVDBClient.normalizedTitleKey("The Witcher Blood Origin"),
            TVDBClient.normalizedTitleKey("The Witcher")
        )
        XCTAssertEqual(TVDBClient.normalizedTitleKey("Ávatar—2024"), "avatar 2024")
    }

    // MARK: - Non-canonical variant rejection

    func testVariantOnlySearchRequiresAnExplicitRequest() async {
        let fixture = TMDbTVDBDiscoveryFixture { request, _ in
            if request.url?.lastPathComponent == "search" {
                return .init(json: #"{"data":[{"tvdb_id":"42","name":"Sword Art Online: Abridged"}]}"#)
            }
            return TMDbTVDBDiscoveryFixture.tvdbReply(request)
        }
        let client = TVDBClient(
            config: .init(apiKey: "fixture", apiBaseURL: URL(string: "https://tvdb.example/v4")!),
            http: fixture.http
        )
        let original = await client.resolve(title: "Sword Art Online", year: nil, isMovie: false)
        XCTAssertNil(original)
        let variant = await client.resolve(title: "Sword Art Online Abridged", year: nil, isMovie: false)
        XCTAssertEqual(variant?.tvdbID, "42")
    }

    func testAddsUnrequestedVariantRejectsAbridged() {
        XCTAssertTrue(TVDBClient.addsUnrequestedVariant(name: "Sword Art Online: Abridged", query: "Sword Art Online"))
        XCTAssertTrue(TVDBClient.addsUnrequestedVariant(name: "Naruto Recap", query: "Naruto"))
        XCTAssertFalse(TVDBClient.addsUnrequestedVariant(name: "Sword Art Online", query: "Sword Art Online"))
        XCTAssertFalse(TVDBClient.addsUnrequestedVariant(name: "Sword Art Online Abridged", query: "Sword Art Online Abridged"))
        XCTAssertFalse(TVDBClient.addsUnrequestedVariant(name: nil, query: "Whatever"))
    }

    // MARK: - Non-Latin detection (drives the English-translation overlay)

    func testIsNonLatinText() {
        XCTAssertTrue(TVDBClient.isNonLatinText("「そのノートに名前を書かれた人間は死ぬ」"))   // Japanese
        XCTAssertTrue(TVDBClient.isNonLatinText("Сериал"))                                    // Cyrillic
        XCTAssertFalse(TVDBClient.isNonLatinText("A high-school student finds a notebook."))   // English
        XCTAssertFalse(TVDBClient.isNonLatinText(nil))
        XCTAssertFalse(TVDBClient.isNonLatinText(""))
    }

    // MARK: - Foreign Latin-script title detection (drives English overlay)

    func testTitleResembles() {
        XCTAssertTrue(TVDBClient.titleResembles("The Eternaut", "The Eternaut"))
        XCTAssertTrue(TVDBClient.titleResembles("Avatar The Last Airbender", "Avatar"))
        XCTAssertTrue(TVDBClient.titleResembles("Halo", "halo"))
        XCTAssertFalse(TVDBClient.titleResembles("El eternauta", "The Eternaut"))
        XCTAssertFalse(TVDBClient.titleResembles(nil, "Whatever"))
    }
}
