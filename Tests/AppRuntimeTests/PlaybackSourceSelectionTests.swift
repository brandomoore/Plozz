import XCTest
import CoreModels
@testable import AppRuntime

final class PlaybackSourceSelectionTests: XCTestCase {
    @MainActor
    func testDetailEntryKeepsTheIndividuallyListedEdition() {
        let (clicked, sources) = editionFixture()
        let selected = PlaybackSourceSelection.bestDetailItem(
            clicked, accounts: [], identitySources: { _ in sources }
        )
        XCTAssertEqual(selected.id, clicked.id)
        XCTAssertEqual(selected.edition, clicked.edition)
    }

    @MainActor
    func testMergedDetailEntryStillUsesTheRecommendedSource() {
        var (item, sources) = editionFixture()
        item.isMergedTitle = true
        let selected = PlaybackSourceSelection.bestDetailItem(
            item, accounts: [], identitySources: { _ in sources }
        )
        XCTAssertEqual(selected.id, "20")
        XCTAssertEqual(selected.edition, "Extended")
    }

    @MainActor
    func testUnlabelledDetailEntryStillUsesTheRecommendedSource() {
        var (item, sources) = editionFixture()
        item.edition = nil
        let selected = PlaybackSourceSelection.bestDetailItem(
            item, accounts: [], identitySources: { _ in sources }
        )
        XCTAssertEqual(selected.id, "20")
    }

    @MainActor
    func testDetailContainersKeepTheirPhysicalOwnerWithoutResolvingPlayableSources() {
        for kind in [MediaItemKind.folder, .collection] {
            let item = MediaItem(id: "container", title: "Container", kind: kind, sourceAccountID: "owner")
            let selected = PlaybackSourceSelection.bestDetailItem(
                item, accounts: [], identitySources: { _ in
                    XCTFail("A container must not enter title/playback source ranking.")
                    return []
                }
            )
            XCTAssertEqual(selected, item)
        }
    }

    func testDirectPlaybackRecommendationRemainsIndependentOfDetailEditionIntent() {
        let (item, sources) = editionFixture()
        let selected = PlaybackSourceSelection.bestPlayItem(
            item, accounts: [], identitySources: { _ in sources }
        )
        XCTAssertEqual(selected.id, "20")
    }

    @MainActor
    func testChildDetailKeepsItsProviderLocalParentWhilePlaybackCanChooseAnotherCopy() {
        for kind in [MediaItemKind.episode, .season] {
            var child = MediaItem(
                id: "a-child", title: "Child", kind: kind, seriesID: "a-show", seasonID: "a-season",
                sourceAccountID: "a", versions: [.init(id: "a-file", height: 1080, videoCodec: "h264")]
            )
            child.sources = [
                .init(accountID: "a", itemID: child.id, kind: kind, versions: child.versions),
                .init(accountID: "b", itemID: "b-child", kind: kind,
                      versions: [.init(id: "b-file", height: 2160, videoCodec: "h264")])
            ]
            let detail = PlaybackSourceSelection.bestDetailItem(child, accounts: [], identitySources: { _ in [] })
            XCTAssertEqual(detail.id, child.id)
            XCTAssertEqual(detail.sourceAccountID, "a")
            XCTAssertEqual(detail.seriesID, "a-show")
            XCTAssertEqual(detail.seasonID, "a-season")
            if kind == .episode {
                let play = PlaybackSourceSelection.bestPlayItem(child, accounts: [], identitySources: { _ in [] })
                XCTAssertEqual(play.sourceAccountID, "b", "Direct playback still chooses the better episode copy.")
            }
        }
    }

    private func editionFixture() -> (MediaItem, [MediaSourceRef]) {
        let item = MediaItem(
            id: "10", title: "Movie", kind: .movie,
            sourceAccountID: "plex", edition: "Theatrical",
            versions: [MediaVersion(id: "original-file", height: 480, videoCodec: "h264")]
        )
        return (item, [
            MediaSourceRef(
                accountID: "plex", itemID: "10", kind: .movie,
                versions: item.versions, edition: "Theatrical"
            ),
            MediaSourceRef(
                accountID: "plex", itemID: "20", kind: .movie,
                versions: [MediaVersion(id: "extended-file", height: 1080, videoCodec: "h264")],
                edition: "Extended"
            )
        ])
    }

