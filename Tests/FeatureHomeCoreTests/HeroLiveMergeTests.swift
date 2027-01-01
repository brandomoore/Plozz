import CoreModels
import XCTest
@testable import FeatureHomeCore

final class HeroLiveMergeTests: XCTestCase {
    private func item(
        _ id: String,
        title: String? = nil,
        kind: MediaItemKind = .movie,
        year: Int? = nil,
        account: String? = nil,
        overview: String? = nil,
        backdrop: String? = "https://example.com/art.jpg"
    ) -> MediaItem {
        MediaItem(
            id: id,
            title: title ?? id,
            kind: kind,
            overview: overview,
            productionYear: year,
            backdropURL: backdrop.flatMap(URL.init(string:)),
            sourceAccountID: account
        )
    }

    func testWatchlistBackdropUpgradeRetainsLocalSidecarsButNotCatalogSelections() throws {
        let sidecar = ArtworkReference.networkFile(try NetworkArtworkReference(
            accountID: "share", credentialRevision: CredentialRevision(), catalogArtworkID: "square",
            representation: RemoteFileRepresentation(
                size: 1024, identity: RemoteFileIdentity(kind: .modificationTime, modifiedAt: .distantPast),
                consistency: .changeDetecting
            ), sourceRevision: "1"
        ))
        let catalog = try XCTUnwrap(URL(string: "https://catalog.example/wide"))
        var showing = item("movie")
        showing.watchlistAliasID = MediaAliasID()
        showing.artworkSelections = [
            .init(placement: .squareHero, references: [sidecar]),
            .init(placement: .homeHero, references: [.remote(catalog)]),
            .init(placement: .logo, references: [.remote(catalog)])
        ]
        var fresh = showing
        fresh.artworkSelections = []
        let logo = try XCTUnwrap(URL(string: "https://server.example/logo"))
        fresh.preferWatchlistArtwork(poster: nil, backdrop: fresh.backdropURL, logo: logo, accountID: "server")
        let result = try XCTUnwrap(HeroLiveMerge.merge(
            showing: [showing], fresh: [fresh], limit: 1, preservesLineup: true
        ).items.first)
        XCTAssertEqual(result.artworkReferences(for: .squareHero), [sidecar])
        XCTAssertFalse(result.artworkReferences(for: .homeHero).contains(.remote(catalog)))
        XCTAssertEqual(result.artworkReferences(for: .logo), [.remote(logo)])
    }

    // MARK: - Nothing on screen yet

    func testSessionLineupSurvivesRepeatedReplacementsAndAuthoritativeEmptyRefreshes() {
        let original = (0..<20).map { item("cached-\($0)") }
        var showing = original
        for pass in 0..<30 {
            let fresh = pass.isMultiple(of: 2) ? [] : (0..<20).map { item("new-\(pass)-\($0)") }
            let outcome = HeroLiveMerge.merge(
                showing: showing, fresh: fresh, limit: 20,
                freshIsAuthoritative: true, preservesLineup: true
            )
            XCTAssertEqual(outcome.items, original)
            XCTAssertFalse(outcome.changedIdentitySet)
            showing = outcome.items
        }
    }

    func testSessionLineupDoesNotFillUnusedSlotsButAcceptsMatchingStatus() {
        let first = item("first")
        var updated = item("first", overview: "Updated")
        updated.isPlayed = true
        updated.hasBeenPlayed = true
        let result = HeroLiveMerge.merge(
            showing: [first], fresh: [item("new"), updated], limit: 20,
            preservesLineup: true
        )
        XCTAssertEqual(result.items, [updated])
        XCTAssertFalse(result.changedIdentitySet)
    }

    func testSessionLineupStartsWithTheFirstNonemptyCuration() {
        let fresh = [item("first"), item("second")]
        XCTAssertEqual(HeroLiveMerge.merge(
            showing: [], fresh: fresh, limit: 20, preservesLineup: true
        ).items, fresh)
    }

