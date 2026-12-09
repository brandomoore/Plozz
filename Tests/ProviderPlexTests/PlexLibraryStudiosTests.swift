import CoreModels
import XCTest
@testable import ProviderPlex

final class PlexLibraryStudiosTests: XCTestCase {
    private let facet = "/library/sections/2/studio"
    private let movies = "/library/sections/2/all"

    private func provider(_ http: StubHTTPClient) -> PlexProvider {
        PlexProvider(session: UserSession(
            server: .init(id: "s", name: "Library", baseURL: URL(string: "https://plex.test")!, provider: .plex),
            userID: "managed", userName: "Viewer", deviceID: "d", accessToken: "scoped-token"
        ), http: http)
    }

    func testPagedPrefixFacetIsNotProofAndExactFilterUsesCreditedTitle() async throws {
        let http = StubHTTPClient()
        http.stubSequence(pathSuffix: facet, jsons: [
            """
            {"MediaContainer":{"size":2,"totalSize":3,"offset":0,"Directory":[
              {"key":"Pix","title":"Pix"},{"key":"Other","title":"Other"}]}}
            """,
            """
            {"MediaContainer":{"size":1,"totalSize":3,"offset":2,"Directory":[
              {"key":"Pix%2520%2526%2520Co.","title":"Pix & Co."}]}}
            """
        ])
        http.stubSequence(pathSuffix: movies, jsons: [
            """
            {"MediaContainer":{"size":1,"totalSize":99,"offset":0,"librarySectionID":2,"Metadata":[
              {"ratingKey":"1","title":"Ignored studio filter","type":"movie","studio":"Pixar"}]}}
            """,
            """
            {"MediaContainer":{"size":1,"totalSize":2,"offset":0,"librarySectionID":2,"Metadata":[
              {"ratingKey":"2","title":"Verified","type":"movie","studio":"Pix & Co."}]}}
            """
        ])
        let matches = try await provider(http).movieStudios(matching: "  Pix ", in: "2")
        XCTAssertEqual(matches, [.init(id: "Pix & Co.", name: "Pix & Co.")])
        XCTAssertEqual(http.sentPaths, [facet, movies, facet, movies])
        XCTAssertEqual(http.sentHeaders.map { $0["X-Plex-Container-Start"] }, ["0", "0", "2", "0"])
        XCTAssertEqual(http.sentHeaders.map { $0["X-Plex-Container-Size"] }, ["8", "1", "8", "1"])
        XCTAssertTrue(http.sentHeaders.allSatisfy { $0["X-Plex-Token"] == "scoped-token" })
        let names = try XCTUnwrap(http.queryItems(forPathSuffix: facet))
        XCTAssertTrue(names.contains(.init(name: "studio<", value: "Pix")))
        let proof = try XCTUnwrap(http.queryItems(forPathSuffix: movies))
        XCTAssertTrue(proof.contains(.init(name: "studio=", value: "Pix & Co.")))
        XCTAssertTrue(proof.contains(.init(name: "type", value: "1")))
        XCTAssertFalse(http.sentQueryItems.joined().contains { $0.name == "studio*" || $0.name.hasPrefix("X-Plex-Container-") })
    }

    func testBrowseValidatesSectionAtBothLevelsAndStopsAtBroadenedPage() async throws {
        let http = StubHTTPClient()
        http.stubSequence(pathSuffix: movies, jsons: [
            """
            {"MediaContainer":{"size":1,"totalSize":7,"offset":0,"librarySectionID":2,"Metadata":[
              {"ratingKey":"1","type":"movie","title":"One","studio":"Pix"}]}}
            """,
            """
            {"MediaContainer":{"size":4,"totalSize":7,"offset":1,"librarySectionID":2,"Metadata":[
              {"ratingKey":"2","type":"movie","title":"Two","studio":"Pix","librarySectionID":2},
              {"ratingKey":"3","type":"movie","title":"Another section","studio":"Pix","librarySectionID":1},
              {"ratingKey":"4","type":"show","title":"Show","studio":"Pix"},
              {"ratingKey":"5","type":"movie","title":"Another studio","studio":"Pixar"}]}}
            """,
            """
            {"MediaContainer":{"size":1,"totalSize":1,"offset":0,"Metadata":[
              {"ratingKey":"6","type":"movie","title":"No section evidence","studio":"Pix"}]}}
            """
        ])
        let provider = self.provider(http)
        let studio = LibraryStudio(id: "Pix", name: "Pix")
        let first = try await provider.studioMovies(studio, in: "2", page: .init(limit: 4))
        XCTAssertTrue(first.hasMore)
        XCTAssertEqual(first.items.first?.libraryID, "2")
        let second = try await provider.studioMovies(studio, in: "2", page: .init(startIndex: first.endIndex, limit: 4))
        XCTAssertEqual(second.items.map(\.id), ["2"])
        XCTAssertEqual(second.items.first?.kind, .movie)
        XCTAssertEqual(second.items.first?.libraryID, "2")
        XCTAssertEqual(second.startIndex, 1)
        XCTAssertEqual(second.totalCount, 2)
        XCTAssertFalse(second.hasMore)
        let unscoped = try await provider.studioMovies(studio, in: "2", page: .init())
        XCTAssertTrue(unscoped.items.isEmpty)
        XCTAssertFalse(unscoped.hasMore)
        XCTAssertTrue(http.sentQueryItems.allSatisfy { $0.contains(.init(name: "sort", value: "titleSort:asc,id:asc")) })
    }

    func testIgnoredOffsetAndNonadvancingPageAreInvalid() async throws {
        let http = StubHTTPClient()
        http.stubSequence(pathSuffix: movies, jsons: [
            #"{"MediaContainer":{"size":0,"totalSize":0,"offset":0}}"#,
            #"{"MediaContainer":{"size":0,"totalSize":12,"offset":4}}"#
        ])
        let provider = self.provider(http)
        for _ in 0..<2 {
            do {
                _ = try await provider.studioMovies(.init(id: "Pix", name: "Pix"), in: "2", page: .init(startIndex: 4))
                XCTFail("Unsafe page must not be consumed")
            } catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
        }
    }

    func testUnsupportedFacetIsEmptyButDeniedProofAndCancellationPropagate() async throws {
        let unsupported = StubHTTPClient()
        unsupported.stub(pathSuffix: facet, json: "{}", status: 404)
        let absent = try await provider(unsupported).movieStudios(matching: "Pix", in: "2")
        XCTAssertTrue(absent.isEmpty)

        let http = StubHTTPClient()
        http.stub(pathSuffix: facet, json: #"{"MediaContainer":{"size":1,"totalSize":1,"offset":0,"Directory":[{"title":"Pix"}]}}"#)
        http.stub(pathSuffix: movies, json: "{}", status: 403)
        let provider = self.provider(http)
        do {
            _ = try await provider.movieStudios(matching: "Pix", in: "2")
            XCTFail("Denied movie proof must propagate")
        } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await provider.movieStudios(matching: "Pix", in: "2")
        }
        do { _ = try await cancelled.value; XCTFail("Cancelled lookup must throw") } catch is CancellationError {}
        XCTAssertEqual(http.sentPaths, [facet, movies])
    }
}
