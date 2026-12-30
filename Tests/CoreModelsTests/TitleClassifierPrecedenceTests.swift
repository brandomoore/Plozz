import XCTest
@testable import CoreModels

final class TitleClassifierPrecedenceTests: XCTestCase {
    private func validated(_ availability: MediaAvailabilityStatus?) -> MediaItem {
        var item = MediaItem(
            id: "lib-1",
            title: "Owned",
            kind: .movie,
            locallyValidatedPlayableSource: true
        )
        item.availability = availability
        return item
    }

    // MARK: - Question A: local proof outranks a provider's availability

    func testLocalValidationOutranksEveryDiscoveryAvailability() {
        for availability in [
            MediaAvailabilityStatus.unknown,
            .pending,
            .processing,
            .deleted,
        ] {
            let item = validated(availability)
            XCTAssertFalse(
                TitleClassifier.isDiscoveryRouting(item, identitySources: []),
                "\(availability) must not strip a validated page"
            )
            XCTAssertEqual(
                item.heroCTA(seerConnected: true),
                .play,
                "routing must stay the exact complement of the CTA for \(availability)"
            )
        }
    }

    func testUnvalidatedTitleWithNoIndexPeerStillRoutesToDiscovery() {
        var item = MediaItem(
            id: "seer:1",
            title: "Missing",
            kind: .movie,
            locallyValidatedPlayableSource: false
        )
        item.availability = .unknown

        XCTAssertTrue(TitleClassifier.isDiscoveryRouting(item, identitySources: []))
    }

    func testRoutingIsTheComplementOfOwnership() {
        for validatedFlag in [true, false] {
            for sources in [[], [MediaSourceRef(accountID: "a", itemID: "1", kind: .movie)]] {
                var item = MediaItem(
                    id: "x",
                    title: "X",
                    kind: .movie,
                    locallyValidatedPlayableSource: validatedFlag
                )
                item.availability = .unknown
                XCTAssertEqual(
                    TitleClassifier.isDiscoveryRouting(item, identitySources: sources),
                    !item.ownershipPresentation(additionalSources: sources).canPlay
                )
            }
        }
    }

    // MARK: - Question B: liveness never gates classification

    func testRoutingIsIdenticalColdAndWarm() {
        let item = validated(.unknown)
        let warm = [MediaSourceRef(accountID: "a", itemID: "1", kind: .movie)]

        XCTAssertEqual(
            TitleClassifier.isDiscoveryRouting(item, identitySources: []),
            TitleClassifier.isDiscoveryRouting(item, identitySources: warm)
        )
    }

    func testDownloadedTitleStaysPlayableWithAnEmptyIndex() {
        let item = MediaItem(
            id: "dl-1",
            title: "Downloaded",
            kind: .movie,
            locallyValidatedPlayableSource: true
        )

        XCTAssertFalse(TitleClassifier.isDiscoveryRouting(item, identitySources: []))
        XCTAssertFalse(TitleClassifier.isNotOwnedForBadge(item))
    }

    func testBadgeIsInvariantAcrossIndexWarming() {
        var item = MediaItem(
            id: "c-1",
            title: "Card",
            kind: .movie,
            locallyValidatedPlayableSource: false
        )
        item.availability = .unknown
        let before = TitleClassifier.isNotOwnedForBadge(item)

        XCTAssertEqual(TitleClassifier.isNotOwnedForBadge(item), before)
        XCTAssertTrue(before)
    }

    // MARK: - One ruleset, two questions

    func testWeakEvidenceRulesetIsConsistentlyConservative() {
        XCTAssertNotNil(MediaAliasWeakEvidence(kind: .series, title: "Foundation", year: 2021))
        XCTAssertNil(MediaAliasWeakEvidence(kind: .series, title: "Foundation", year: nil))
        XCTAssertNil(MediaAliasWeakEvidence(kind: .movie, title: "Dune", year: nil))
        XCTAssertNil(MediaAliasWeakEvidence(kind: .episode, title: "Pilot", year: 2021))

        let seriesTitleIdentities = MediaItemIdentity.identities(
            for: MediaItem(id: "s", title: "Foundation", kind: .series, productionYear: 2021)
        )
        XCTAssertFalse(seriesTitleIdentities.contains { identity in
            if case .title = identity { return true }
            return false
        })
        let movieTitleIdentities = MediaItemIdentity.identities(
            for: MediaItem(id: "m", title: "Dune", kind: .movie, productionYear: 2021)
        )
        XCTAssertTrue(movieTitleIdentities.contains { identity in
            if case .title = identity { return true }
            return false
        })
    }

    func testMergeClearsAStaleDiscoveryAvailabilityOnceOwnedCopyFoldsIn() {
        var discovery = MediaItem(
            id: "seer:1",
            title: "Dune",
            kind: .movie,
            productionYear: 2021,
            providerIDs: ["Tmdb": "438631"],
            locallyValidatedPlayableSource: false
        )
        discovery.availability = .pending
        var owned = MediaItem(
            id: "jf-1",
            title: "Dune",
            kind: .movie,
            productionYear: 2021,
            providerIDs: ["Tmdb": "438631"],
            locallyValidatedPlayableSource: true
        )
        owned.sourceAccountID = "jf"

        let merged = MediaItemMerger.merge([discovery, owned])

        XCTAssertEqual(merged.count, 1)
        guard let item = merged.first else { return XCTFail("merge dropped the title") }
        XCTAssertNil(item.availability)
        XCTAssertFalse(TitleClassifier.isNotOwnedForBadge(item))
        XCTAssertFalse(TitleClassifier.isDiscoveryRouting(item, identitySources: []))
    }

    func testMergeKeepsDiscoveryAvailabilityWhenNothingIsValidated() {
        var a = MediaItem(
            id: "seer:1",
            title: "Dune",
            kind: .movie,
            productionYear: 2021,
            providerIDs: ["Tmdb": "438631"],
            locallyValidatedPlayableSource: false
        )
        a.availability = .pending
        var b = MediaItem(
            id: "seer:2",
            title: "Dune",
            kind: .movie,
            productionYear: 2021,
            providerIDs: ["Tmdb": "438631"],
            locallyValidatedPlayableSource: false
        )
        b.availability = .pending

        let merged = MediaItemMerger.merge([a, b])

        guard let item = merged.first else { return XCTFail("merge dropped the title") }
        XCTAssertEqual(item.availability, .pending)
        XCTAssertTrue(TitleClassifier.isNotOwnedForBadge(item))
    }

    func testBadgeStaysFailClosedForAFlaggedItemWithTheDefaultValidationBit() {
        var item = MediaItem(id: "d-1", title: "Discovery", kind: .movie)
        item.availability = .unknown

        XCTAssertTrue(item.locallyValidatedPlayableSource, "default is the trap")
        XCTAssertTrue(TitleClassifier.isNotOwnedForBadge(item))
    }
}