    func testSessionLineupKeepsCatalogIdentityWhenOwnershipArrives() throws {
        var showing = item("tmdb:movie:42")
        showing.discoverySources = [.tmdb]
        showing.providerIDs = ["Tmdb": "42"]
        showing.locallyValidatedPlayableSource = false
        var fresh = item("physical", account: "server")
        fresh.discoverySources = [.tmdb]
        fresh.providerIDs = showing.providerIDs
        fresh.sources = [.init(accountID: "server", itemID: "physical", kind: .movie)]
        fresh.locallyValidatedPlayableSource = true
        let upgraded = try XCTUnwrap(HeroLiveMerge.merge(
            showing: [showing], fresh: [fresh], limit: 20, preservesLineup: true
        ).items.first)
        XCTAssertEqual(upgraded.stablePresentationID, showing.stablePresentationID)
        XCTAssertEqual(upgraded.sources, fresh.sources)
        XCTAssertTrue(upgraded.locallyValidatedPlayableSource)

        var rejected = showing
        rejected.availability = .unknown
        let revoked = try XCTUnwrap(HeroLiveMerge.merge(
            showing: [upgraded], fresh: [rejected], limit: 20, preservesLineup: true
        ).items.first)
        XCTAssertEqual(revoked.stablePresentationID, showing.stablePresentationID)
        XCTAssertFalse(revoked.locallyValidatedPlayableSource)
        XCTAssertTrue(revoked.sources.isEmpty)
    }

    func testSessionLineupDoesNotSwapAccountsWithTheSameProviderItemID() throws {
        var showing = item("42", account: "original")
        showing.discoverySources = [.tmdb]
        showing.providerIDs = ["Tmdb": "movie-42"]
        showing.locallyValidatedPlayableSource = true
        let original = MediaSourceRef(accountID: "original", itemID: "42", kind: .movie)
        showing.sources = [original]
        var fresh = showing.taggingSource("other")
        fresh.sources = [MediaSourceRef(accountID: "other", itemID: "42", kind: .movie), original]
        let retained = try XCTUnwrap(HeroLiveMerge.merge(
            showing: [showing], fresh: [fresh], limit: 20, preservesLineup: true
        ).items.first)
        XCTAssertEqual(retained.stablePresentationID, showing.stablePresentationID)
        XCTAssertEqual(retained.sources, fresh.sources)
        XCTAssertTrue(retained.locallyValidatedPlayableSource)
    }

    func testFirstCurationIsAdoptedWhole() {
        let fresh = [item("a"), item("b")]

        let merged = HeroLiveMerge.merge(showing: [], fresh: fresh, limit: 8)

        XCTAssertEqual(merged.items.map(\.id), ["a", "b"])
        XCTAssertEqual(merged.admitted, ["a", "b"])
        XCTAssertTrue(merged.retired.isEmpty)
    }

    func testFirstCurationStillRespectsTheCarouselSize() {
        let fresh = (1...5).map { item("i\($0)") }

        let merged = HeroLiveMerge.merge(showing: [], fresh: fresh, limit: 3)

        XCTAssertEqual(merged.items.map(\.id), ["i1", "i2", "i3"])
    }

    // MARK: - A refresh must never blank or reshuffle what is showing

    func testFailedRefreshLeavesTheCarouselAlone() {
        let showing = [item("a"), item("b")]

        let merged = HeroLiveMerge.merge(showing: showing, fresh: [], limit: 8)

        XCTAssertEqual(merged.items.map(\.id), ["a", "b"])
        XCTAssertFalse(merged.changedIdentitySet)
    }

    func testReorderedCurationDoesNotReorderTheCarousel() {
        let showing = [item("a"), item("b"), item("c")]
        let fresh = [item("c"), item("a"), item("b")]

        let merged = HeroLiveMerge.merge(showing: showing, fresh: fresh, limit: 8)

        XCTAssertEqual(merged.items.map(\.id), ["a", "b", "c"])
        XCTAssertFalse(merged.changedIdentitySet)
    }

    func testATitleTheFreshCurationNoLongerOffersIsKept() {
        let showing = [item("a"), item("dropped"), item("b")]
        let fresh = [item("a"), item("b")]

        let merged = HeroLiveMerge.merge(showing: showing, fresh: fresh, limit: 8)

        XCTAssertEqual(merged.items.map(\.id), ["a", "dropped", "b"])
        XCTAssertFalse(merged.changedIdentitySet)
    }

