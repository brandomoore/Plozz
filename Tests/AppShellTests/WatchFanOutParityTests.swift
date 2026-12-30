import XCTest
import CoreModels
@testable import AppShell

final class WatchFanOutParityTests: XCTestCase {
    private func movie(_ id: String, account: String, tmdb: String = "438631") -> MediaItem {
        MediaItem(
            id: id,
            title: "Dune",
            kind: .movie,
            productionYear: 2021,
            providerIDs: ["Tmdb": tmdb],
            sourceAccountID: account
        )
    }

    private func server(_ kind: ProviderKind) -> SourceServerInfo {
        SourceServerInfo(providerKind: kind)
    }

    func testFactoryTargetsEqualSnapshotTargetsBothOrigins() async {
        let index = IdentityIndex()
        await index.ingest([movie("jf-1", account: "jf")], accountID: "jf", serverInfo: server(.jellyfin))
        await index.ingest([movie("px-1", account: "plex")], accountID: "plex", serverInfo: server(.plex))
        let snapshot = await index.snapshot()

        for origin in [movie("jf-1", account: "jf"), movie("px-1", account: "plex")] {
            let additional = snapshot.sourceRefs(for: origin)
            let factoryTargets = Set(
                WatchMutationFactory.targets(
                    for: origin,
                    primaryAccountID: "jf",
                    additionalSources: additional
                ).map(\.id)
            )
            let snapshotTargets = Set(snapshot.targets(for: origin).map(\.id))

            XCTAssertEqual(
                factoryTargets, snapshotTargets,
                "Factory fan-out must equal the index snapshot's set for origin \(origin.sourceAccountID ?? "?")"
            )
            XCTAssertEqual(factoryTargets, ["jf:jf-1", "plex:px-1"])
        }
    }

    func testPlayedToggleCarriesAllKnownAccounts() async {
        let index = IdentityIndex()
        await index.ingest([movie("1", account: "jf-mine")], accountID: "jf-mine", serverInfo: server(.jellyfin))
        await index.ingest([movie("2", account: "jf-sis")], accountID: "jf-sis", serverInfo: server(.jellyfin))
        await index.ingest([movie("3", account: "plex-sis")], accountID: "plex-sis", serverInfo: server(.plex))
        await index.ingest([movie("4", account: "smb")], accountID: "smb", serverInfo: server(.mediaShare))
        let snapshot = await index.snapshot()

        let played = movie("1", account: "jf-mine") // entered from one server's row
        let mutation = WatchMutationFactory.playedToggle(
            item: played,
            played: true,
            primaryAccountID: "jf-mine",
            additionalSources: snapshot.sourceRefs(for: played)
        )
        XCTAssertEqual(
            Set((mutation?.targets ?? []).map(\.id)),
            ["jf-mine:1", "jf-sis:2", "plex-sis:3", "smb:4"],
            "Marking watched must fan out through the same path for managed servers and shares"
        )
    }

    func testUnknownItemStillTargetsItsOwnServer() async {
        let index = IdentityIndex()
        let snapshot = await index.snapshot() // empty
        let lone = movie("solo", account: "plex")

        let mutation = WatchMutationFactory.playedToggle(
            item: lone,
            played: true,
            primaryAccountID: "plex",
            additionalSources: snapshot.sourceRefs(for: lone)
        )
        XCTAssertEqual(
            (mutation?.targets ?? []).map(\.id), ["plex:solo"],
            "A cold/unknown title must still target its own origin server"
        )
    }

    func testEpisodeTargetsIgnoreUnsafePremergedPeers() {
        var episode = MediaItem(
            id: "s2e5",
            title: "Ten Thousand Things",
            kind: .episode,
            parentTitle: "Avatar: The Last Airbender",
            seasonNumber: 2,
            episodeNumber: 5,
            sourceAccountID: "smb"
        )
        episode.sources = [
            MediaSourceRef(accountID: "smb", itemID: "s2e5", providerKind: .mediaShare),
            MediaSourceRef(accountID: "smb", itemID: "s1e1", providerKind: .mediaShare)
        ]

        XCTAssertEqual(
            WatchMutationFactory.targets(
                for: episode,
                primaryAccountID: "smb",
                additionalSources: [
                    MediaSourceRef(accountID: "plex", itemID: "wrong-episode", providerKind: .plex)
                ]
            ),
            [WatchMutationTarget(accountID: "smb", itemID: "s2e5", providerKind: .mediaShare)],
            "Episode peers must come only from exact season/episode expansion"
        )
    }

