import XCTest
@testable import CoreModels

final class MediaLibraryCrossServerTests: XCTestCase {
    func testServerCollectionDirectoryKeepsAccountIdentityAndHasNoMediaHomeRows() throws {
        let library = MediaLibrary(
            id: "jellyfin:collections", title: "Collections", kind: .collection, synthesizedName: .collections
        )
        let first = library.taggingSource("first")
        let second = library.taggingSource("second")
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first.containerID(forSourceAccountID: "first"), library.id)
        XCTAssertTrue(first.isServerCollectionDirectory)
        let decoded = try JSONDecoder().decode(MediaLibrary.self, from: JSONEncoder().encode(first))
        XCTAssertTrue(decoded.isServerCollectionDirectory)
        let aggregated = AggregatedLibrary(
            accountID: "first", accountName: "Viewer", serverName: "Server", providerKind: .jellyfin, library: first
        )
        XCTAssertTrue(LibraryHomeRowKind.available(for: aggregated).isEmpty)
        XCTAssertTrue(HomeLibraryVisibility.default.isEnabled(aggregated.key))
        XCTAssertFalse(MediaLibrary(id: "native", title: "Collections", kind: .collection).isServerCollectionDirectory)
    }


    func testTaggingSourceStampsPrimaryAndContainerMap() {
        let lib = MediaLibrary(id: "movies-jelly", title: "Movies", kind: .movie)
        let tagged = lib.taggingSource("jelly")
        XCTAssertEqual(tagged.sourceAccountID, "jelly")
        XCTAssertEqual(tagged.containerID(forSourceAccountID: "jelly"), "movies-jelly")
        XCTAssertEqual(tagged.allSourceAccountIDs, ["jelly"])
    }

    func testAllSourceAccountIDsIsPrimaryFirstThenAdditionalDeduped() {
        let lib = MediaLibrary(
            id: "m",
            title: "Movies",
            kind: .movie,
            sourceAccountID: "plex",
            additionalSourceAccountIDs: ["jelly", "plex", "emby"]
        )
        XCTAssertEqual(lib.allSourceAccountIDs, ["plex", "jelly", "emby"],
                       "Primary first, duplicates of the primary dropped")
    }

    func testContainerIDLookupPerAccount() {
        let lib = MediaLibrary(
            id: "movies-plex",
            title: "Movies",
            kind: .movie,
            sourceAccountID: "plex",
            additionalSourceAccountIDs: ["jelly"],
            sourceContainerIDByAccount: ["jelly": "movies-jelly"]
        )
        XCTAssertEqual(lib.containerID(forSourceAccountID: "plex"), "movies-plex")
        XCTAssertEqual(lib.containerID(forSourceAccountID: "jelly"), "movies-jelly")
        XCTAssertNil(lib.containerID(forSourceAccountID: "unknown"))
    }

    func testInitSeedsPrimaryContainerMappingWhenMissing() {
        let lib = MediaLibrary(id: "m", title: "Movies", kind: .movie, sourceAccountID: "plex")
        XCTAssertEqual(lib.sourceContainerIDByAccount["plex"], "m")
    }

    func testDecodesLegacyJSONWithoutCrossServerFields() throws {
        let legacy = """
        {"id":"m","title":"Movies","kind":"movie","sourceAccountID":"plex"}
        """.data(using: .utf8)!
        let lib = try JSONDecoder().decode(MediaLibrary.self, from: legacy)
        XCTAssertEqual(lib.id, "m")
        XCTAssertEqual(lib.additionalSourceAccountIDs, [])
        XCTAssertEqual(lib.containerID(forSourceAccountID: "plex"), "m",
                       "Primary mapping is reconstructed on decode")
    }

    func testRoundTripsCrossServerFields() throws {
        let lib = MediaLibrary(
            id: "movies-plex",
            title: "Movies",
            kind: .movie,
            sourceAccountID: "plex",
            additionalSourceAccountIDs: ["jelly"],
            sourceContainerIDByAccount: ["jelly": "movies-jelly"]
        )
        let data = try JSONEncoder().encode(lib)
        let decoded = try JSONDecoder().decode(MediaLibrary.self, from: data)
        XCTAssertEqual(decoded, lib)
    }
}