    // MARK: - Fresh data still lands

    func testBasicGuidanceSurvivesSparseRefreshAndAcceptsANewerRecommendation() {
        var showing = item("movie")
        showing.familyGuidance = .init(recommendedAge: 14, qualityRating: 5)
        var fresh = item("movie")
        let retained = HeroLiveMerge.merge(showing: [showing], fresh: [fresh], limit: 8)
        XCTAssertEqual(retained.items.first?.familyGuidance, showing.familyGuidance)

        fresh.familyGuidance = .init(recommendedAge: 16, qualityRating: 4)
        let updated = HeroLiveMerge.merge(showing: [showing], fresh: [fresh], limit: 8)
        XCTAssertEqual(updated.items.first?.familyGuidance, fresh.familyGuidance)
    }

    func testARetainedSlotTakesTheFresherPayloadWithoutMoving() {
        let showing = [item("a", overview: nil), item("b")]
        let fresh = [item("a", overview: "now enriched"), item("b")]

        let merged = HeroLiveMerge.merge(showing: showing, fresh: fresh, limit: 8)

        XCTAssertEqual(merged.items.map(\.id), ["a", "b"])
        XCTAssertEqual(merged.items.first?.overview, "now enriched")
        XCTAssertFalse(merged.changedIdentitySet)
    }

    func testARetainedSlotKeepsArtworkTheFreshCopyLacks() {
        let showing = [item("a", backdrop: "https://example.com/resolved.jpg")]
        let fresh = [item("a", backdrop: nil)]

        let merged = HeroLiveMerge.merge(showing: showing, fresh: fresh, limit: 8)

        XCTAssertEqual(
            merged.items.first?.backdropURL?.absoluteString,
            "https://example.com/resolved.jpg"
        )
    }

    func testASlideFollowsItsShowToTheNextEpisodeInPlace() {
        var watched = item("ep-1", title: "Chapter One", kind: .episode)
        watched.seriesID = "show-9"
        watched.parentTitle = "The Show"
        var next = item("ep-2", title: "Chapter Two", kind: .episode)
        next.seriesID = "show-9"
        next.parentTitle = "The Show"

        let merged = HeroLiveMerge.merge(
            showing: [item("a"), watched],
            fresh: [item("a"), next],
            limit: 8
        )

        XCTAssertEqual(merged.items.map(\.id), ["a", "ep-2"])
        XCTAssertTrue(merged.retired.isEmpty)
        XCTAssertTrue(merged.admitted.isEmpty)
    }

    func testACrossServerPromotionTakesTheServerThatCanServeIt() {
        let showing = [
            item("server-1-id", title: "Arrival", year: 2016, account: "one")
        ]
        let fresh = [
            item(
                "server-2-id",
                title: "Arrival",
                year: 2016,
                account: "two",
                overview: "fuller record"
            )
        ]

        let merged = HeroLiveMerge.merge(showing: showing, fresh: fresh, limit: 8)

        XCTAssertEqual(merged.items.map(\.id), ["server-2-id"])
        XCTAssertEqual(merged.items.first?.overview, "fuller record")
    }

    // MARK: - New media gets in

    func testNewMediaTakesSpareCapacityWithoutDisplacingAnything() {
        let showing = [item("a"), item("b")]
        let fresh = [item("a"), item("b"), item("new")]

        let merged = HeroLiveMerge.merge(showing: showing, fresh: fresh, limit: 8)

        XCTAssertEqual(merged.items.map(\.id), ["a", "b", "new"])
        XCTAssertEqual(merged.admitted, ["new"])
        XCTAssertTrue(merged.retired.isEmpty)
    }

    func testAFullCarouselAdmitsNewMediaOverItsStalestSlot() {
        let showing = [item("stale"), item("a"), item("b")]
        let fresh = [item("a"), item("b"), item("new")]

        let merged = HeroLiveMerge.merge(showing: showing, fresh: fresh, limit: 3)

        XCTAssertEqual(merged.items.map(\.id), ["new", "a", "b"])
        XCTAssertEqual(merged.admitted, ["new"])
        XCTAssertEqual(merged.retired, ["stale"])
    }