    func testPlaybackStopFanOutIsIdenticalAcrossOrigins() async {
        let index = IdentityIndex()
        await index.ingest([movie("jf-9", account: "jf")], accountID: "jf", serverInfo: server(.jellyfin))
        await index.ingest([movie("px-9", account: "plex")], accountID: "plex", serverInfo: server(.plex))
        let snapshot = await index.snapshot()

        func stopTargets(from origin: MediaItem, primary: String) -> Set<String> {
            let mutation = WatchMutationFactory.playbackStop(
                item: origin,
                position: 0,
                watchedPercent: 100,
                primaryAccountID: primary,
                additionalSources: snapshot.sourceRefs(for: origin)
            )
            return Set((mutation?.targets ?? []).map(\.id))
        }

        let fromPlex = stopTargets(from: movie("px-9", account: "plex"), primary: "plex")
        let fromJelly = stopTargets(from: movie("jf-9", account: "jf"), primary: "jf")

        XCTAssertEqual(fromPlex, fromJelly,
                       "Plex-origin and Jellyfin-origin finishes must converge on the same servers")
        XCTAssertEqual(fromPlex, ["jf:jf-9", "plex:px-9"])
    }

    func testOriginAlwaysTargetedEvenWhenIndexKnowsOnlyAnotherAccount() {
        let origin = MediaItem(
            id: "420",
            title: "The Super Mario Bros. Movie",
            kind: .movie,
            productionYear: 2023,
            providerIDs: ["Imdb": "tt6718170"],
            sourceAccountID: "remote-plex"
        )
        let additional = [MediaSourceRef(accountID: "local-plex", itemID: "6950", providerKind: .plex)]
        let targets = Set(
            WatchMutationFactory.targets(
                for: origin,
                primaryAccountID: "remote-plex",
                additionalSources: additional
            ).map(\.id)
        )
        XCTAssertTrue(
            targets.contains("remote-plex:420"),
            "Origin server must always be a target, even when a partial index knows only another account"
        )
        XCTAssertTrue(targets.contains("local-plex:6950"))
    }

    func testOriginTargetKeepsProviderKindFromWarmSnapshot() {
        let origin = MediaItem(
            id: "origin-item",
            title: "Dune",
            kind: .movie,
            productionYear: 2021,
            providerIDs: ["Tmdb": "438631"],
            sourceAccountID: "origin"
        )
        let warm = [
            MediaSourceRef(accountID: "origin", itemID: "origin-item", providerKind: .jellyfin),
            MediaSourceRef(accountID: "plex", itemID: "plex-item", providerKind: .plex)
        ]
        let warmTargets = WatchMutationFactory.targets(
            for: origin,
            primaryAccountID: "origin",
            additionalSources: warm
        )
        XCTAssertEqual(
            warmTargets.first { $0.accountID == "origin" }?.providerKind,
            .jellyfin,
            "Warm origin must carry the providerKind the snapshot knows, not nil"
        )
        XCTAssertEqual(warmTargets.first { $0.accountID == "plex" }?.providerKind, .plex)

        let coldTargets = WatchMutationFactory.targets(
            for: origin,
            primaryAccountID: "origin",
            additionalSources: []
        )
        let coldOrigin = coldTargets.first { $0.accountID == "origin" }
        XCTAssertNotNil(coldOrigin, "Origin must still be present when its kind is unknown")
        XCTAssertNil(coldOrigin?.providerKind, "Cold origin (absent from sources) yields nil kind")
    }

    func testMovieMutationCarriesIdentitiesAndExpansionPending() {
        let strong = MediaItem(
            id: "420", title: "Mario", kind: .movie, productionYear: 2023,
            providerIDs: ["Imdb": "tt6718170"], sourceAccountID: "a"
        )
        let m = WatchMutationFactory.playbackStop(
            item: strong, position: 1647, watchedPercent: 29.7, primaryAccountID: "a"
        )
        XCTAssertEqual(m?.expansionPending, true)
        XCTAssertEqual(m?.identities, [.external(source: "imdb", value: "tt6718170")])

        let idless = MediaItem(id: "x", title: "Family Clip", kind: .movie, sourceAccountID: "a")
        let m2 = WatchMutationFactory.playbackStop(
            item: idless, position: 50, watchedPercent: 10, primaryAccountID: "a"
        )
        XCTAssertEqual(m2?.expansionPending, false)
        XCTAssertEqual(m2?.identities, [])
    }
}
