import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import ProviderSilo

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private let requestsPath = "/api/v2/requests"
private let enabledRequests = """
    {"state":"available","allowed":true,"requests_enabled":true,
     "season_requests_supported":true,"missing_seasons_requestable":true}
    """
private let movieDetail = """
    {"media_type":"movie","tmdb_id":42,"title":"Movie","availability":"missing",
     "request":{"requestable":true},"seasons":[]}
    """
private let seriesDetail = """
    {"media_type":"series","tmdb_id":42,"title":"Series","year":2020,"overview":"Summary",
     "tvdb_id":77,"imdb_id":"tt1234567","poster_path":"/poster.jpg","backdrop_path":"//foreign.test/x.jpg",
     "availability":"available","request":{"requestable":true},"seasons":[
       {"season_number":3,"availability":"missing","requested":false,"episode_count":9},
       {"season_number":1,"availability":"available","requested":false,"episode_count":8},
       {"season_number":2,"availability":"partial","requested":false,"episode_count":7,
        "air_date":"2021-05-01","name":"Part Two","poster_path":"/season2.png"}]}
    """
private let requestMovie = MediaItem(id: "seer:movie:42", title: "Search hit", kind: .movie)
private let requestSeries = MediaItem(id: "catalog-id", title: "Library", kind: .series, providerIDs: ["TMDb": "42"])

private actor RequestHTTP: HTTPClient {
    private(set) var requests: [Endpoint] = []
    let detail: String
    let status: Int
    let receipt: String
    let onResponse: @Sendable (Endpoint) async -> Void

    init(
        detail: String = movieDetail, status: Int = 201,
        receipt: String = #"{"id":"1","media_type":"movie","tmdb_id":42,"state":"pending","outcome":"active","seasons":[]}"#,
        onResponse: @escaping @Sendable (Endpoint) async -> Void = { _ in }
    ) {
        self.detail = detail
        self.status = status
        self.receipt = receipt
        self.onResponse = onResponse
    }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        requests.append(endpoint)
        await onResponse(endpoint)
        let reply: (Int, String)
        switch (endpoint.method, endpoint.path) {
        case (.get, "/api/v2/system/info"): reply = (200, #"{"api_major":2}"#)
        case (.get, requestsPath + "/status"): reply = (200, enabledRequests)
        case (.get, requestsPath + "/detail/movie/42"), (.get, requestsPath + "/detail/series/42"):
            reply = (200, detail)
        case (.post, requestsPath):
            if status == 0 { throw AppError.serverUnreachable }
            reply = (status, receipt)
        default: throw AppError.notFound
        }
        return (Data(reply.1.utf8), HTTPURLResponse(
            url: baseURL, statusCode: reply.0, httpVersion: nil, headerFields: ["Retry-After": "12"]
        )!)
    }
}

extension SiloProviderTests {
    private func requestProvider(_ http: any HTTPClient) throws -> SiloProvider {
        let raw = try credential(profileToken: "proof").encoded()
        return try SiloProvider(context: context(raw), credentials: SiloCredentialStub(raw), http: http)
    }

