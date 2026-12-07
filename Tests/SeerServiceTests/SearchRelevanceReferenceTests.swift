import CoreModels
import FeatureSearchCore
import Foundation
import XCTest
@testable import SeerService

/// Opt-in, network-free replay. Supply only a public, pre-judged title corpus.
@MainActor
final class SearchRelevanceReferenceTests: XCTestCase {
    private struct Corpus: Decodable {
        let cases: [Probe]
    }

    private struct Target: Decodable {
        let title: String
        let kind: String
        let year: Int
    }

    private struct Row: Decodable {
        let id: String
        let kind: String
        let title: String
        let original: String?
        let year: Int?
        let popularity: Double?
    }

    private struct Probe: Decodable {
        let split: String
        let query: String
        let targets: [Target]
        let targetIDs: [String]?
        let rows: [Row]
        let stemRows: [Row]
        let spelling: String?
        let correctedRows: [Row]?
    }

    func testJudgedPublicCatalog() async throws {
        guard let path = ProcessInfo.processInfo.environment["PLOZZ_SEARCH_REFERENCE"] else {
            throw XCTSkip("Set PLOZZ_SEARCH_REFERENCE to a frozen, judged public catalog.")
        }
        let corpus = try JSONDecoder().decode(Corpus.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        XCTAssertFalse(corpus.cases.isEmpty)
        for probe in corpus.cases {
            let http = SeerRecordingHTTPClient()
            let store = InMemorySeerConnectionStore(connection: .init(baseURL: URL(string: "https://reference.invalid")!, apiKey: "fixture"))
            let service = SeerService(connectionStore: store, http: http)
            let query = LibrarySearchQuery(probe.query)
            var ids: [String: Int] = [:]
            func page(_ rows: [Row]) throws -> Data {
                let result = rows.map { row -> [String: Any] in
                    let id = ids[row.id] ?? (ids.count + 1)
                    ids[row.id] = id
                    var fields: [String: Any] = ["id": id, "mediaType": row.kind]
                    let movie = row.kind == "movie"
                    fields[movie ? "title" : "name"] = row.title
                    fields[movie ? "originalTitle" : "originalName"] = row.original
                    fields[movie ? "releaseDate" : "firstAirDate"] = row.year.map { "\($0)-01-01" }
                    fields["popularity"] = row.popularity
                    return fields
                }
                return try JSONSerialization.data(withJSONObject: [
                    "page": 1, "totalPages": 1, "totalResults": rows.count, "results": result
                ])
            }
            let literal = try page(probe.rows)
            http.enqueueStub(pathSuffix: "/api/v1/search", json: String(decoding: literal, as: UTF8.self))
            if query.titleWithoutYear != nil {
                http.enqueueStub(pathSuffix: "/api/v1/search", json: String(decoding: try page(probe.stemRows), as: UTF8.self))
            } else if let rows = probe.correctedRows {
                http.enqueueStub(pathSuffix: "/api/v1/search", json: String(decoding: try page(rows), as: UTF8.self))
            }
            func mapped(_ data: Data) throws -> [MediaItem] {
                SeerMapper.mediaItems(from: try JSONDecoder().decode(SeerDiscoverPage.self, from: data))
            }
            let raw = try mapped(literal)
            // Exercise the same literal-first coordinator and device dictionary as
            // the app. A frozen page is evidence only for its actual request term.
            let model = SearchViewModel(accounts: [], debounceMilliseconds: 0, seerSearch: { term in
                guard term == probe.query || term == probe.spelling else {
                    XCTFail("No frozen response for \(term)"); throw AppError.notFound
                }
                return try await service.searchWithPeople(term)
            })
            model.query = probe.query
            await model.search()
            let ranked = model.state.value?.first?.items ?? []
            let terms = http.sent.map { $0.queryItems.first { $0.name == "query" }?.value }
            XCTAssertEqual(terms.first, probe.query)
            XCTAssertTrue(terms.count == 1 || (terms.count == 2 && (terms.last == query.titleWithoutYear || terms.last == probe.spelling)))
            func positions(_ items: [MediaItem]) -> [Int] {
                if let targetIDs = probe.targetIDs {
                    return targetIDs.map { id in
                        items.firstIndex { item in ids[id].map(String.init) == item.providerIDs["Tmdb"] }.map { $0 + 1 } ?? 0
                    }
                }
                return probe.targets.map { target in
                    items.firstIndex { item in
                        item.title.caseInsensitiveCompare(target.title) == .orderedSame
                            && item.kind == (target.kind == "movie" ? .movie : .series) && item.productionYear == target.year
                    }.map { $0 + 1 } ?? 0
                }
            }
            func rank(_ items: [MediaItem]) -> Int {
                positions(items).filter { $0 > 0 }.min() ?? 0
            }
            let scores = probe.rows.reduce(into: [String: Double]()) { result, row in
                if let id = ids[row.id], let score = row.popularity {
                    result[SeerMapper.itemID(tmdbID: id, kind: row.kind == "movie" ? .movie : .series)] = score
                }
            }
            var yearPool = raw
            if terms.count == 2, query.titleWithoutYear != nil {
                var seen = Set(raw.map(\.id))
                yearPool += try mapped(page(probe.stemRows)).filter { query.matchesExplicitYear($0) && seen.insert($0.id).inserted }
            }
            let entry: [String: Any] = [
                "split": probe.split, "query": probe.query, "raw": rank(raw),
                "textOnly": rank(query.ranked(raw)), "current": rank(ranked),
                "tieOnly": rank(query.ranked(raw, popularityByID: scores)), "yearOnly": rank(query.ranked(yearPool)),
                "popularityOnly": rank(try mapped(page(probe.rows.sorted { ($0.popularity ?? 0) > ($1.popularity ?? 0) }))),
                "beforePositions": positions(query.ranked(raw)), "afterPositions": positions(ranked),
                "returned": ranked.count, "requests": terms.count
            ]
            let data = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])
            print("SEARCH_JUDGED \(String(decoding: data, as: UTF8.self))")
        }
    }
}
