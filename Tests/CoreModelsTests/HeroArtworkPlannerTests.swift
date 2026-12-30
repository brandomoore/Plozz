import XCTest
@testable import CoreModels

final class HeroArtworkPlannerTests: XCTestCase {

    private func ref(_ name: String) -> ArtworkReference {
        .remote(URL(string: "https://art.example/\(name).jpg")!)
    }

    private func candidate(
        _ name: String,
        origin: HeroArtworkOrigin = .server,
        text: HeroArtworkTextPresence = .unknown,
        score: Double = 0
    ) -> HeroArtworkCandidate {
        HeroArtworkCandidate(reference: ref(name), origin: origin, text: text, score: score)
    }

    private func chosen(_ selections: [ArtworkSelection], _ placement: ArtworkPlacement) -> ArtworkReference? {
        selections.first { $0.placement == placement }?.references.first
    }

    // MARK: The guarantee

    func testTheTwoHeroesNeverShareAPictureWhenThereAreTwo() {
        let plan = HeroArtworkPlanner.selections(for: [candidate("a"), candidate("b")])
        let home = chosen(plan, .homeHero)
        let detail = chosen(plan, .detailBackdrop)
        XCTAssertEqual(home, ref("a"))
        XCTAssertEqual(detail, ref("b"))
        XCTAssertNotEqual(home, detail)
    }

    func testDistinctForEveryPoolOfTwoOrMore() {
        let pool = (0..<6).map { candidate("img\($0)", score: Double(6 - $0)) }
        for size in 2...pool.count {
            let plan = HeroArtworkPlanner.selections(for: Array(pool.prefix(size)))
            XCTAssertNotEqual(
                chosen(plan, .homeHero),
                chosen(plan, .detailBackdrop),
                "pool of \(size) put the same picture on both screens"
            )
        }
    }

    func testASinglePictureIsGivenToBothRatherThanInvented() {
        let plan = HeroArtworkPlanner.selections(for: [candidate("only")])
        XCTAssertEqual(chosen(plan, .homeHero), ref("only"))
        XCTAssertEqual(chosen(plan, .detailBackdrop), ref("only"))
    }

    func testADuplicateURLCannotFillBothSlots() {
        let plan = HeroArtworkPlanner.selections(for: [
            candidate("a"),
            candidate("a", origin: .external)
        ])
        XCTAssertEqual(chosen(plan, .homeHero), chosen(plan, .detailBackdrop))
        XCTAssertEqual(plan.first { $0.placement == .homeHero }?.references.count, 1)
    }

    func testAnEmptyPoolSaysNothing() {
        XCTAssertTrue(HeroArtworkPlanner.selections(for: []).isEmpty)
    }

    // MARK: The hierarchy

    func testTextlessArtIsPreferredForHomeEvenAtALowerScore() {
        let plan = HeroArtworkPlanner.selections(for: [
            candidate("titled", text: .titled, score: 100),
            candidate("serverish", text: .unknown, score: 50),
            candidate("clean", text: .textless, score: 0)
        ])
        XCTAssertEqual(chosen(plan, .homeHero), ref("clean"))
    }

    func testKnownTitledArtSinksBelowUnknown() {
        let ranked = HeroArtworkPlanner.rank([
            candidate("titled", text: .titled, score: 100),
            candidate("unknown", text: .unknown, score: 0)
        ])
        XCTAssertEqual(ranked.map(\.reference), [ref("unknown"), ref("titled")])
    }

    func testScoreOrdersWithinATier() {
        let ranked = HeroArtworkPlanner.rank([
            candidate("third", score: -2),
            candidate("first", score: 5),
            candidate("second", score: 1)
        ])
        XCTAssertEqual(ranked.map(\.reference), [ref("first"), ref("second"), ref("third")])
    }

    func testEqualCandidatesKeepTheirSuppliedOrder() {
        let names = (0..<12).map { "img\($0)" }
        let ranked = HeroArtworkPlanner.rank(names.map { candidate($0) })
        XCTAssertEqual(ranked.map(\.reference), names.map(ref))
    }

    // MARK: Source diversity