    func testRequestStatusRequiresAvailableEnabledAndAllowedBeforeDiscoveryOrSubmission() async throws {
        for change in [("available", "disabled"), ("available", "future"),
                       (#""allowed":true"#, #""allowed":false"#), (#""requests_enabled":true"#, #""requests_enabled":false"#)] {
            let http = SiloHTTPStub([requestsPath + "/status": enabledRequests.replacingOccurrences(of: change.0, with: change.1)])
            let provider = try requestProvider(http)
            let allowed = try await provider.mediaRequestsAllowed()
            XCTAssertFalse(allowed)
            do {
                _ = try await provider.searchRequestMedia("Title")
                XCTFail("Denied search")
            } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
            do {
                _ = try await provider.submitMediaRequest(for: requestMovie, seasons: nil) { true }
                XCTFail("Denied submission")
            } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
            let requests = await http.requests
            XCTAssertTrue(requests.allSatisfy { $0.path == requestsPath + "/status" })
        }
    }

    func testRequestSearchKeepsMissingDiscoveryTitlesAndValidatesArtwork() async throws {
        let http = SiloHTTPStub([
            requestsPath + "/status": enabledRequests,
            requestsPath + "/search": """
            {"results":[
             {"media_type":"movie","tmdb_id":42,"title":" Movie ","availability":"missing",
              "release_date":"2023-01-10","year":2023,"poster_path":"/good.jpg","backdrop_path":"/art.jpg","request":{"requestable":true}},
             {"media_type":"series","tmdb_id":42,"title":"Series","availability":"missing",
              "poster_path":"https://foreign.test/x.jpg","backdrop_path":"/%2e%2e/escape.jpg","request":{"requestable":false,"state":"pending"}},
             {"media_type":"series","tmdb_id":42,"title":"Duplicate","availability":"missing","request":{"requestable":true}},
             {"media_type":"movie","tmdb_id":99,"title":"Owned","availability":"available","request":{"requestable":false}},
             {"media_type":"movie","tmdb_id":98,"title":"Denied","availability":"missing","request":{"requestable":false}},
             {"media_type":"person","tmdb_id":42,"title":"Person","availability":"missing","request":{"requestable":true}},
             {"media_type":"movie","tmdb_id":0,"title":"Invalid","availability":"missing","request":{"requestable":true}}]}
            """
        ])
        let provider = try requestProvider(http)
        let items = try await provider.searchRequestMedia("  A & B  ")
        XCTAssertEqual(items.map(\.id), ["seer:movie:42", "seer:series:42"])
        XCTAssertEqual(items.map(\.availability), [.unknown, .pending])
        XCTAssertTrue(items.allSatisfy { !$0.locallyValidatedPlayableSource && $0.sourceAccountID == nil && $0.requestTMDbID == 42 })
        XCTAssertEqual(items.first?.posterURL?.absoluteString, "https://image.tmdb.org/t/p/w500/good.jpg")
        XCTAssertEqual(items.first?.heroBackdropURL?.absoluteString, "https://image.tmdb.org/t/p/w1280/art.jpg")
        XCTAssertNil(items.last?.posterURL)
        XCTAssertNil(items.last?.backdropURL)
        let requests = await http.requests
        XCTAssertEqual(requests.last?.queryItems, [.init(name: "q", value: "A & B")])
        XCTAssertTrue(requests.allSatisfy { $0.headers["X-Profile-Id"] == "profile1" && $0.headers["X-Profile-Token"] == "proof" })
    }

    func testRequestCoverageSeparatesPartialSeasonsFromActiveWorkflowAndDownload() async throws {
        let current = try await requestProvider(RequestHTTP(detail: seriesDetail)).mediaRequestAvailability(for: requestSeries)
        XCTAssertEqual(current.status, .partiallyAvailable)
        XCTAssertEqual(current.seasons.map(\.coverageStatus), [.available, .partiallyAvailable, .unknown])
        XCTAssertEqual(current.requestableSeasonNumbers, [2, 3])
        XCTAssertEqual(current.requestableMissingSeasonNumbers, [3])
        let normalized = current.markingPresentInLibrary([])
        XCTAssertEqual(normalized.requestPickerSeasons.map(\.number), [2, 3])
        XCTAssertEqual(normalized.requestableMissingSeasonNumbers, [3])
        XCTAssertEqual(normalized.requestPickerSeasons.first?.coverageStatus, .partiallyAvailable)
        XCTAssertEqual(current.seasons.first { $0.number == 2 }?.posterURL?.lastPathComponent, "season2.png")

        let active = seriesDetail.replacingOccurrences(of: #""requestable":true"#, with: """
            "requestable":false,"state":"processing","reason":"already_requested","request_id":"5",
            "download":{"phase":"downloading","percent":37,"downloads":1}
            """).replacingOccurrences(of: #""partial","requested":false"#, with: #""partial","requested":true"#)
        let provider = try requestProvider(RequestHTTP(detail: active))
        let coverage = try await provider.mediaRequestAvailability(for: requestSeries)
        XCTAssertTrue(coverage.requestableSeasonNumbers.isEmpty)
        XCTAssertEqual(coverage.requestPickerSeasons.map(\.number), [2])
        XCTAssertEqual(coverage.requestPickerSeasons.first?.requestStatus, .processing)
        XCTAssertEqual(coverage.requestPickerSeasons.first?.coverageStatus, .partiallyAvailable)
        XCTAssertTrue(coverage.hasDownloadActivity)
        XCTAssertEqual(coverage.downloadProgress, 0.37)
    }

    func testRequestSubmissionUsesFreshDetailProfileAndOnlyExplicitSeasons() async throws {
        let http = RequestHTTP(detail: seriesDetail, receipt: """
            {"id":"9","media_type":"series","tmdb_id":42,"state":"approved","outcome":"active","seasons":[2,3]}
            """)
        let provider = try requestProvider(http)
        let status = try await provider.submitMediaRequest(for: requestSeries, seasons: [3, 2]) { true }
        XCTAssertEqual(status, .processing)
        let requests = await http.requests
        XCTAssertEqual(requests.map(\.path), [requestsPath + "/status", requestsPath + "/detail/series/42", requestsPath])
        let post = try XCTUnwrap(requests.last)
        XCTAssertEqual(post.headers["Authorization"], "Bearer access-secret")
        XCTAssertEqual(post.headers["X-Profile-Id"], "profile1")
        XCTAssertEqual(post.headers["X-Profile-Token"], "proof")
        XCTAssertEqual(post.headers["Content-Type"], "application/json")
        XCTAssertEqual(post.redirectPolicy, .doNotFollow)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(post.body)) as? NSDictionary)
        XCTAssertEqual(body, ["media_type": "series", "tmdb_id": 42, "title": "Series", "year": 2020,
                              "overview": "Summary", "imdb_id": "tt1234567", "tvdb_id": 77,
                              "poster_path": "/poster.jpg", "seasons": [2, 3]] as NSDictionary)
    }

    func testRequestMissingSeasonCapabilityAndExistingCoverageBlockWrites() async throws {
        for flag in ["missing_seasons_requestable", "season_requests_supported"] {
            let http = SiloHTTPStub([
                requestsPath + "/status": enabledRequests.replacingOccurrences(of: "\"\(flag)\":true", with: "\"\(flag)\":false"),
                requestsPath + "/detail/series/42": seriesDetail
            ])
            let provider = try requestProvider(http)
            let coverage = try await provider.mediaRequestAvailability(for: requestSeries)
            XCTAssertTrue(coverage.requestableSeasonNumbers.isEmpty)
            do {
                _ = try await provider.submitMediaRequest(for: requestSeries, seasons: [3]) { true }
                XCTFail("Unsupported requests cannot silently expand to all seasons")
            } catch { XCTAssertEqual(error as? AppError, .conflict) }
            let requests = await http.requests
            XCTAssertTrue(requests.allSatisfy { $0.method == .get })
        }
    }

    func testRequestSubmissionRejectsStaleDeniedOrUnspecifiedSelectionsWithoutPosting() async throws {
        for (detail, item, selected, expected): (String, MediaItem, [Int]?, AppError) in [
            (seriesDetail, requestSeries, nil, .conflict), (seriesDetail, requestSeries, [], .conflict),
            (seriesDetail, requestSeries, [1, 3], .conflict), (seriesDetail, requestSeries, [0], .conflict),
            (seriesDetail, requestSeries, [4], .conflict), (movieDetail, requestMovie, [2], .conflict),
            (seriesDetail.replacingOccurrences(of: #""requested":false"#, with: #""requested":true"#), requestSeries, [3], .conflict),
            (movieDetail.replacingOccurrences(of: "missing", with: "available"), requestMovie, nil, .conflict),
            (movieDetail.replacingOccurrences(of: "true", with: "false"), requestMovie, nil, .unauthorized),
            (movieDetail.replacingOccurrences(of: "true", with: #"false,"reason":"quota_exceeded""#), requestMovie, nil, .rateLimited(retryAfter: nil)),
            (movieDetail.replacingOccurrences(of: "true", with: #"true,"state":"processing""#), requestMovie, nil, .conflict),
            (movieDetail.replacingOccurrences(of: "42", with: "43"), requestMovie, nil, .invalidResponse),
            (seriesDetail, requestMovie, nil, .invalidResponse)
        ] {
            let http = RequestHTTP(detail: detail)
            do {
                _ = try await requestProvider(http).submitMediaRequest(for: item, seasons: selected) { true }
                XCTFail("Expected \(expected)")
            } catch { XCTAssertEqual(error as? AppError, expected) }
            let requests = await http.requests
            XCTAssertTrue(requests.allSatisfy { $0.method == .get })
        }
    }

    func testRequestQuotaDoesNotPauseOtherServerReads() async throws {
        let provider = try requestProvider(RequestHTTP(status: 429))
        do {
            _ = try await provider.submitMediaRequest(for: requestMovie, seasons: nil) { true }
            XCTFail("Expected a request quota refusal")
        } catch { XCTAssertEqual(error as? AppError, .rateLimited(retryAfter: 12)) }
        let allowed = try await provider.mediaRequestsAllowed()
        XCTAssertTrue(allowed)
    }

    func testRequestMovieRejectsUnknownOrAmbiguousReceiptsAndNeverReplaysPOST() async throws {
        for (status, expected): (Int, AppError?) in [
            (201, nil), (200, .invalidResponse), (401, .unauthorized), (403, .unauthorized),
            (409, .conflict), (429, .rateLimited(retryAfter: 12)), (503, .invalidResponse), (0, .serverUnreachable)
        ] {
            let http = RequestHTTP(status: status)
            do {
                let result = try await requestProvider(http).submitMediaRequest(for: requestMovie, seasons: nil) { true }
                XCTAssertNil(expected)
                XCTAssertEqual(result, .pending)
            } catch {
                guard let expected else { throw error }
                XCTAssertEqual(error as? AppError, expected)
            }
            let requests = await http.requests
            XCTAssertEqual(requests.map(\.method), [.get, .get, .post])
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(requests.last?.body)) as? NSDictionary)
            XCTAssertNil(body["seasons"])
        }
        for receipt in [
            #"{"id":"1","media_type":"movie","tmdb_id":42,"state":"future","outcome":"active","seasons":[]}"#,
            #"{"id":"1","media_type":"movie","tmdb_id":43,"state":"approved","outcome":"active","seasons":[]}"#,
            #"{"id":"1","media_type":"movie","tmdb_id":42,"state":"pending","outcome":"failed","seasons":[]}"#
        ] {
            let http = RequestHTTP(receipt: receipt)
            do {
                _ = try await requestProvider(http).submitMediaRequest(for: requestMovie, seasons: nil) { true }
                XCTFail("Unexpected receipt")
            } catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
            let requests = await http.requests
            XCTAssertEqual(requests.filter { $0.method == .post }.count, 1)
        }
    }

    @MainActor private final class RequestScope { var current = true }

    func testRequestRechecksProfileAfterAddressResolutionBeforePOST() async throws {
        let scope = await MainActor.run { RequestScope() }
        let probe = RequestHTTP { _ in await MainActor.run { scope.current = false } }
        let raw = try credential().encoded()
        let http = RequestHTTP()
        let client = try SiloClient(context: context(raw), store: SiloCredentialStub(raw), http: http, addressProbe: probe)
        client.addressResolver.updateAlternatives([try XCTUnwrap(URL(string: "https://alternate.test"))])
        do {
            try await client.send("/requests", method: .post, isCurrent: { scope.current })
            XCTFail("Address probe invalidated profile")
        } catch is CancellationError {}
        let requests = await http.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testRequestProfileChangeDuringPreflightOrDeliveryCancelsResult() async throws {
        for step in ["/status", "/detail/movie/42", ""] {
            let scope = await MainActor.run { RequestScope() }
            let http = RequestHTTP { endpoint in
                if endpoint.path == requestsPath + step { await MainActor.run { scope.current = false } }
            }
            do {
                _ = try await requestProvider(http).submitMediaRequest(for: requestMovie, seasons: nil) { scope.current }
                XCTFail("A stale profile cannot submit or consume an accepted receipt")
            } catch is CancellationError {}
            let requests = await http.requests
            XCTAssertEqual(requests.last?.path, requestsPath + step)
        }
    }
}
