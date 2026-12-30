import CoreModels
@testable import MetadataKit
@testable import TestSupportNetworking
import XCTest

final class FanartArtworkProviderTests: XCTestCase {
    func testMovieArtworkSharesOneRequestAndRanksLanguageBeforeResolution() async {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/v3/movies/42", json: """
        {"name":"Example","tmdb_id":"42",
         "hdmovielogo":[{"url":"https://assets.fanart.tv/en.png","lang":"en"}],
         "movielogo":[{"url":"https://assets.fanart.tv/fr.png","lang":"fr"}],
         "movieposter":[{"url":"https://assets.fanart.tv/poster.jpg","lang":"fr"}],
         "moviebackground":[{"url":"https://assets.fanart.tv/wide.jpg","lang":"00"}]}
        """)
        let provider = FanartArtworkProvider(http: http, project: "project", personal: { "personal" })
        let query = MetadataQuery(MediaItem(id: "m", title: "Example", kind: .movie, providerIDs: ["Tmdb": "42"]))
            .forArtworkLanguage("fr-CA")
        for (kind, expected) in [(ArtworkKind.logo, "fr.png"), (.poster, "poster.jpg"), (.hero, "wide.jpg")] {
            let answer = await provider.artworkURL(kind, for: query)
            XCTAssertEqual(answer?.lastPathComponent, expected)
        }
        XCTAssertEqual(http.sentPaths, ["/v3/movies/42"])
        XCTAssertEqual(http.sent.first?.headers["api-key"], "project")
        XCTAssertEqual(http.sent.first?.headers["client-key"], "personal")
        XCTAssertEqual(http.sent.first?.queryItems, [])
    }

    func testEpisodeUsesOnlyParentTVDBAndBacksOffAcrossTitles() async {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/v3/tv/7", json: "{}", status: 429)
        let provider = FanartArtworkProvider(http: http, project: "project", personal: { nil })
        for ids in [["Tvdb": "1"], ["Tvdb": "1", "SeriesTvdb": "7"], ["SeriesTvdb": "8"]] {
            let query = MetadataQuery(MediaItem(id: "e", title: "Episode", kind: .episode, providerIDs: ids))
            let answer = await provider.artworkURL(.logo, for: query)
            XCTAssertNil(answer)
        }
        XCTAssertEqual(http.sentPaths, ["/v3/tv/7"])
        XCTAssertNil(http.sent.first?.headers["client-key"])
    }
}