    func testDetailPrefersADifferentSourceThanHome() {
        let plan = HeroArtworkPlanner.selections(for: [
            candidate("server1", origin: .server, score: 10),
            candidate("server2", origin: .server, score: 9),
            candidate("tmdb", origin: .external, score: 1)
        ])
        XCTAssertEqual(chosen(plan, .homeHero), ref("server1"))
        XCTAssertEqual(chosen(plan, .detailBackdrop), ref("tmdb"))
    }

    func testASingleSourceStillYieldsTwoDifferentPictures() {
        let plan = HeroArtworkPlanner.selections(for: [
            candidate("server1", origin: .server, score: 10),
            candidate("server2", origin: .server, score: 9)
        ])
        XCTAssertEqual(chosen(plan, .homeHero), ref("server1"))
        XCTAssertEqual(chosen(plan, .detailBackdrop), ref("server2"))
    }

    // MARK: Ladders

    func testEachPlacementCarriesTheWholePoolAsAFallbackLadder() {
        let plan = HeroArtworkPlanner.selections(for: [
            candidate("a", score: 3),
            candidate("b", score: 2),
            candidate("c", score: 1)
        ])
        let home = plan.first { $0.placement == .homeHero }?.references
        let detail = plan.first { $0.placement == .detailBackdrop }?.references
        XCTAssertEqual(home, [ref("a"), ref("b"), ref("c")])
        XCTAssertEqual(detail, [ref("b"), ref("a"), ref("c")])
    }

    func testLibrarySelectionSurvivesListingToDetailEnrichment() throws {
        let selected = try XCTUnwrap(URL(string: "https://server.example/selected.jpg"))
        let alternative = ref("alternative")
        let listing = MediaItem(
            id: "movie", title: "Movie", kind: .movie, heroBackdropURL: selected
        )
        var detail = listing
        detail.artworkSelections = HeroArtworkPlanner.selections(for: [
            .init(reference: .remote(selected), origin: .server, score: 1),
            .init(reference: alternative, origin: .server)
        ])

        XCTAssertEqual(detail.artworkReferences(for: .detailBackdrop).first, alternative)
        for item in [listing, detail] {
            for placement in [ArtworkPlacement.homeHero, .detailBackdrop] {
                XCTAssertEqual(
                    item.artworkReferences(for: placement, preferringLibrarySelection: true).first,
                    .remote(selected)
                )
            }
        }
        XCTAssertEqual(
            detail.artworkReferences(for: .detailBackdrop, preferringLibrarySelection: true),
            [.remote(selected), alternative],
            "Other images stay available when the server-selected backdrop fails."
        )
        XCTAssertEqual(detail.artworkReferences(for: .detailBackdrop).first, alternative)
    }
}

/// A Jellyfin episode can have Primary and Thumb images but no backdrop of its own.
final class DetailBackdropLadderTests: XCTestCase {

    private let poster = URL(string: "https://art.example/poster.jpg")!
    private let seriesArt = URL(string: "https://art.example/series-backdrop.jpg")!

    private func item(
        poster: URL? = nil,
        backdrop: URL? = nil,
        hero: URL? = nil,
        fallback: URL? = nil
    ) -> MediaItem {
        MediaItem(
            id: "i1",
            title: "Show",
            kind: .episode,
            posterURL: poster,
            backdropURL: backdrop,
            heroBackdropURL: hero,
            fallbackArtworkURL: fallback
        )
    }

    func testAnEpisodeWithOnlyParentArtStillHasABackdropToDraw() {
        let refs = item(poster: poster, fallback: seriesArt)
            .artworkReferences(for: .detailBackdrop)
        XCTAssertEqual(refs, [.remote(seriesArt)])
    }

    func testTheItemsOwnBackdropsStillComeFirst() {
        let own = URL(string: "https://art.example/own.jpg")!
        let refs = item(backdrop: own, fallback: seriesArt)
            .artworkReferences(for: .detailBackdrop)
        XCTAssertEqual(refs, [.remote(own), .remote(seriesArt)])
    }

    func testAPosterIsStillNeverUsedAsABackdrop() {
        let refs = item(poster: poster, fallback: poster)
            .artworkReferences(for: .detailBackdrop)
        XCTAssertTrue(refs.isEmpty, "a poster must not be stretched behind the hero")
    }

    func testHomeHeroLadderIsUnchanged() {
        let refs = item(poster: poster, fallback: seriesArt)
            .artworkReferences(for: .homeHero)
        XCTAssertEqual(refs, [.remote(seriesArt)])
    }
}