    func testTheSlideTheViewerIsLookingAtIsNeverDisplaced() {
        let showing = [item("watching"), item("stale"), item("a")]
        let fresh = [item("a"), item("new")]

        let merged = HeroLiveMerge.merge(
            showing: showing,
            fresh: fresh,
            limit: 3,
            pinnedItemIDs: ["watching"]
        )

        XCTAssertEqual(merged.items.map(\.id), ["watching", "new", "a"])
        XCTAssertEqual(merged.retired, ["stale"])
    }

    func testNewMediaWaitsWhenOnlyThePinnedSlotCouldMakeRoom() {
        let showing = [item("watching"), item("a")]
        let fresh = [item("a"), item("new")]

        let merged = HeroLiveMerge.merge(
            showing: showing,
            fresh: fresh,
            limit: 2,
            pinnedItemIDs: ["watching"]
        )

        XCTAssertEqual(merged.items.map(\.id), ["watching", "a"])
        XCTAssertTrue(merged.admitted.isEmpty)
        XCTAssertTrue(merged.retired.isEmpty)
    }

    // MARK: - Identity, not raw ids

    func testAResumableEpisodeAndItsSeriesStayOneSlideAcrossARefresh() {
        var episode = item("ep-1", title: "Chapter One", kind: .episode)
        episode.seriesID = "show-9"
        episode.parentTitle = "The Show"
        let series = item("show-9", title: "The Show", kind: .series)

        let merged = HeroLiveMerge.merge(
            showing: [episode],
            fresh: [series],
            limit: 8
        )

        XCTAssertEqual(merged.items.map(\.id), ["show-9"])
        XCTAssertEqual(merged.items.count, 1)
        XCTAssertTrue(merged.admitted.isEmpty)
        XCTAssertTrue(merged.retired.isEmpty)
    }

    func testAnIdentityRevealedAfterCurationCollapsesToOneSlide() {
        var episode = item("ep-1", title: "Chapter One", kind: .episode)
        episode.seriesID = "show-9"
        episode.parentTitle = "The Show"
        let series = item("show-9", title: "The Show", kind: .series)

        let merged = HeroLiveMerge.merge(
            showing: [series, episode],
            fresh: [series],
            limit: 8
        )

        XCTAssertEqual(merged.items.map(\.id), ["show-9"])
        XCTAssertEqual(merged.retired, ["ep-1"])
    }

    func testACollapseKeepsTheSlideTheViewerIsLookingAt() {
        var episode = item("ep-1", title: "Chapter One", kind: .episode)
        episode.seriesID = "show-9"
        episode.parentTitle = "The Show"
        let series = item("show-9", title: "The Show", kind: .series)

        let merged = HeroLiveMerge.merge(
            showing: [series, episode],
            fresh: [series],
            limit: 8,
            pinnedItemIDs: ["ep-1"]
        )

        XCTAssertEqual(merged.items.map(\.id), ["ep-1"])
        XCTAssertEqual(merged.retired, ["show-9"])
    }

    func testAnAuthoritativelyEmptyCurationClearsTheCarousel() {
        let merged = HeroLiveMerge.merge(
            showing: [item("a"), item("b")],
            fresh: [],
            limit: 8,
            freshIsAuthoritative: true
        )

        XCTAssertTrue(merged.items.isEmpty)
        XCTAssertEqual(merged.retired, ["a", "b"])
    }

    func testAPinnedSlideKeepsItsRecordUntilTheViewerPagesAway() {
        var watched = item("ep-1", title: "Chapter One", kind: .episode)
        watched.seriesID = "show-9"
        watched.parentTitle = "The Show"
        var next = item("ep-2", title: "Chapter Two", kind: .episode)
        next.seriesID = "show-9"
        next.parentTitle = "The Show"

        let pinned = HeroLiveMerge.merge(
            showing: [watched],
            fresh: [next],
            limit: 8,
            pinnedItemIDs: ["ep-1"]
        )
        XCTAssertEqual(pinned.items.map(\.id), ["ep-1"])

        let pagedAway = HeroLiveMerge.merge(
            showing: pinned.items,
            fresh: [next],
            limit: 8,
            pinnedItemIDs: ["something-else"]
        )
        XCTAssertEqual(pagedAway.items.map(\.id), ["ep-2"])
    }

