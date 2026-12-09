import CoreModels
import XCTest
@testable import ProviderJellyfin

final class JellyfinLibraryStudiosTests: XCTestCase {
    private let moviePath = "/Users/u/Items"

    private func provider(_ kind: ProviderKind, _ http: StubHTTPClient) -> JellyfinProvider {
        JellyfinProvider(session: UserSession(
            server: .init(id: "s", name: "Library", baseURL: URL(string: "https://media.test")!, provider: kind),
            userID: "u", userName: "Viewer", deviceID: "d", accessToken: "fixture"
        ), http: http)
    }

    func testDiscoveryRequiresScopedMovieWithExactStudioIdentityOnBothServers() async throws {
        for kind: ProviderKind in [.jellyfin, .emby] {
            let http = StubHTTPClient()
            let id = kind == .emby ? "9007199254740993" : "studio-id"
            let creditID = kind == .emby ? id : "\"\(id)\""
            http.stub(pathSuffix: "/Studios", json: """
            {"Items":[{"Id":"hidden","Name":"Pix Secret","Type":"Studio"},
                      {"Id":"\(id)","Name":"Pixar","Type":"Studio"},
                      {"Id":"other","Name":"Happy Pictures","Type":"Studio"}],"TotalRecordCount":3}
            """)
            http.stub(pathSuffix: moviePath, requiring: [.init(name: "StudioIds", value: "hidden")], json: """
            {"Items":[{"Id":"h","Name":"Hidden","Type":"Movie","ParentId":"nested",
              "Studios":[{"Id":"hidden","Name":"Pix Secret"}]}],"TotalRecordCount":1}
            """)
            http.stub(pathSuffix: "/Items/h/Ancestors", json: #"[{"Id":"disabled-library"}]"#)
            http.stub(pathSuffix: moviePath, requiring: [.init(name: "StudioIds", value: id)], json: """
            {"Items":[{"Id":"m","Name":"Movie","Type":"Movie","ParentId":"folder",
              "Studios":[{"Id":\(creditID),"Name":"Pixar"}]}],"TotalRecordCount":9}
            """)
            http.stub(pathSuffix: "/Items/m/Ancestors", json: #"[{"Id":"movies","Type":"CollectionFolder"}]"#)

            let matches = try await provider(kind, http).movieStudios(matching: "  PiX ", in: "movies")
            XCTAssertEqual(matches, [.init(id: id, name: "Pixar")])
            let names = try XCTUnwrap(http.queryItems(forPathSuffix: "/Studios"))
            XCTAssertTrue(names.contains(.init(name: "UserId", value: "u")))
            XCTAssertTrue(names.contains(.init(name: "SearchTerm", value: "PiX")))
            XCTAssertTrue(names.contains(.init(name: "NameStartsWith", value: "PiX")))
            XCTAssertTrue(names.contains(.init(name: "ParentId", value: "movies")))
            let proofs = zip(http.sentPaths, http.sentQueryItems).filter { $0.0 == moviePath }
            XCTAssertEqual(proofs.count, 2)
            for (_, proof) in proofs {
                for (key, value) in [("ParentId", "movies"), ("Recursive", "true"), ("IncludeItemTypes", "Movie"), ("Limit", "1")] {
                    XCTAssertTrue(proof.contains(.init(name: key, value: value)))
                }
            }
            XCTAssertEqual(http.queryItems(forPathSuffix: "/Items/m/Ancestors"), [.init(name: "UserId", value: "u")])
        }
    }

    func testEmbyPagesPastUnrelatedNamesDespiteZeroFacetTotal() async throws {
        let http = StubHTTPClient()
        let unrelated = (0..<8).map { #"{"Id":\#($0),"Name":"Other","Type":"Studio"}"# }.joined(separator: ",")
        http.stub(pathSuffix: "/Studios", requiring: [.init(name: "StartIndex", value: "0")],
                  json: #"{"Items":[\#(unrelated)],"TotalRecordCount":0}"#)
        http.stub(pathSuffix: "/Studios", requiring: [.init(name: "StartIndex", value: "8")],
                  json: #"{"Items":[{"Id":42,"Name":"Pixar","Type":"Studio"}],"TotalRecordCount":0}"#)
        http.stub(pathSuffix: moviePath, json: """
        {"Items":[{"Id":"m","Name":"Movie","Type":"Movie","ParentId":"movies",
          "Studios":[{"Id":"42","Name":"Pixar"}]}],"TotalRecordCount":1}
        """)
        let matches = try await provider(.emby, http).movieStudios(matching: "Pix", in: "movies")
        XCTAssertEqual(matches, [.init(id: "42", name: "Pixar")])
        XCTAssertEqual(http.sentPaths, ["/Studios", "/Studios", moviePath])
    }

    func testBroadenedMoviePageReturnsOnlyVerifiedMoviesAndStops() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: moviePath, json: """
        {"Items":[
          {"Id":"ok","Name":"OK","Type":"Movie","ParentId":"movies","Studios":[{"Id":"s","Name":"Pix"}]},
          {"Id":"a","Name":"Wrong type","Type":"Series","ParentId":"movies","Studios":[{"Id":"s","Name":"Pix"}]},
          {"Id":"b","Name":"Wrong ID","Type":"Movie","ParentId":"movies","Studios":[{"Id":"different","Name":"Pix"}]},
          {"Id":"c","Name":"Wrong name","Type":"Movie","ParentId":"movies","Studios":[{"Id":"s","Name":"Pixies"}]},
          {"Id":"d","Name":"Other library","Type":"Movie","ParentId":"folder","Studios":[{"Id":"s","Name":"Pix"}]}
        ],"StartIndex":3,"TotalRecordCount":99}
        """)
        http.stub(pathSuffix: "/Items/d/Ancestors", json: #"[{"Id":"other-library"}]"#)
        let page = try await provider(.jellyfin, http).studioMovies(.init(id: "s", name: "Pix"), in: "movies",
                                                                   page: .init(startIndex: 3, limit: 5))
        XCTAssertEqual(page.items.map(\.id), ["ok"])
        XCTAssertEqual(page.items.first?.libraryID, "movies")
        XCTAssertEqual(page.items.first?.kind, .movie)
        XCTAssertEqual(page.startIndex, 3)
        XCTAssertEqual(page.totalCount, 4)
        XCTAssertFalse(page.hasMore)
        let query = try XCTUnwrap(http.queryItems(forPathSuffix: moviePath))
        XCTAssertTrue(query.contains(.init(name: "StartIndex", value: "3")))
        XCTAssertTrue(query.contains(.init(name: "SortBy", value: "SortName,Id")))
    }

    func testProofFailureAndCancellationAreNotEmptyResults() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Studios", json: #"{"Items":[{"Id":"s","Name":"Pix","Type":"Studio"}]}"#)
        http.stub(pathSuffix: moviePath, json: "{}", status: 403)
        let provider = self.provider(.jellyfin, http)
        do {
            _ = try await provider.movieStudios(matching: "Pix", in: "movies")
            XCTFail("Denied movie proof must propagate")
        } catch { XCTAssertEqual(error as? AppError, .unauthorized) }

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await provider.movieStudios(matching: "Pix", in: "movies")
        }
        do { _ = try await cancelled.value; XCTFail("Cancelled lookup must throw") } catch is CancellationError {}
        XCTAssertEqual(http.sentPaths, ["/Studios", moviePath])
    }

    func testBrowseAcceptsAbsentEmbyOffsetButRejectsStaleAndNonadvancingPages() async throws {
        let http = StubHTTPClient()
        http.stubSequence(pathSuffix: moviePath, jsons: [
            """
            {"Items":[{"Id":"m","Name":"Movie","Type":"Movie","ParentId":"movies",
              "Studios":[{"Id":42,"Name":"Pixar"}]}],"TotalRecordCount":8}
            """,
            #"{"Items":[],"StartIndex":0,"TotalRecordCount":0}"#,
            #"{"Items":[],"StartIndex":4,"TotalRecordCount":8}"#
        ])
        let provider = self.provider(.emby, http)
        let studio = LibraryStudio(id: "42", name: "Pixar")
        let page = try await provider.studioMovies(studio, in: "movies", page: .init(startIndex: 3, limit: 1))
        XCTAssertEqual(page.items.map(\.libraryID), ["movies"])
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.endIndex, 4)
        for _ in 0..<2 {
            do {
                _ = try await provider.studioMovies(studio, in: "movies", page: .init(startIndex: page.endIndex))
                XCTFail("Unusable offset must not be consumed")
            } catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
        }
    }
}
