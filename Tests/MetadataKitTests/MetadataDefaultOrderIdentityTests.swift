import XCTest
import CoreModels
@testable import MetadataKit

final class MetadataDefaultOrderIdentityTests: XCTestCase {
    private let baseOrder = MetadataEnrichmentConfig.defaultBaseOrder

    private func ruled(field: MetadataField, type: ContentType) -> [MetadataSource] {
        switch (field, type) {
        case (.backdropURL, .anime), (.homeHero, .anime), (.detailBackdrop, .anime), (.banner, .anime): return [.tmdb, .anilist, .kitsu]
        case (.backdropURL, .tvShow), (.homeHero, .tvShow), (.detailBackdrop, .tvShow), (.banner, .tvShow): return [.tmdb, .tvdb, .wikidata, .wikipedia]
        case (.backdropURL, .movie), (.homeHero, .movie), (.detailBackdrop, .movie), (.banner, .movie): return [.tmdb, .tvdb, .wikidata, .wikipedia]
        case (.backdropURL, .unknown), (.homeHero, .unknown), (.detailBackdrop, .unknown), (.banner, .unknown): return [.tmdb, .tvdb, .wikidata, .wikipedia]
        case (.posterURL, .anime), (.seasonPoster, .anime): return [.tmdb, .anilist, .kitsu]
        case (.posterURL, .tvShow), (.seasonPoster, .tvShow): return [.tmdb, .tvmaze, .tvdb, .wikidata, .wikipedia]
        case (.posterURL, .movie), (.seasonPoster, .movie): return [.tmdb, .tvdb, .wikidata, .wikipedia]
        case (.posterURL, .unknown), (.seasonPoster, .unknown): return [.tmdb, .tvdb, .wikidata, .wikipedia]
        case (.episodeThumbnail, .anime): return [.tmdb]
        case (.episodeThumbnail, .tvShow): return [.tmdb, .tvmaze]
        case (.episodeThumbnail, .movie): return [.tmdb]
        case (.episodeThumbnail, .unknown): return [.tmdb]
        case (.logoURL, .anime): return [.tmdb, .wikidata, .wikipedia]
        case (.logoURL, .tvShow): return [.tmdb, .wikidata, .wikipedia]
        case (.logoURL, .movie): return [.tmdb, .wikidata, .wikipedia]
        case (.logoURL, .unknown): return [.tmdb, .wikidata, .wikipedia]
        case (.overview, .anime): return [.wikipedia]
        case (.overview, .movie): return [.wikipedia]
        case (.overview, .tvShow): return [.tvmaze]
        case (.overview, .unknown): return [.wikipedia]
        case (.overview, .music): return []
        case (.nextAiringEpisode, .anime): return [.anilist, .tvdb, .tvmaze]
        case (.nextAiringEpisode, .tvShow): return [.tvdb, .tvmaze]
        case (.nextAiringEpisode, .unknown): return [.tvdb, .tvmaze]
        case (.nextAiringEpisode, .movie): return []
        default: return []
        }
    }

    private func expected(field: MetadataField, type: ContentType) -> [MetadataSource] {
        var seen: Set<MetadataSource> = []
        var out: [MetadataSource] = []
        for s in ruled(field: field, type: type) + baseOrder where seen.insert(s).inserted {
            out.append(s)
        }
        return out
    }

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

    func testDefaultConfigMatchesPolicyForEveryFieldAndKind() {
        let config = MetadataEnrichmentConfig()
        XCTAssertFalse(config.usesGlobalOrder)

        let fields: [MetadataField] = [
            .backdropURL, .homeHero, .detailBackdrop, .banner,
            .posterURL, .seasonPoster, .episodeThumbnail, .logoURL,
            .overview, .nextAiringEpisode,
            .title, .genres, .taglines, .ratings, .providerID("Imdb"),
        ]
        let types: [ContentType] = [.movie, .tvShow, .anime, .unknown, .music]

        for type in types {
            let query = makeQuery(type)
            for field in fields {
                let actual = config.orderedSources(for: field, query: query)
                XCTAssertEqual(
                    actual, expected(field: field, type: type),
                    "default order changed for \(field.rawValue) / \(type.rawValue)"
                )
            }
        }
    }

    func testResolvedDefaultMergedWithEmptyOverrideIsIdentical() {
        let base = MetadataEnrichmentConfig()
        let merged = base.merged(withUserOverrides: .default)
        let query = makeQuery(.tvShow)
        for field in [MetadataField.backdropURL, .posterURL, .overview, .title] {
            XCTAssertEqual(
                merged.orderedSources(for: field, query: query),
                base.orderedSources(for: field, query: query)
            )
        }
    }

    func testConcreteKnownOrderings() {
        let config = MetadataEnrichmentConfig()
        XCTAssertEqual(
            config.orderedSources(for: .posterURL, query: makeQuery(.movie)),
            [.tmdb, .tvdb, .wikidata, .wikipedia, .anilist, .tvmaze, .kitsu, .omdb, .deezer, .musicbrainz, .fanart]
        )
        // Untagged TMDb backdrops reliably omit text, while untagged TheTVDB backdrops can
        // include a wordmark that duplicates the hero logo.
        XCTAssertEqual(
            config.orderedSources(for: .backdropURL, query: makeQuery(.tvShow)),
            [.tmdb, .tvdb, .wikidata, .wikipedia, .anilist, .tvmaze, .kitsu, .omdb, .deezer, .musicbrainz, .fanart]
        )
        XCTAssertEqual(
            config.orderedSources(for: .posterURL, query: makeQuery(.anime)),
            [.tmdb, .anilist, .kitsu, .tvdb, .tvmaze, .wikidata, .wikipedia, .omdb, .deezer, .musicbrainz, .fanart]
        )
    }
}
