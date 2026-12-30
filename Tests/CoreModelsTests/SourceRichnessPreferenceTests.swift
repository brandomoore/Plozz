import XCTest
@testable import CoreModels

final class SourceRichnessPreferenceTests: XCTestCase {

    private func source(
        _ accountID: String,
        kind: ProviderKind,
        locality: SourceLocality? = .local,
        versions: [MediaVersion] = []
    ) -> MediaSourceRef {
        MediaSourceRef(
            accountID: accountID,
            itemID: "item-\(accountID)",
            kind: .series,
            providerKind: kind,
            locality: locality,
            versions: versions
        )
    }

    private func item(
        _ id: String,
        accountID: String,
        providerKind: ProviderKind,
        cast: [MediaPerson] = []
    ) -> MediaItem {
        MediaItem(
            id: id,
            title: "Silo",
            kind: .series,
            people: cast,
            providerIDs: ["Tmdb": "125988"],
            sourceAccountID: accountID,
            sources: [source(accountID, kind: providerKind)]
        )
    }

    private let person = MediaPerson(id: "p1", name: "Rebecca Ferguson", role: "Juliette")

    // MARK: Which copy fronts a merged card

    func testAManagedServerFrontsTheCardOverAFileShare() {
        let share = item("series:silo", accountID: "share", providerKind: .mediaShare)
        let plex = item("46124", accountID: "plex", providerKind: .plex, cast: [person])
        XCTAssertEqual(MediaItemMerger.richestMember(of: [share, plex]).id, "46124")
        XCTAssertEqual(MediaItemMerger.richestMember(of: [plex, share]).id, "46124")
    }

    func testJellyfinAndEmbyRankAlongsidePlex() {
        let share = item("series:silo", accountID: "share", providerKind: .mediaShare)
        for kind in [ProviderKind.jellyfin, .emby, .plex] {
            let server = item("server", accountID: "s", providerKind: kind)
            XCTAssertEqual(MediaItemMerger.richestMember(of: [share, server]).id, "server")
        }
    }

    func testAnEnrichedShareStillBeatsAServerCopyWithNothing() {
        let share = item("series:silo", accountID: "share", providerKind: .mediaShare, cast: [person])
        let bare = item("bare", accountID: "s", providerKind: .plex)
        XCTAssertEqual(MediaItemMerger.richestMember(of: [share, bare]).id, "bare",
                       "backend tier still dominates a single missing field")
    }

    func testTwoEqualCopiesKeepTheEarlierOne() {
        let first = item("a", accountID: "a", providerKind: .plex)
        let second = item("b", accountID: "b", providerKind: .plex)
        XCTAssertEqual(MediaItemMerger.richestMember(of: [first, second]).id, "a")
    }

    func testASingleMemberIsReturnedUnchanged() {
        let only = item("series:silo", accountID: "share", providerKind: .mediaShare)
        XCTAssertEqual(MediaItemMerger.richestMember(of: [only]).id, "series:silo")
    }

    // MARK: Playback selection

    func testLocalityStillOutranksBackendTier() {
        let localShare = source("share", kind: .mediaShare, locality: .local)
        let remotePlex = source("plex", kind: .plex, locality: .remote)
        let selection = CrossSourceSelector.bestSelection(
            from: [remotePlex, localShare],
            capabilities: MediaCapabilities()
        )
        XCTAssertEqual(selection?.source.accountID, "share")
    }

    func testAtEqualLocalityTheManagedServerIsSelected() {
        let localShare = source("share", kind: .mediaShare, locality: .local)
        let localPlex = source("plex", kind: .plex, locality: .local)
        let selection = CrossSourceSelector.bestSelection(
            from: [localShare, localPlex],
            capabilities: MediaCapabilities()
        )
        XCTAssertEqual(selection?.source.accountID, "plex")
    }

    func testAtEqualLocalityManagedServerOutranksHigherQualityShare() {
        let share4K = source(
            "share",
            kind: .mediaShare,
            locality: .local,
            versions: [MediaVersion(id: "share-4k", height: 2160)]
        )
        let plex1080 = source(
            "plex",
            kind: .plex,
            locality: .local,
            versions: [MediaVersion(id: "plex-1080", height: 1080)]
        )
        let selection = CrossSourceSelector.bestSelection(
            from: [share4K, plex1080],
            capabilities: MediaCapabilities()
        )
        XCTAssertEqual(selection?.source.accountID, "plex")
    }
    // MARK: Ids survive whichever copy wins

    func testEveryMembersIDsSurviveWhenALaterCopyFronts() {
        var share = item("series:silo", accountID: "share", providerKind: .mediaShare)
        share.providerIDs = ["AniList": "12345"]
        var plex = item("46124", accountID: "plex", providerKind: .plex, cast: [person])
        plex.providerIDs = ["Tmdb": "125988"]

        let merged = MediaItemMerger.mergeGroup([share, plex])
        XCTAssertEqual(merged.id, "46124", "the server copy fronts the card")
        XCTAssertEqual(merged.providerIDs["Tmdb"], "125988")
        XCTAssertEqual(merged.providerIDs["AniList"], "12345", "the share's own id must survive")
    }

    func testTheMergedSourceListStillLeadsWithThePrimary() {
        let share = item("series:silo", accountID: "share", providerKind: .mediaShare)
        let plex = item("46124", accountID: "plex", providerKind: .plex, cast: [person])

        let merged = MediaItemMerger.mergeGroup([share, plex])
        XCTAssertEqual(merged.id, "46124")
        XCTAssertEqual(merged.sources.first?.accountID, "plex",
                       "the picker's default must agree with the card")
        XCTAssertEqual(Set(merged.sources.map(\.accountID)), ["plex", "share"],
                       "every server still appears")
    }

    func testMergingIsIdempotent() {
        let share = item("series:silo", accountID: "share", providerKind: .mediaShare)
        let plex = item("46124", accountID: "plex", providerKind: .plex, cast: [person])
        let once = MediaItemMerger.mergeGroup([share, plex])
        let twice = MediaItemMerger.mergeGroup([once])
        XCTAssertEqual(twice.id, once.id)
        XCTAssertEqual(twice.sources.map(\.accountID), once.sources.map(\.accountID))
    }

}
