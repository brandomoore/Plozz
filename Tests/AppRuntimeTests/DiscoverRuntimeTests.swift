import CoreModels
import CoreNetworking
import FeatureHomeCore
import Foundation
import MetadataKit
import ProviderJellyfin
import ProviderPlex
import XCTest
@testable import AppRuntime

@MainActor
final class DiscoverRuntimeTests: XCTestCase {
    func testMistaggedSeriesNeedsAnOwnedMatchingPremiereBeforeDiscoverOffersPlay() async throws {
        let session = UserSession(
            server: .init(id: "server", name: "Library", baseURL: URL(string: "https://library.test")!, provider: .jellyfin),
            userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "fixture"
        )
        let catalog = MediaItem(id: "seer:series:42", title: "Test Series", kind: .series,
                                productionYear: 2025, releaseDate: MediaItem.calendarDayReleaseDate(from: "2025-03-30"),
                                providerIDs: ["Tmdb": "42"], availability: .partiallyAvailable,
                                locallyValidatedPlayableSource: false)
        let index = IdentityIndex()
        await index.ingest([MediaItem(id: "local", title: catalog.title, kind: .series,
                                      productionYear: 1995, providerIDs: catalog.providerIDs)],
                           accountID: "active", libraryID: "shows")
        let snapshot = await index.snapshot()
        XCTAssertTrue(snapshot.sourceRefs(for: catalog).isEmpty)
        for (day, parent, location, hidden, owned) in [
            ("2025-03-30", "local", "FileSystem", false, true),
            ("1995-03-30", "local", "FileSystem", false, false),
            ("2025-03-30", "other", "FileSystem", false, false),
            ("2025-03-30", "local", "Virtual", false, false),
            ("2025-03-30", "local", "FileSystem", true, false)
        ] {
            let http = PremiereHTTP(day: day, parent: parent, location: location)
            let provider = JellyfinProvider(session: session, accountID: "active", http: http)
            let account = ResolvedAccount(account: .init(id: "active", from: session), provider: provider)
            let result = await DiscoverRuntime.resolveLibrarySources(
                [catalog], accounts: [account], identitySources: { snapshot.sourceRefs(for: $0) },
                visibility: .init(disabledKeys: hidden ? ["active:shows"] : []), isCurrent: { true }
            )
            let item = try XCTUnwrap(result.first)
            XCTAssertEqual(item.hasPlayableLibraryTarget(), owned)
            XCTAssertEqual(TitleClassifier.isNotOwnedForBadge(item), !owned)
            XCTAssertEqual(item.id, owned ? "local" : catalog.id)
            if owned {
                let target = await HeroPlayTargetResolver.playbackTarget(for: item, provider: provider)
                XCTAssertEqual(target?.id, "pilot")
                let seasons = SeriesDownloadSeasons(
                    librarySeasons: try await provider.children(of: item.id), looseEpisodes: [],
                    requestAvailability: .init(status: .partiallyAvailable, seasons: [
                        .init(number: 1, title: "First", status: .unknown),
                        .init(number: 2, title: "Second", status: .unknown),
                        .init(number: 3, title: "Third", status: .pending)
                    ])
                )
                XCTAssertEqual(seasons.requestableSeasonNumbers, [2])
            }
        }
    }

    func testColdPlexIndexChecksOnePageAndOnlyShowsVerifiedVisibleCopies() async throws {
        let http = DiscoverPlexHTTP()
        let session = UserSession(
            server: .init(id: "server", name: "Library", baseURL: URL(string: "https://plex.test")!, provider: .plex),
            userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "fixture"
        )
        let account = ResolvedAccount(account: .init(id: "active", from: session),
                                      provider: PlexProvider(session: session, http: http))
        let items = ["Owned", "Remake", "Hidden", "Replaced"].enumerated().map { index, title in
            MediaItem(id: "catalog:\(index)", title: title, kind: .movie,
                      providerIDs: ["Tmdb": "\(index + 1)"], discoverySources: [.tmdb],
                      availability: .unknown, locallyValidatedPlayableSource: false)
        }
        let verified = await DiscoverRuntime.resolveLibrarySources(
            items, accounts: [account], identitySources: {
                $0.title == "Owned" ? [.init(accountID: "inactive", itemID: "other")] : []
            },
            visibility: .init(disabledKeys: ["active:2"]), isCurrent: { true }
        )
        XCTAssertEqual(verified.filter(DiscoverFilters(availableNow: true).includes).map(\.id), ["11"])
        XCTAssertEqual(verified.map(TitleClassifier.isNotOwnedForBadge), [false, true, true, true])
        let owned = try XCTUnwrap(verified.first)
        XCTAssertEqual(owned.sources.map(\.accountID), ["active"])
        XCTAssertEqual(owned.sources.map(\.itemID), ["11"])
        let paths = await http.paths
        XCTAssertEqual(paths.filter { $0 == "/library/all" }.count, 1)
        XCTAssertEqual(Set(paths), ["/library/all", "/library/metadata/11", "/library/metadata/14"])
    }

