import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import MetadataKit
@testable import TestSupportNetworking

final class LRCLIBLyricsProviderTests: XCTestCase {
    // MARK: - cleanedTitle word-boundary handling

    func testCleanedTitlePreservesWordsEndingInFtOrFeat() {
        XCTAssertEqual(LRCLIBLyricsProvider.cleanedTitle("Soft Rock"), "Soft Rock")
        XCTAssertEqual(LRCLIBLyricsProvider.cleanedTitle("Lift Me Up"), "Lift Me Up")
        XCTAssertEqual(LRCLIBLyricsProvider.cleanedTitle("Drift Away"), "Drift Away")
        XCTAssertEqual(LRCLIBLyricsProvider.cleanedTitle("Defeat the Villain"), "Defeat the Villain")
        XCTAssertEqual(LRCLIBLyricsProvider.cleanedTitle("Craft Beer Blues"), "Craft Beer Blues")
        XCTAssertEqual(LRCLIBLyricsProvider.cleanedTitle("Theft of the Magi"), "Theft of the Magi")
        XCTAssertEqual(LRCLIBLyricsProvider.cleanedTitle("Aftermath"), "Aftermath")
    }

    func testCleanedTitleStripsLegitimateFeatureCredits() {
        XCTAssertEqual(LRCLIBLyricsProvider.cleanedTitle("Lose Yourself (feat. Dido)"), "Lose Yourself")
        XCTAssertEqual(LRCLIBLyricsProvider.cleanedTitle("Stan - feat. Dido"), "Stan")
        XCTAssertEqual(LRCLIBLyricsProvider.cleanedTitle("Forever ft. Drake"), "Forever")
        XCTAssertEqual(LRCLIBLyricsProvider.cleanedTitle("Crack a Bottle feat. Dr. Dre"), "Crack a Bottle")
        XCTAssertEqual(LRCLIBLyricsProvider.cleanedTitle("No Love [feat. Lil Wayne]"), "No Love")
        XCTAssertEqual(LRCLIBLyricsProvider.cleanedTitle("Song ft Somebody"), "Song")
    }

    func testCleanedTitleStripsParentheticalsAndBrackets() {
        XCTAssertEqual(LRCLIBLyricsProvider.cleanedTitle("Tarzan Boy (Summer Version)"), "Tarzan Boy")
        XCTAssertEqual(LRCLIBLyricsProvider.cleanedTitle("Song [2010 Remaster]"), "Song")
    }

    // MARK: - HTTP negative-cache authority

    func testMalformedSearchSuccessIsNotAnAuthoritativeMiss() async throws {
        let url = try XCTUnwrap(URL(string: "https://lrclib.net/api/search?q=fixture"))
        let session = URLSession(configuration: StubURLProtocol.makeEphemeralSession())
        defer {
            session.invalidateAndCancel()
            StubURLProtocol.reset()
        }
        StubURLProtocol.queue(.init(statusCode: 200, body: Data("<html>Unavailable</html>".utf8)), for: url)
        StubURLProtocol.queue(.init(statusCode: 200, body: Data("[]".utf8)), for: url)

        let malformed = await MetadataHTTP.getWithStatus([String].self, url: url, session: session)
        XCTAssertNil(malformed.value)
        XCTAssertFalse(malformed.reachable)
        let empty = await MetadataHTTP.getWithStatus([String].self, url: url, session: session)
        XCTAssertEqual(empty.value, [])
        XCTAssertTrue(empty.reachable)
    }

    func testOnly404IsAuthoritativeNegative() {
        XCTAssertTrue(MetadataHTTP.nonSuccessIsAuthoritative(404))
    }

    func testTransientStatusesAreNotAuthoritative() {
        for code in [400, 401, 403, 408, 425, 429, 500, 502, 503, 520, 522] {
            XCTAssertFalse(
                MetadataHTTP.nonSuccessIsAuthoritative(code),
                "status \(code) must not be treated as an authoritative negative"
            )
        }
    }

    // MARK: - Artist-path duration version ceiling (M2)

    func testVersionDurationCeilingRejectsWrongLengthVersions() {
        let track: TimeInterval = 240 // 4:00
        XCTAssertTrue(LRCLIBLyricsProvider.versionDurationAcceptable(recordDuration: 242, trackDuration: track))
        XCTAssertTrue(LRCLIBLyricsProvider.versionDurationAcceptable(recordDuration: 234, trackDuration: track))
        XCTAssertTrue(LRCLIBLyricsProvider.versionDurationAcceptable(
            recordDuration: track + LRCLIBLyricsProvider.durationVersionCeiling, trackDuration: track))
        XCTAssertFalse(LRCLIBLyricsProvider.versionDurationAcceptable(recordDuration: 210, trackDuration: track))
        XCTAssertFalse(LRCLIBLyricsProvider.versionDurationAcceptable(recordDuration: 360, trackDuration: track))
        XCTAssertFalse(LRCLIBLyricsProvider.versionDurationAcceptable(recordDuration: nil, trackDuration: track))
    }
}
