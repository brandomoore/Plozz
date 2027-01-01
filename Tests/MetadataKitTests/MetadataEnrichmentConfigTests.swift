import XCTest
import CoreModels
@testable import MetadataKit

final class MetadataEnrichmentConfigTests: XCTestCase {
    private func makeQuery(_ type: ContentType) -> MetadataQuery {
        MetadataQuery(
            contentType: type,
            kind: type == .movie ? .movie : .series,
            title: "Test",
            alternateTitle: nil,
            year: 2020,
            seasonNumber: nil,
            episodeNumber: nil,
            animeIDs: AnimeIDs(),
            providerIDs: [:]
        )
    }

    func testDefaultPolicyOrdersMoviePoster() {
        let config = MetadataEnrichmentConfig()
        let order = config.orderedSources(for: .posterURL, query: makeQuery(.movie))
        XCTAssertEqual(order.first, .tmdb)
        XCTAssertTrue(order.contains(.tvdb))
    }

    /// TMDb leads every artwork chain, anime posters included; AniList and Kitsu remain the fallbacks.
    func testDefaultPolicyOrdersAnimePosterTMDbFirstWithAniListFallback() {
        let config = MetadataEnrichmentConfig()
        let order = config.orderedSources(for: .posterURL, query: makeQuery(.anime))
        XCTAssertEqual(Array(order.prefix(3)), [.tmdb, .anilist, .kitsu])
    }

    func testHomeHeroAndDetailBackdropShareTheHeroChain() {
        let config = MetadataEnrichmentConfig()
        let query = makeQuery(.tvShow)
        let hero = config.orderedSources(for: .homeHero, query: query)
        let detail = config.orderedSources(for: .detailBackdrop, query: query)
        let backdrop = config.orderedSources(for: .backdropURL, query: query)
        XCTAssertEqual(hero, detail)
        XCTAssertEqual(hero, backdrop)
        XCTAssertEqual(hero.first, .tmdb, "TV hero chain leads with TMDb backdrop")
    }

    func testDisabledRoleRemovesSourceEverywhere() {
        let config = MetadataEnrichmentConfig(disabledSources: [.tmdb])
        let order = config.orderedSources(for: .posterURL, query: makeQuery(.movie))
        XCTAssertFalse(order.contains(.tmdb))
    }

    func testUnruledFieldFallsBackToBaseOrder() {
        let config = MetadataEnrichmentConfig()
        let order = config.orderedSources(for: .providerID("Imdb"), query: makeQuery(.tvShow))
        XCTAssertEqual(order.first, MetadataEnrichmentConfig.defaultBaseOrder.first)
    }

    func testParseDisabledSourcesToleratesWhitespaceAndBadTokens() {
        let disabled = MetadataEnrichmentConfig.parseDisabledSources("tmdb:disabled, wikipedia : secondary ,garbage,tvdb:nope")
        XCTAssertTrue(disabled.contains(.tmdb))
        XCTAssertFalse(disabled.contains(.wikipedia), "Only 'disabled' removes a source")
        XCTAssertFalse(disabled.contains(MetadataSource(rawValue: "garbage")))
        XCTAssertFalse(disabled.contains(.tvdb), "An unknown role value leaves the source enabled")
    }
}