    func testPublicRequestsReloadUserConfigurationOffMainActor() async throws {
        for token in ["first-test-key", "replacement-test-key"] {
            let result = try await DiscoverRuntime.publicPage(
                .popularMovies, page: 2, language: "fr",
                configurationLoader: {
                    XCTAssertFalse(Thread.isMainThread)
                    return MetadataProviderConfig(tmdb: .disabled).withUserToken(token)
                },
                browse: { feed, page, language, config in
                    XCTAssertEqual(feed, .popularMovies)
                    XCTAssertEqual(page, 2)
                    XCTAssertEqual(language, "fr")
                    guard case .userToken(let actual) = config.tmdb else {
                        XCTFail("Discover must use the saved user credential")
                        return DiscoverPage(items: [], nextPage: nil)
                    }
                    XCTAssertEqual(actual, token)
                    return DiscoverPage(items: [], nextPage: 3)
                }
            )
            XCTAssertEqual(result.nextPage, 3)
        }
    }

    func testCancelledPublicRequestDoesNotLoadCredentialsOrBrowse() async {
        let request = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await DiscoverRuntime.publicPage(
                    .trending, page: 1, language: "en",
                    configurationLoader: {
                        XCTFail("A cancelled request must not read credentials")
                        return MetadataProviderConfig(tmdb: .disabled)
                    },
                    browse: { _, _, _, _ in
                        XCTFail("A cancelled request must not browse")
                        return DiscoverPage(items: [], nextPage: nil)
                    }
                )
                XCTFail("Expected cancellation")
            } catch is CancellationError {
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
        await request.value
    }
}

private struct PremiereHTTP: HTTPClient {
    let day: String
    let parent: String
    let location: String

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let json: String
        switch endpoint.path {
        case "/Users/viewer/Items/local":
            json = #"{"Id":"local","Name":"Test Series","Type":"Series","ProductionYear":1995,"ProviderIds":{"Tmdb":"42"}}"#
        case "/Users/viewer/Items":
            XCTAssertTrue(endpoint.queryItems.contains(.init(name: "ParentId", value: "local")))
            json = #"{"Items":[{"Id":"season","Type":"Season","Name":"Season 1","SeriesId":"local","IndexNumber":1}]}"#
        case "/Shows/local/Episodes":
            if !endpoint.queryItems.contains(.init(name: "SeasonId", value: "season")) {
                XCTAssertTrue(endpoint.queryItems.contains(.init(name: "Limit", value: "1")))
                XCTAssertTrue(endpoint.queryItems.contains(.init(name: "Season", value: "1")))
            }
            json = """
            {"Items":[{"Id":"pilot","Type":"Episode","Name":"Pilot","SeriesId":"\(parent)","SeasonId":"season",
            "ParentIndexNumber":1,"IndexNumber":1,"LocationType":"\(location)","PremiereDate":"\(day)T00:00:00Z"}]}
            """
        default: throw AppError.notFound
        }
        return (Data(json.utf8), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private actor DiscoverPlexHTTP: HTTPClient {
    private(set) var paths: [String] = []

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        paths.append(endpoint.path)
        func record(_ key: Int, _ title: String, _ tmdb: Int, section: Int = 1) -> String {
            """
            {"ratingKey":"\(key)","type":"movie","title":"\(title)","librarySectionID":\(section),
            "guid":"plex://movie/\(key)","Guid":[{"id":"tmdb://\(tmdb)"}]}
            """
        }
        let records: [String]
        switch endpoint.path {
        case "/library/all":
            XCTAssertTrue(endpoint.queryItems.contains(.init(name: "type", value: "1")))
            XCTAssertTrue(endpoint.queryItems.contains(.init(name: "includeGuids", value: "1")))
            XCTAssertTrue(endpoint.queryItems.contains(.init(name: "title", value: "Hidden,Owned,Remake,Replaced")))
            records = [record(11, "Owned", 1), record(12, "Remake", 99),
                       record(13, "Hidden", 3, section: 2), record(14, "Replaced", 4)]
        case "/library/metadata/11": records = [record(11, "Owned", 1)]
        case "/library/metadata/14": records = [record(14, "Replaced", 88)]
        default: throw AppError.notFound
        }
        return (Data("{\"MediaContainer\":{\"Metadata\":[\(records.joined(separator: ","))]}}".utf8),
                HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
