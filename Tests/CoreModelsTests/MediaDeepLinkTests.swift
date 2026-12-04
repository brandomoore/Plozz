import CoreModels
import XCTest

final class MediaDeepLinkTests: XCTestCase {
    func testSupplierGrammarAndIntent() throws {
        let movie = try XCTUnwrap(MediaDeepLink.parse(XCTUnwrap(URL(string: "plozz://tmdb/movie/1585239?play"))))
        XCTAssertEqual(movie.target, .catalog(namespace: "tmdb", id: "1585239", kind: .movie))
        XCTAssertTrue(movie.play)
        for (path, target) in [
            ("tmdb/1585239", MediaDeepLink.Target.catalog(namespace: "tmdb", id: "1585239", kind: nil)),
            ("tmdb/tv/42", .catalog(namespace: "tmdb", id: "42", kind: .series)),
            ("imdb/tt2543164", .catalog(namespace: "imdb", id: "tt2543164", kind: nil))
        ] {
            let link = try XCTUnwrap(MediaDeepLink.parse(XCTUnwrap(URL(string: "plozz://" + path))))
            XCTAssertEqual(link.target, target)
            XCTAssertFalse(link.play)
        }
        for path in ["tmdb/0", "tmdb/-1", "tmdb/movie//2", "tmdb/1?play=false", "tmdb/1?play&play",
                     "imdb/1234567", "imdb/tt123X567", "imdb/tt2543164#play", "user@tmdb/1"] {
            XCTAssertNil(MediaDeepLink.parse(try XCTUnwrap(URL(string: "plozz://" + path))), path)
        }
    }

    func testNewAndLegacyItemNamespaces() throws {
        let a = try XCTUnwrap(MediaDeepLink.itemURL(accountID: "a", itemID: "123"))
        let b = try XCTUnwrap(MediaDeepLink.itemURL(accountID: "b", itemID: "123"))
        XCTAssertNotEqual(a, b)
        let parsed = try XCTUnwrap(MediaDeepLink.parse(a))
        XCTAssertFalse(parsed.play)
        XCTAssertEqual(parsed.target, .exact(owner: MediaDeepLink.fingerprint("a"), locator: .item("123"), version: nil))
        for suffix in ["123", "123?action=details", "123?account=a", "p1.old?account=a"] {
            XCTAssertFalse(MediaDeepLink.hasReservedRoute(try XCTUnwrap(URL(string: "plozz://item/" + suffix))))
        }
        let malformed = try XCTUnwrap(URL(string: "plozz://item/p1.not-a-key"))
        XCTAssertTrue(MediaDeepLink.hasReservedRoute(malformed))
        XCTAssertNil(MediaDeepLink.parse(malformed))
        XCTAssertNil(MediaDeepLink.itemURL(accountID: "a", itemID: "../other"))
    }

    func testSelectedShareFileAndRawPersonalVideoUseTheSameLivePath() throws {
        let account = "share:smb://nas.invalid/private#viewer", path = "Home movies/未整理 #1.mp4"
        let direct = try XCTUnwrap(MediaDeepLink.itemURL(accountID: account, itemID: "f:" + path))
        let selected = try XCTUnwrap(MediaDeepLink.itemURL(accountID: account, itemID: "movie:group", versionID: path))
        let owner = MediaDeepLink.fingerprint(account)
        let locator = MediaDeepLink.Locator.file(path.split(separator: "/").map { MediaDeepLink.fileComponent(String($0), owner: owner) })
        XCTAssertEqual(MediaDeepLink.parse(direct)?.target, .exact(owner: owner, locator: locator, version: nil))
        XCTAssertEqual(MediaDeepLink.parse(selected)?.target, .exact(owner: owner, locator: locator, version: MediaDeepLink.fingerprint(path)))
        XCTAssertFalse(selected.absoluteString.contains("viewer"))
        XCTAssertFalse(selected.absoluteString.contains("nas.invalid"))
        XCTAssertFalse(selected.absoluteString.contains("Home"))
        XCTAssertNil(MediaDeepLink.itemURL(accountID: account, itemID: "f:../other"))
    }
}
