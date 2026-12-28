import CoreModels
import FeatureAuthCore
import XCTest
@testable import AppShellMac

@MainActor
final class MacCustomRowSourcesTests: XCTestCase {
    func testServerChoicesPreserveViewerAndExcludeNonMediaAndDisabledSources() async throws {
        try await withLibrary(.jellyfin) { library, http in
            let id = library.account.id
            let sections: [ServerHomeSection] = [
                .init(id: "popular", kind: .recommendations),
                .init(id: "films", kind: .recentlyAdded, libraryID: "2"),
                .init(id: "tiles", kind: .libraries),
                .init(id: "channels", kind: .liveTV)
            ]
            let rows = sections.map { HomeServerRowDefinition(accountID: id, serverName: "Fixture",
                                                              providerKind: .jellyfin, section: $0) }
            let catalog = MacRowSourceCatalog(library: library, accounts: library.customRowAccounts, serverRows: rows)
            let choices = catalog.groups.flatMap(\.feeds).filter { if case .server = $0.feed { true } else { false } }
            XCTAssertEqual(choices.map(\.feed), [.server(sections[0]), .server(sections[1])])
            XCTAssertTrue(choices.allSatisfy { $0.serverUserID == "viewer" && $0.accountID == id })
            library.home.setEnabled(false, for: "\(id):2")
            XCTAssertEqual(library.customRowSources(for: .init(sources: choices)), [choices[0]])
            XCTAssertTrue(http.sentPaths.isEmpty)
        }
    }

    func testCatalogUsesVisibleVideoLibrariesAndViewerScopedPlaylists() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            try await withLibrary(kind) { library, http in
                library.libraries += [
                    .init(id: "music", title: "Music", kind: .unknown, isMusic: true),
                    .init(id: "directory", title: "Collections", kind: .collection, synthesizedName: .collections),
                    .init(id: "hidden", title: "Other", kind: .series)
                ]
                library.home.setEnabled(false, for: "\(library.account.id):hidden")
                let catalog = MacRowSourceCatalog(library: library, accounts: library.customRowAccounts)
                XCTAssertEqual(Set(catalog.shared.compactMap(\.home)), [.continueWatching, .recentlyAdded, .watchlist, .upcoming])
                XCTAssertEqual(catalog.groups.count, 1)
                let group = try XCTUnwrap(catalog.groups.first)
                XCTAssertTrue(group.feeds.contains { $0.feed == .library(.movie) })
                XCTAssertTrue(group.feeds.contains { $0.feed == .recommendation(sectionID: "recentlyAdded", kind: .movie) })
                XCTAssertTrue(group.feeds.allSatisfy {
                    $0.serverUserID == "viewer" && $0.accountID == library.account.id && $0.libraryID == "2"
                })
                XCTAssertTrue(http.sentPaths.isEmpty)

                http.stub(pathSuffix: "/Users/viewer/Items", requiring: [.init(name: "IncludeItemTypes", value: "Playlist")], json: """
                {"Items":[{"Id":"list","Name":"Weekend","Type":"Playlist","MediaType":"Video"},
                          {"Id":"songs","Name":"Music","Type":"Playlist","MediaType":"Audio"}],"TotalRecordCount":2}
                """)
                http.stub(pathSuffix: "/Users/viewer/Items", requiring: [.init(name: "ParentId", value: "2")],
                          json: #"{"Items":[{"Id":"movie","Type":"Movie"}],"TotalRecordCount":1}"#)
                http.stub(pathSuffix: "/Playlists/list/Items",
                          json: #"{"Items":[{"Id":"movie","Type":"Movie"}],"TotalRecordCount":1}"#)
                let playlists = try XCTUnwrap(group.directories.first { $0.kind == .playlists })
                let page = try await playlists.page(in: library, after: [])
                XCTAssertEqual(page.sources, [
                    HomeContentSource(feed: .playlist("list"), accountID: library.account.id, serverUserID: "viewer",
                                      libraryID: "2", title: "Weekend")
                ])
                XCTAssertFalse(page.hasMore)
            }
        }
    }

    func testPlexCollectionsRejectRepeatedPageAndRetryAtSameOffset() async throws {
        try await withLibrary(.plex) { library, http in
            let path = "/library/sections/2/collections"
            let first = """
            {"MediaContainer":{"size":1,"totalSize":2,"Metadata":[{"ratingKey":"12","title":"First","type":"collection"}]}}
            """
            let second = """
            {"MediaContainer":{"size":1,"totalSize":2,"Metadata":[{"ratingKey":"13","title":"Second","type":"collection"}]}}
            """
            http.stubSequence(pathSuffix: path, jsons: [first, first, second])
            let catalog = MacRowSourceCatalog(library: library, accounts: library.customRowAccounts)
            let collections = try XCTUnwrap(catalog.groups.first?.directories.first { $0.kind == .collections })
            let page = try await collections.page(in: library, after: [])
            XCTAssertTrue(page.hasMore)
            XCTAssertEqual(page.sources, [
                HomeContentSource(feed: .collection("12"), accountID: library.account.id, serverUserID: "viewer",
                                  libraryID: "2", title: "First")
            ])
            do {
                _ = try await collections.page(in: library, after: page.sources)
                XCTFail("Accepted a duplicate collection")
            } catch AppError.invalidResponse {}
            let retry = try await collections.page(in: library, after: page.sources)
            XCTAssertEqual(retry.sources.map(\.feed), [.collection("13")])
            XCTAssertFalse(retry.hasMore)
            XCTAssertEqual(http.sentQueryItems.compactMap { query in
                query.first { $0.name == "X-Plex-Container-Start" }?.value
            }, ["0", "1", "1"])
        }
    }

    func testCancelledOrHiddenDirectoryNeverStartsAProviderRequest() async throws {
        try await withLibrary(.jellyfin) { library, http in
            let catalog = MacRowSourceCatalog(library: library, accounts: library.customRowAccounts)
            let directory = try XCTUnwrap(catalog.groups.first?.directories.first)
            let request = Task { @MainActor in try await directory.page(in: library, after: []) }
            request.cancel()
            do {
                _ = try await request.value
                XCTFail("Published a cancelled request")
            } catch is CancellationError {}
            library.home.setEnabled(false, for: "\(library.account.id):2")
            do {
                _ = try await directory.page(in: library, after: [])
                XCTFail("Queried a library hidden after opening the picker")
            } catch AppError.accessRestricted {}
            XCTAssertTrue(http.sentPaths.isEmpty)
        }
    }

    private func withLibrary(_ kind: ProviderKind, run: (MacLibrary, StubHTTPClient) async throws -> Void) async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "server", name: "Fixture", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: kind)
        let session = UserSession(server: server, userID: "viewer", userName: "Guest", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(session).account
        let http = StubHTTPClient()
        let viewer = MacViewer(profileID: "guest", defaults: defaults)
        let library = try MacLibrary(account: account, store: store, http: http, profileID: viewer.profileID, viewer: viewer)
        defer { library.deactivate() }
        library.libraries = [.init(id: "2", title: "Movies", kind: .movie)]
        try await run(library, http)
    }
}