    func testAPinnedSlideTakesTheNewerRecordEvenIfTheViewerNeverPagesAway() {
        var watched = item("ep-1", title: "Chapter One", kind: .episode)
        watched.seriesID = "show-9"
        watched.parentTitle = "The Show"
        var next = item("ep-2", title: "Chapter Two", kind: .episode)
        next.seriesID = "show-9"
        next.parentTitle = "The Show"

        var showing = [watched]
        var misses: [String: Int] = [:]
        var pinned: Set<String> = ["ep-1"]
        for _ in 0...(HeroLiveMerge.retentionGrace + HeroLiveMerge.pinnedDeferralLimit) {
            let merged = HeroLiveMerge.merge(
                showing: showing,
                fresh: [next],
                limit: 1,
                pinnedItemIDs: pinned,
                misses: misses
            )
            showing = merged.items
            misses = merged.misses
            pinned = Set(showing.map(\.id))
        }

        XCTAssertEqual(showing.map(\.id), ["ep-2"])
    }


    // MARK: - Bounded retention

    func testATitleTheCurationStopsOfferingIsRetiredAfterItsGrace() {
        let fresh = [item("a")]
        var showing = [item("a"), item("removed")]
        var misses: [String: Int] = [:]

        for pass in 1..<HeroLiveMerge.retentionGrace {
            let merged = HeroLiveMerge.merge(
                showing: showing,
                fresh: fresh,
                limit: 8,
                misses: misses
            )
            XCTAssertEqual(merged.items.map(\.id), ["a", "removed"], "pass \(pass)")
            showing = merged.items
            misses = merged.misses
        }

        let final = HeroLiveMerge.merge(
            showing: showing,
            fresh: fresh,
            limit: 8,
            misses: misses
        )
        XCTAssertEqual(final.items.map(\.id), ["a"])
        XCTAssertEqual(final.retired, ["removed"])
    }

    func testAFailedRefreshDoesNotAgeAnything() {
        var showing = [item("a"), item("b")]
        var misses: [String: Int] = [:]
        for _ in 0...(HeroLiveMerge.retentionGrace + 2) {
            let merged = HeroLiveMerge.merge(
                showing: showing,
                fresh: [],
                limit: 8,
                misses: misses
            )
            showing = merged.items
            misses = merged.misses
        }

        XCTAssertEqual(showing.map(\.id), ["a", "b"])
    }

    func testAMissedTitleThatComesBackStopsAging() {
        let showing = [item("a"), item("flaky")]
        let firstMiss = HeroLiveMerge.merge(
            showing: showing,
            fresh: [item("a")],
            limit: 8
        )
        XCTAssertEqual(firstMiss.misses["flaky"], 1)

        let recovered = HeroLiveMerge.merge(
            showing: firstMiss.items,
            fresh: [item("a"), item("flaky")],
            limit: 8,
            misses: firstMiss.misses
        )

        XCTAssertNil(recovered.misses["flaky"])
        XCTAssertEqual(recovered.items.map(\.id), ["a", "flaky"])
    }

    func testTheSlideTheViewerIsLookingAtOutlivesTheOrdinaryGrace() {
        var showing = [item("watching"), item("a")]
        var misses: [String: Int] = [:]
        for _ in 0..<HeroLiveMerge.retentionGrace {
            let merged = HeroLiveMerge.merge(
                showing: showing,
                fresh: [item("a")],
                limit: 8,
                pinnedItemIDs: ["watching"],
                misses: misses
            )
            showing = merged.items
            misses = merged.misses
        }

        XCTAssertEqual(showing.map(\.id), ["watching", "a"])
    }

