import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import ProviderSilo

extension SiloProviderTests {
    func testStudioFacetAndMoviePagesStayInTheEnabledLibraryAndProfile() async throws {
        let raw = try credential(profileToken: "profile-proof").encoded()
        let http = SiloStudioHTTP { endpoint in
            XCTAssertEqual(endpoint.headers["X-Profile-Id"], "profile1")
            XCTAssertEqual(endpoint.headers["X-Profile-Token"], "profile-proof")
            XCTAssertNotNil(endpoint.headers["Authorization"])
            switch endpoint.path {
            case "/api/v2/catalog/filters/search":
                XCTAssertEqual(endpoint.method, .get)
                let parameters = endpoint.queryItems
                XCTAssertTrue(parameters.contains(.init(name: "type", value: "movie")))
                XCTAssertTrue(parameters.contains(.init(name: "facet", value: "studio")))
                XCTAssertTrue(parameters.contains(.init(name: "q", value: "Pix")))
                let library = try XCTUnwrap(parameters.first { $0.name == "library_id" }?.value)
                if library == "2" {
                    return (200, #"{"matches":[],"values":[],"has_more":false,"values_has_more":false}"#)
                }
                XCTAssertEqual(library, "1")
                return (200, """
                    {"matches":["Pixar","Pixar empty"],"values":[{"value":"Pixar","count":3},
                    {"value":"Pixar empty","count":0}],"has_more":false,"values_has_more":false}
                    """)
            case "/api/v2/catalog/query":
                XCTAssertEqual(endpoint.method, .post)
                let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(endpoint.body)) as? [String: Any])
                XCTAssertEqual(body["source"] as? String, "query")
                XCTAssertEqual(body["type"] as? String, "movie")
                XCTAssertEqual(body["library_id"] as? String, "1")
                XCTAssertNil(body["q"], "Studio membership must not depend on title search.")
                let groups = try XCTUnwrap(body["groups"] as? [[String: Any]])
                XCTAssertEqual(groups.count, 1)
                XCTAssertEqual(groups.first?["match"] as? String, "all")
                XCTAssertEqual(groups.first?["rules"] as? [[String: String]], [["field": "studio", "op": "is", "value": "Pixar"]])
                let limit = try XCTUnwrap(body["limit"] as? Int)
                let seek = try XCTUnwrap(body["seek"] as? Int)
                XCTAssertEqual(limit, 100, "The JSON query has a different limit from GET /catalog.")
                let movies = ["Cars", "Onward", "Up"]
                let slice = movies.dropFirst(seek).prefix(min(2, limit))
                let cards = slice.map { #"{"content_id":"\#($0)","type":"movie","title":"\#($0)"}"# }
                return (200, #"{"items":[\#(cards.joined(separator: ","))],"total":3,"total_exact":true,"window_cursor":"w"}"#)
            default:
                XCTFail("Unexpected request: \(endpoint.path)")
                return (404, "{}")
            }
        }
        let provider = try SiloProvider(context: context(raw), credentials: SiloCredentialStub(raw), http: http)
        let unrelated = try await provider.movieStudios(matching: "Pix", in: "2")
        XCTAssertTrue(unrelated.isEmpty)
        let studios = try await provider.movieStudios(matching: "Pix", in: "1")
        XCTAssertEqual(studios, [LibraryStudio(id: "Pixar", name: "Pixar")])
        let studio = try XCTUnwrap(studios.first)
        let first = try await provider.studioMovies(studio, in: "1", page: .init(limit: 200))
        let next = try await provider.studioMovies(studio, in: "1", page: .init(startIndex: first.endIndex, limit: 200))
        XCTAssertEqual([first.startIndex, next.startIndex], [0, 2])
        XCTAssertEqual([first.totalCount, next.totalCount], [3, 3])
        XCTAssertEqual((first.items + next.items).map(\.title), ["Cars", "Onward", "Up"])
        XCTAssertTrue((first.items + next.items).allSatisfy { $0.libraryID == "1" && $0.kind == .movie })
        XCTAssertFalse(next.hasMore)
    }

    func testUnavailableStudioFacetIsOptionalButAccessAndServerFailuresPropagate() async throws {
        let raw = try credential().encoded()
        let enumFailure = #"{"errors":[{"location":"query.facet","code":"invalid_enum"}]}"#
        let wrongField = #"{"errors":[{"location":"query.library_id","code":"invalid"}]}"#
        let cases: [(Int, String, AppError?)] = [
            (404, "{}", nil), (405, "{}", nil), (501, "{}", nil),
            (422, enumFailure, nil), (422, wrongField, .invalidResponse),
            (403, "{}", .unauthorized), (503, "{}", .invalidResponse), (429, "{}", .rateLimited(retryAfter: nil))
        ]
        for (status, body, expected) in cases {
            let http = SiloStudioHTTP { _ in (status, body) }
            let provider = try SiloProvider(context: context(raw), credentials: SiloCredentialStub(raw), http: http)
            do {
                let result = try await provider.movieStudios(matching: "Pix", in: "1")
                XCTAssertNil(expected)
                XCTAssertTrue(result.isEmpty)
            } catch let error as AppError {
                XCTAssertEqual(error, expected)
            }
        }
        let olderServer = SiloHTTPStub(["/api/v2/catalog/filters/search": #"{"matches":["Pixar"],"has_more":false}"#])
        let provider = try SiloProvider(context: context(raw), credentials: SiloCredentialStub(raw), http: olderServer)
        let result = try await provider.movieStudios(matching: "Pix", in: "1")
        XCTAssertEqual(result.map(\.name), ["Pixar"])
    }

    func testInvalidStudioMoviePagesDoNotMasqueradeAsEmptyPages() async throws {
        let raw = try credential().encoded()
        for cards in ["", #"{"content_id":"show","type":"series","title":"Show"}"#,
                      #"{"content_id":"movie","type":"movie","title":"Other","studios":["Unrelated Studio"]}"#] {
            let http = SiloHTTPStub(["/api/v2/catalog/query":
                #"{"items":[\#(cards)],"total":1,"total_exact":true,"window_cursor":"w"}"#])
            let provider = try SiloProvider(context: context(raw), credentials: SiloCredentialStub(raw), http: http)
            do {
                _ = try await provider.studioMovies(.init(id: "Pixar", name: "Pixar"), in: "1", page: .init())
                XCTFail("Expected an invalid response")
            } catch let error as AppError {
                XCTAssertEqual(error, .invalidResponse)
            }
        }
    }
}

private struct SiloStudioHTTP: HTTPClient {
    let response: @Sendable (Endpoint) throws -> (Int, String)

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let (status, body) = try response(endpoint)
        return (Data(body.utf8), try XCTUnwrap(HTTPURLResponse(
            url: baseURL, statusCode: status, httpVersion: nil, headerFields: nil
        )))
    }
}