    func testPlexDiscoverItemRetargetsToIndexedLocalCopy() {
        let discoverID = "5d7768881999bc0020dc8374"
        let item = MediaItem(
            id: discoverID,
            title: "Movie",
            kind: .movie,
            providerIDs: ["PlexGuid": "plex://movie/\(discoverID)"],
            sourceAccountID: "plex-account"
        )
        let local = MediaSourceRef(
            accountID: "plex-account",
            itemID: "46498",
            kind: .movie,
            providerKind: .plex
        )

        let selected = PlaybackSourceSelection.bestPlayItem(
            item,
            accounts: [],
            identitySources: { _ in [local] }
        )

        XCTAssertEqual(selected.id, "46498")
        XCTAssertEqual(selected.sourceAccountID, "plex-account")
        XCTAssertEqual(selected.selectedSourceAccountID, "plex-account")
    }

    func testEpisodeIsNotRetargetedOntoSeriesRef() {
        let episode = MediaItem(
            id: "46132",
            title: "Outside",
            kind: .episode,
            sourceAccountID: "plex-account"
        )
        let seriesRef = MediaSourceRef(
            accountID: "plex-account",
            itemID: "46124",
            kind: .series,
            providerKind: .plex
        )

        let selected = PlaybackSourceSelection.bestPlayItem(
            episode,
            accounts: [],
            identitySources: { _ in [seriesRef] }
        )

        XCTAssertEqual(
            selected.id,
            "46132",
            "an episode must keep its own id rather than adopt the series' ratingKey"
        )
    }

    func testSelectingSourceRejectsCrossKindRef() {
        let episode = MediaItem(
            id: "46132",
            title: "Outside",
            kind: .episode,
            sourceAccountID: "plex-account"
        )
        let seriesRef = MediaSourceRef(
            accountID: "plex-account",
            itemID: "46124",
            kind: .series,
            providerKind: .plex
        )

        XCTAssertEqual(episode.selectingSource(seriesRef).id, "46132")
    }

    func testUntypedLegacyRefStillRetargets() {
        let movie = MediaItem(
            id: "discover-id",
            title: "Movie",
            kind: .movie,
            sourceAccountID: "plex-account"
        )
        let untyped = MediaSourceRef(
            accountID: "plex-account",
            itemID: "46498",
            providerKind: .plex
        )

        XCTAssertEqual(movie.selectingSource(untyped).id, "46498")
    }
}

extension PlaybackSourceSelectionTests {
    func testPrefersTheLocalCopyOverAPlayableRemoteOrigin() {
        var remote = MediaSourceRef(
            accountID: "sister-jellyfin",
            itemID: "ep-remote",
            kind: .episode,
            providerKind: .jellyfin
        )
        remote.locality = .remote
        var local = MediaSourceRef(
            accountID: "my-plex",
            itemID: "ep-local",
            kind: .episode,
            providerKind: .plex
        )
        local.locality = .local

        var item = MediaItem(
            id: "ep-remote",
            title: "The Storm",
            kind: .episode,
            sourceAccountID: "sister-jellyfin"
        )
        item.sources = [remote, local]

        let selected = PlaybackSourceSelection.bestPlayItem(
            item,
            accounts: [],
            identitySources: { _ in [] }
        )

        XCTAssertEqual(selected.selectedSourceAccountID, "my-plex")
        XCTAssertEqual(selected.id, "ep-local")
    }

    func testKeepsAnExplicitServerPickEvenWhenItIsRemote() {
        var remote = MediaSourceRef(
            accountID: "sister-jellyfin",
            itemID: "ep-remote",
            kind: .episode,
            providerKind: .jellyfin
        )
        remote.locality = .remote
        var local = MediaSourceRef(
            accountID: "my-plex",
            itemID: "ep-local",
            kind: .episode,
            providerKind: .plex
        )
        local.locality = .local

        var item = MediaItem(
            id: "ep-remote",
            title: "The Storm",
            kind: .episode,
            sourceAccountID: "sister-jellyfin"
        )
        item.sources = [remote, local]
        item.selectedSourceAccountID = "sister-jellyfin"
        item.explicitSourceSelection = true

        let selected = PlaybackSourceSelection.bestPlayItem(
            item,
            accounts: [],
            identitySources: { _ in [] }
        )

        XCTAssertEqual(selected.selectedSourceAccountID, "sister-jellyfin")
    }
}
