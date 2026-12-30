import CoreModels
import XCTest

final class AnimeIDBridgeTests: XCTestCase {
    private let chainsawMan = AnimeIDMapping(
        aniDB: "15914",
        aniList: "127230",
        myAnimeList: "44511",
        tmdb: "114410",
        tvdb: "397934",
        imdb: "tt13616990"
    )

    func testBridgesTrackerIDsToServerIDs() {
        let bridge = AnimeIDBridge(mappings: [chainsawMan])

        let bridged = bridge.bridgedIdentities(for: [
            (namespace: .aniList, value: "127230"),
            (namespace: .myAnimeList, value: "44511")
        ])

        let namespaces = Set(bridged.map(\.namespace))
        XCTAssertTrue(namespaces.contains(.aniDB))
        XCTAssertTrue(namespaces.contains(.tmdb))
        XCTAssertTrue(namespaces.contains(.tvdb))
        XCTAssertTrue(namespaces.contains(.imdb))
        XCTAssertFalse(namespaces.contains(.aniList))
    }

    func testBridgesServerIDsToTrackerIDs() {
        let bridge = AnimeIDBridge(mappings: [chainsawMan])

        let bridged = bridge.bridgedIdentities(for: [
            (namespace: .aniDB, value: "15914")
        ])

        let namespaces = Set(bridged.map(\.namespace))
        XCTAssertTrue(namespaces.contains(.aniList))
        XCTAssertTrue(namespaces.contains(.myAnimeList))
    }

    func testEvidenceFromBothSidesEndsUpSharingIdentity() throws {
        let bridge = AnimeIDBridge(mappings: [chainsawMan])

        let trackerEvidence = try XCTUnwrap(MediaAliasEvidence(
            kind: .series,
            strong: [
                MediaAliasStrongEvidence(kind: .series, namespace: .aniList, value: "127230")!,
                MediaAliasStrongEvidence(kind: .series, namespace: .myAnimeList, value: "44511")!
            ]
        ))
        let serverEvidence = try XCTUnwrap(MediaAliasEvidence(
            kind: .series,
            strong: [
                MediaAliasStrongEvidence(kind: .series, namespace: .aniDB, value: "15914")!,
                MediaAliasStrongEvidence(kind: .series, namespace: .tmdb, value: "114410")!
            ]
        ))

        XCTAssertTrue(
            Set(trackerEvidence.strong.map(\.namespace))
                .isDisjoint(with: Set(serverEvidence.strong.map(\.namespace)))
        )

        let bridgedTracker = trackerEvidence.bridgingAnimeIdentities(using: bridge)
        let bridgedServer = serverEvidence.bridgingAnimeIdentities(using: bridge)

        let shared = Set(bridgedTracker.strong).intersection(Set(bridgedServer.strong))
        XCTAssertFalse(
            shared.isEmpty,
            "Both sides must end up carrying at least one identical strong id"
        )
    }

    func testUnknownIdentitiesAreUntouched() throws {
        let bridge = AnimeIDBridge(mappings: [chainsawMan])
        let evidence = try XCTUnwrap(MediaAliasEvidence(
            kind: .series,
            strong: [
                MediaAliasStrongEvidence(kind: .series, namespace: .aniList, value: "999999")!
            ]
        ))

        XCTAssertEqual(
            evidence.bridgingAnimeIdentities(using: bridge).strong,
            evidence.strong
        )
    }

    func testEmptyBridgeChangesNothing() throws {
        let evidence = try XCTUnwrap(MediaAliasEvidence(
            kind: .series,
            strong: [
                MediaAliasStrongEvidence(kind: .series, namespace: .aniList, value: "127230")!
            ]
        ))

        XCTAssertEqual(
            evidence.bridgingAnimeIdentities(using: .empty).strong,
            evidence.strong
        )
    }

    func testSeriesScopedNamespacesShareTheirCatalogue() {
        let bridge = AnimeIDBridge(mappings: [chainsawMan])

        let bridged = bridge.bridgedIdentities(for: [
            (namespace: .seriesAniList, value: "127230")
        ])

        XCTAssertTrue(Set(bridged.map(\.namespace)).contains(.aniDB))
    }
}