    func testEvenTheFrontedSlideEventuallyGoes() {
        var showing = [item("watching"), item("a")]
        var misses: [String: Int] = [:]
        for _ in 0...(HeroLiveMerge.retentionGrace + HeroLiveMerge.pinnedDeferralLimit) {
            let merged = HeroLiveMerge.merge(
                showing: showing,
                fresh: [item("a")],
                limit: 8,
                pinnedItemIDs: ["watching"],
                misses: misses
            )
            showing = merged.items
            misses = merged.misses
        }

        XCTAssertEqual(showing.map(\.id), ["a"])
    }

    func testAOneSlideCarouselStillTakesFreshTitles() {
        var showing = [item("stale")]
        var misses: [String: Int] = [:]
        for _ in 0...(HeroLiveMerge.retentionGrace + HeroLiveMerge.pinnedDeferralLimit) {
            let merged = HeroLiveMerge.merge(
                showing: showing,
                fresh: [item("fresh")],
                limit: 1,
                pinnedItemIDs: Set(showing.map(\.id)),
                misses: misses
            )
            showing = merged.items
            misses = merged.misses
        }

        XCTAssertEqual(showing.map(\.id), ["fresh"])
    }

    func testASwipeInFlightKeepsBothOfItsSlides() {
        var episode = item("ep-1", title: "Chapter One", kind: .episode)
        episode.seriesID = "show-9"
        episode.parentTitle = "The Show"
        let series = item("show-9", title: "The Show", kind: .series)

        let merged = HeroLiveMerge.merge(
            showing: [series, episode],
            fresh: [series],
            limit: 8,
            pinnedItemIDs: ["show-9", "ep-1"]
        )

        XCTAssertEqual(merged.items.map(\.id), ["show-9", "ep-1"])
        XCTAssertTrue(merged.retired.isEmpty)
    }

    func testALoweredCapNeverAdmitsATitleItIsAboutToDrop() {
        let showing = ["a", "b", "c", "d", "e"].map { item($0) }
        let fresh = [item("a"), item("b"), item("c"), item("x")]

        let merged = HeroLiveMerge.merge(showing: showing, fresh: fresh, limit: 3)

        XCTAssertEqual(merged.items.map(\.id), ["a", "b", "c"])
        XCTAssertTrue(
            Set(merged.admitted).isDisjoint(with: Set(merged.retired)),
            "an id cannot be both admitted and retired"
        )
        XCTAssertTrue(merged.admitted.isEmpty)
    }

    // MARK: - Bounds

    func testALoweredCarouselSizeTrimsTheCarousel() {
        let showing = (1...5).map { item("i\($0)") }
        let fresh = (1...5).map { item("i\($0)") }

        let merged = HeroLiveMerge.merge(showing: showing, fresh: fresh, limit: 2)

        XCTAssertEqual(merged.items.map(\.id), ["i1", "i2"])
        XCTAssertEqual(merged.retired, ["i3", "i4", "i5"])
    }

    func testAZeroSizedCarouselHoldsNothing() {
        let merged = HeroLiveMerge.merge(
            showing: [item("a")],
            fresh: [item("b")],
            limit: 0
        )

        XCTAssertTrue(merged.items.isEmpty)
    }

    func testRepeatedIdenticalRefreshesNeverDisturbTheCarousel() {
        let fresh = (1...4).map { item("i\($0)") }
        var showing = fresh
        for _ in 0..<10 {
            let merged = HeroLiveMerge.merge(
                showing: showing,
                fresh: fresh,
                limit: 8
            )
            XCTAssertFalse(merged.changedIdentitySet)
            XCTAssertEqual(merged.items.map(\.id), showing.map(\.id))
            showing = merged.items
        }
    }

    // MARK: - Launch snapshot

    func testFirstLiveCurationReplacesTitlesLastSessionNoLongerOffers() {
        let cached = [item("cached-a"), item("cached-b")]
        let fresh = [item("fresh-a"), item("fresh-b")]

        let replaced = HeroLiveMerge.replaceLaunchSnapshot(
            showing: cached, fresh: fresh, limit: 4
        )

        XCTAssertEqual(replaced.items.map(\.id), ["fresh-a", "fresh-b"])
        XCTAssertEqual(replaced.admitted, ["fresh-a", "fresh-b"])
    }

