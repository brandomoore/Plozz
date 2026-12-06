import CoreModels
import CoreNetworking
import Foundation
import ProviderJellyfin
import ProviderPlex
import XCTest

private actor LatestShelfHTTP: HTTPClient {
    private(set) var transferred = 0
    private(set) var requests = 0
    private(set) var limitsByParent: [String: [Int]] = [:]
    let regroups: Bool
    let denseSeason: Bool
    let smallShelves: Range<Int>
    var failNextContinuation: Bool
    let invalidateAfterFirstRead: HomeRecommendationScope?

    init(
        regroups: Bool = false, denseSeason: Bool = false,
        smallShelves: Range<Int> = 0..<0, failNextContinuation: Bool = false,
        invalidateAfterFirstRead: HomeRecommendationScope? = nil
    ) {
        self.regroups = regroups
        self.denseSeason = denseSeason
        self.smallShelves = smallShelves
        self.failNextContinuation = failNextContinuation
        self.invalidateAfterFirstRead = invalidateAfterFirstRead
    }

    private func record(_ count: Int) throws {
        if requests == 1, failNextContinuation {
            failNextContinuation = false
            throw AppError.unauthorized
        }
        transferred += count
        requests += 1
        if requests == 1 { invalidateAfterFirstRead?.invalidate() }
    }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let query = Dictionary(uniqueKeysWithValues: endpoint.queryItems.map { ($0.name, $0.value ?? "") })
        let json: String
        switch endpoint.path {
        case "/Users/user/Views":
            let extra = smallShelves.map { #",{"Id":"\#($0)","CollectionType":"movies"}"# }.joined()
            json = #"{"Items":[{"Id":"1","CollectionType":"tvshows"},{"Id":"2","CollectionType":"movies"},{"Id":"3","CollectionType":"movies"},{"Id":"4","CollectionType":"music"}\#(extra)]}"#
        case "/Users/user/Items":
            guard query["StartIndex"] == "0", query["Limit"] == "1", query["Recursive"] == "true",
                  query["EnableTotalRecordCount"] == "true",
                  query["CollapseBoxSetItems"] == "false" || query["GroupItemsIntoCollections"] == "false",
                  let parent = query["ParentId"].flatMap(Int.init) else { throw AppError.invalidResponse }
            let videoOnly = query["IncludeItemTypes"] == "Movie,Series,Season,Episode,Video"
            let count: Int
            switch parent {
            case 1 where denseSeason: count = 3_001
            case 1 where videoOnly: count = 650
            case 1: count = regroups ? 60 : 257
            case 2: count = 174
            case let n where smallShelves.contains(n): count = 11
            default: throw AppError.invalidResponse
            }
            try record(1)
            json = #"{"Items":[{"Id":"sample"}],"TotalRecordCount":\#(count)}"#
        case "/Users/user/Items/Latest":
            guard let limit = query["Limit"].flatMap(Int.init),
                  let parent = query["ParentId"], let number = Int(parent) else { throw AppError.invalidResponse }
            limitsByParent[parent, default: []].append(limit)
            // This grouped feed takes a limit, not a cursor. The same show also appears in the second view.
            let ids: [Int]
            if parent == "1", denseSeason {
                // Jellyfin 10.10.7 groups up to 5 * Limit raw records. The oldest
                // show follows 3,000 episodes from one series.
                ids = limit * 5 <= 3_000 ? [1000] : [1000, 1001]
            } else if parent == "1", query["IncludeItemTypes"] == "Movie,Series,Season,Episode,Video" {
                ids = regroups && limit < 650 ? [900] + Array(1001..<1650) : Array(1000..<1650)
            } else if parent == "1" {
                ids = regroups && limit < 100 ? [900] + Array(1..<257) : Array(0..<257)
            } else if parent == "2" {
                ids = [1] + Array(257..<430)
            } else if smallShelves.contains(number) {
                ids = Array((1000 * number)..<(1000 * number + 11))
            } else {
                throw AppError.invalidResponse
            }
            let records = ids.prefix(limit).map { id in
                #"{"Id":"item-\#(id)","Name":"Title \#(id)","Type":"\#(id == 900 ? "Episode" : parent == "1" || id < 257 ? "Series" : "Movie")","UserData":{"Played":\#(id == 428)}}"#
            }
            try record(records.count)
            json = "[" + records.joined(separator: ",") + "]"
        case "/library/sections":
            json = #"{"MediaContainer":{"Directory":[{"key":"1","type":"show"},{"key":"2","type":"movie"},{"key":"3","type":"movie"},{"key":"4","type":"artist"}]}}"#
        case "/library/recentlyAdded":
            guard let start = query["X-Plex-Container-Start"].flatMap(Int.init),
                  let size = query["X-Plex-Container-Size"].flatMap(Int.init) else { throw AppError.invalidResponse }
            let records = (0..<430).dropFirst(start).prefix(size).map { id in
                #"{"ratingKey":"item-\#(id)","title":"Title \#(id)","type":"\#(id.isMultiple(of: 2) ? "movie" : "show")","viewCount":\#(id == 428 ? 1 : 0),"librarySectionID":\#(id.isMultiple(of: 7) ? 3 : id.isMultiple(of: 2) ? 2 : 1)}"#
            }
            try record(records.count)
            json = #"{"MediaContainer":{"totalSize":430,"offset":\#(start),"size":\#(records.count),"Metadata":[\#(records.joined(separator: ","))]}}"#
        default:
            throw AppError.notFound
        }
        return (Data(json.utf8), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

final class ExpandedRecentlyAddedTests: XCTestCase {
    private func viewer(_ kind: ProviderKind) -> UserSession {
        UserSession(
            server: .init(id: "server", name: "Server", baseURL: URL(string: "https://media.test")!, provider: kind),
            userID: "user", userName: "Viewer", deviceID: "device", accessToken: "TEST_TOKEN"
        )
    }

    private func loader(
        _ kind: ProviderKind, _ http: LatestShelfHTTP, scope: HomeRecommendationScope? = nil
    ) -> HomeContentPageLoader.Session {
        let session = viewer(kind)
        let provider: any MediaProvider = kind == .plex
            ? PlexProvider(session: session, http: http) : JellyfinProvider(session: session, http: http)
        let account = ResolvedAccount(account: .init(id: "account", from: session), provider: provider)
        var visibility = HomeLibraryVisibility.default
        visibility.disabledKeys = ["account:3"]
        visibility.hideWatchedRecentlyAdded = true
        return HomeContentPageLoader.Session(
            accounts: [account], visibility: visibility, recommendationScope: scope, expandsRecentlyAdded: true
        ) { _ in
            XCTFail("Expanded Recently Added must not read the Home preview")
            return []
        }
    }

    private func read(_ loader: HomeContentPageLoader.Session) async throws -> [MediaItem] {
        var items: [MediaItem] = []
        var next: Int? = 0
        while let start = next {
            let page = try await loader.load(.init(home: .recentlyAdded), start: start, limit: 60)
            items += page.items
            next = page.nextOffset
        }
        return items
    }

    func testNativeMultiLibraryTraversalWorkload() async throws {
        for kind: ProviderKind in [.jellyfin, .emby, .plex] {
            let http = LatestShelfHTTP()
            let items = try await read(loader(kind, http))
            let expected = (0..<430).filter { $0 != 428 && (kind != .plex || !$0.isMultiple(of: 7)) }
            XCTAssertEqual(items.map(\.id), expected.map { "item-\($0)" }, "\(kind)")
            XCTAssertEqual(items.map(\.libraryID), expected.map { id in
                kind == .plex ? (id.isMultiple(of: 2) ? "2" : "1") : (id < 257 ? "1" : "2")
            }, "\(kind)")
            XCTAssertEqual(items.map(\.kind), expected.map { id in
                (kind == .plex ? id.isMultiple(of: 2) : id >= 257) ? .movie : .series
            }, "\(kind)")
            let records = await http.transferred
            let requests = await http.requests
            print("expanded-recently-added provider=\(kind) results=\(items.count) returnedRecords=\(records) requests=\(requests)")
            XCTAssertLessThanOrEqual(records, kind == .plex ? 430 : 433, "\(kind): native rows transferred")
        }
    }

    func testExpandedGroupedPrefixReplacesTheEarlierEpisodeRepresentation() async throws {
        for kind: ProviderKind in [.jellyfin, .emby] {
            let items = try await read(loader(kind, LatestShelfHTTP(regroups: true)))
            XCTAssertEqual(items.map(\.id), (0..<430).filter { $0 != 428 }.map { "item-\($0)" })
        }
    }

    func testLibraryInventoryKeepsOnlyTerminalVideoShelfAndReusesItAcrossPages() async throws {
        let source = HomeContentSource(feed: .recommendation(sectionID: "recentlyAdded", kind: .series),
                                       accountID: "account", serverUserID: "user", libraryID: "1", title: "Recent")
        for kind: ProviderKind in [.jellyfin, .emby] {
            let http = LatestShelfHTTP(regroups: true, failNextContinuation: true)
            let session = loader(kind, http)
            let pager = HomeContentPager(sources: [source]) { try await session.load($0, start: $1, limit: $2) }
            do {
                _ = try await pager.loadAll()
                XCTFail("An unauthorized continuation must not publish the prefix")
            } catch {
                XCTAssertEqual(error as? AppError, .unauthorized)
            }

            let items = try await pager.loadAll().items
            XCTAssertEqual(items.map(\.id), (1000..<1650).map { "item-\($0)" })
            let widths = await http.limitsByParent["1"] ?? []
            XCTAssertEqual(widths.count, 2, "One native shelf request per attempt, not per output page")
            XCTAssertTrue(items.allSatisfy { $0.libraryID == "1" })
        }
    }

    func testShortGroupedShelfIncludesShowBehindDenseSeasonImport() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = LatestShelfHTTP(denseSeason: true)
            let provider = JellyfinProvider(session: viewer(kind), http: http)
            let inventory = try await provider.libraryRecentInventory(in: "1", kind: .series)
            let page = try await inventory.page(0, 20)
            XCTAssertEqual(page.items.map(\.id), ["item-1000", "item-1001"])
            XCTAssertNil(page.nextOffset)
            let requests = await http.requests
            XCTAssertEqual(requests, 2)
        }
    }

    func testManySmallLibrariesAreReadOnceAlongsideLargerShelves() async throws {
        let small = 5..<17
        let http = LatestShelfHTTP(smallShelves: small)
        let items = try await read(loader(.jellyfin, http))
        let expected = (0..<430).filter { $0 != 428 } + small.flatMap { library in
            Array((1000 * library)..<(1000 * library + 11))
        }
        XCTAssertEqual(items.map(\.id), expected.map { "item-\($0)" })
        let limits = await http.limitsByParent
        for library in small {
            XCTAssertEqual(limits[String(library)]?.count, 1)
        }
    }

    func testPlexLatestPagePreservesAccountWideScopeAndRawOffsets() async throws {
        let provider: any MediaProvider = PlexProvider(session: viewer(.plex), http: LatestShelfHTTP())
        let scopes: [[String]?] = [nil, [], ["2"]]
        for scope in scopes {
            let page = try await provider.homeRowPage(.latest(libraryIDs: scope), startIndex: 6, limit: 3)
            XCTAssertEqual(page.items.map(\.id), ["item-6", "item-7", "item-8"])
            XCTAssertEqual(page.items.map(\.libraryID), ["2", "3", "2"])
            XCTAssertEqual(page.nextOffset, 9)
        }
    }

    func testFailureCanRetryAndInvalidationStopsFurtherShelfRequests() async throws {
        for kind: ProviderKind in [.jellyfin, .emby, .plex] {
            let retry = loader(kind, LatestShelfHTTP(failNextContinuation: true))
            do {
                _ = try await read(retry)
                XCTFail("A failed continuation must not publish the prefix")
            } catch {
                XCTAssertEqual(error as? AppError, .unauthorized)
            }
            let recovered = try await read(retry)
            XCTAssertEqual(recovered.last?.id, "item-429")

            let scope = HomeRecommendationScope()
            let http = LatestShelfHTTP(invalidateAfterFirstRead: scope)
            do {
                _ = try await read(loader(kind, http, scope: scope))
                XCTFail("An invalidated scope must not publish a shelf")
            } catch is CancellationError {}
            let requests = await http.requests
            XCTAssertLessThanOrEqual(requests, kind == .plex ? 1 : 2, "Only already-admitted reads may finish")
            let limits = await http.limitsByParent
            XCTAssertTrue(limits.values.allSatisfy { $0.count == 1 })
        }
    }
}