    func testFirstLiveCurationKeepsAFrontedSlideThatIsStillOffered() {
        let cached = [item("cached-a"), item("cached-b")]
        let fresh = [item("fresh-a"), item("cached-b")]

        let replaced = HeroLiveMerge.replaceLaunchSnapshot(
            showing: cached, fresh: fresh, limit: 4, pinnedItemIDs: ["cached-b"]
        )

        XCTAssertEqual(replaced.items.map(\.id), ["cached-b", "fresh-a"],
                       "A still-valid fronted slide must not move under the viewer.")
    }

    func testFailedFirstCurationLeavesTheLaunchSnapshotAlone() {
        let cached = [item("cached-a"), item("cached-b")]

        let replaced = HeroLiveMerge.replaceLaunchSnapshot(
            showing: cached, fresh: [], limit: 4, freshIsAuthoritative: false
        )

        XCTAssertEqual(replaced.items.map(\.id), ["cached-a", "cached-b"])
        XCTAssertTrue(replaced.admitted.isEmpty)
    }

    func testConfirmedEmptyFirstCurationClearsTheLaunchSnapshot() {
        let replaced = HeroLiveMerge.replaceLaunchSnapshot(
            showing: [item("cached-a")], fresh: [], limit: 4, freshIsAuthoritative: true
        )

        XCTAssertTrue(replaced.items.isEmpty)
    }

    func testFirstLiveCurationKeepsPinnedFrontedSlideEvenWhenAbsentFromFresh() {
        let cached = [item("cached-a"), item("cached-b")]
        let fresh = [item("fresh-a"), item("fresh-b")]

        let replaced = HeroLiveMerge.replaceLaunchSnapshot(
            showing: cached, fresh: fresh, limit: 3, pinnedItemIDs: ["cached-a"]
        )

        XCTAssertEqual(replaced.items.map(\.id), ["cached-a", "fresh-a", "fresh-b"],
                       "A pinned slide already visible on screen must not vanish when fresh hero items arrive.")
    }

    func testFirstLiveCurationKeepsAllViewedSlidesInOrderAndAppendsFresh() {
        let cached = [item("cached-a"), item("cached-b"), item("cached-c")]
        let fresh = [item("fresh-a"), item("cached-b"), item("fresh-b")]

        let replaced = HeroLiveMerge.replaceLaunchSnapshot(
            showing: cached, fresh: fresh, limit: 4, pinnedItemIDs: ["cached-a", "cached-b"]
        )

        XCTAssertEqual(replaced.items.map(\.id), ["cached-a", "cached-b", "fresh-a", "fresh-b"],
                       "All viewed launch slides must remain in their original order so slide 1 does not disappear after advancing to slide 2.")
    }

    func testHeroResolutionCacheEntryRetainsValueAcrossIdentityIndexRevisionBump() {
        let scope = NSObject()
        let series = MediaItem(id: "show-1", title: "Signal", kind: .series, sourceAccountID: "acct-1")
        let episode = MediaItem(id: "ep-1", title: "Pilot", kind: .episode, seriesID: "show-1", sourceAccountID: "acct-1")
        let key1 = HeroPlaybackResolutionKey(item: series, scopeID: ObjectIdentifier(scope), identityIndexRevision: 1)
        let key2 = HeroPlaybackResolutionKey(item: series, scopeID: ObjectIdentifier(scope), identityIndexRevision: 2)
        let otherScope = HeroPlaybackResolutionKey(item: series, scopeID: ObjectIdentifier(NSObject()), identityIndexRevision: 2)

        let entry = HeroResolutionCacheEntry(key: key1, item: episode)
        XCTAssertNil(entry.value(for: key2), "Exact key lookup must still trigger background refresh on index bump.")
        XCTAssertEqual(entry.retainedValue(for: key2)?.id, "ep-1",
                       "Retained lookup must keep the resolved Play target so the button does not flicker.")
        XCTAssertNil(entry.retainedValue(for: otherScope),
                     "A different Home scope must never inherit the previous scope's Play target.")
    }
}
