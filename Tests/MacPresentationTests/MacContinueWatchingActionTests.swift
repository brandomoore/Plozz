import CoreModels
import CoreNetworking
import FeatureAuthCore
import XCTest
@testable import AppShellMac

@MainActor
final class MacContinueWatchingActionTests: XCTestCase {
    private func library(_ kind: ProviderKind, http: StubHTTPClient,
                         localState: DurableLocalStateStore? = nil) throws -> MacLibrary {
        let server = MediaServer(id: "server", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: kind)
        let login = UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        let store = AccountStore(secureStore: InMemorySecureStore())
        let account = try store.registerAuthenticatedSession(login).account
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: ProfileStore.defaultProfileID, defaults: defaults)
        return try MacLibrary(account: account, store: store, http: http, localState: localState, viewer: viewer)
    }

    func testExplicitUnwatchedDoesNotInvertAnInProgressMovieToWatched() async throws {
        let http = StubHTTPClient()
        let path = "/Users/viewer/PlayedItems/movie"
        http.stub(pathSuffix: path, json: "{}")
        let root = try library(.jellyfin, http: http)
        defer { root.deactivate() }
        let movie = MediaItem(id: "movie", title: "Film", kind: .movie, resumePosition: 120,
                              sourceAccountID: root.account.id)
        let target = try XCTUnwrap(MacContinueWatchingTarget(item: movie, root: root) { true })
        let revision = root.revision
        try await target.perform(.action(.markUnwatched)) { _, _ in XCTFail(); return false }
        try await target.perform(.action(.markWatched)) { _, _ in XCTFail(); return false }
        XCTAssertEqual(http.sentPaths, [path, path])
        XCTAssertEqual(http.sentMethods, [.delete, .post])
        XCTAssertNotEqual(root.revision, revision)
    }

    func testEmbyNextUpDismissalUsesOnlyHideFromResume() async throws {
        let http = StubHTTPClient()
        let path = "/Users/viewer/Items/episode/HideFromResume"
        http.stub(pathSuffix: path, json: "{}")
        let root = try library(.emby, http: http)
        defer { root.deactivate() }
        let episode = MediaItem(id: "episode", title: "Pilot", kind: .episode, sourceAccountID: root.account.id)
        let target = try XCTUnwrap(MacContinueWatchingTarget(item: episode, root: root) { true })
        let revision = root.revision
        try await target.perform(.action(.removeFromContinueWatching)) { _, _ in XCTFail(); return false }
        XCTAssertEqual(http.sentPaths, [path])
        XCTAssertEqual(http.sentMethods, [.post])
        XCTAssertNotEqual(root.revision, revision)
    }

    func testPlexDismissalUsesTheLocalRatingKeyWithoutAWatchlistGUID() async throws {
        let http = StubHTTPClient()
        let path = "/actions/removeFromContinueWatching"
        http.stub(pathSuffix: path, json: "{}")
        let root = try library(.plex, http: http)
        defer { root.deactivate() }
        let movie = MediaItem(id: "42", title: "Film", kind: .movie, resumePosition: 120,
                              sourceAccountID: root.account.id)
        let target = try XCTUnwrap(MacContinueWatchingTarget(item: movie, root: root) { true })
        XCTAssertFalse(target.needsWatchlistLookup)
        XCTAssertFalse(target.actions.contains(.addToWatchlist))
        try await target.perform(.action(.removeFromContinueWatching)) { _, _ in XCTFail(); return false }
        XCTAssertEqual(http.sentPaths, [path])
        XCTAssertEqual(http.sentMethods, [.put])
        XCTAssertEqual(http.sentQueryItems.first?.first { $0.name == "ratingKey" }?.value, "42")
    }

    func testJellyfinEpisodeDismissalRequiresStorageAndConfirmationThenFiltersNextUp() async throws {
        let http = StubHTTPClient()
        let json = #"{"Id":"episode","Type":"Episode","Name":"Pilot","UserData":{"Played":false}}"#
        http.stub(pathSuffix: "/Items/episode", json: json)
        http.stub(pathSuffix: "/Shows/NextUp", json: #"{"Items":[\#(json)]}"#)
        let unavailable = try library(.jellyfin, http: http)
        defer { unavailable.deactivate() }
        let episode = MediaItem(id: "episode", title: "Pilot", kind: .episode)
        let unsupported = try XCTUnwrap(MacContinueWatchingTarget(item: episode.taggingSource(unavailable.account.id),
                                                                  root: unavailable) { true })
        XCTAssertFalse(unsupported.actions.contains(.removeFromContinueWatching))
        let state = try DurableLocalStateStore(secureStore: InMemorySecureStore())
        let root = try library(.jellyfin, http: http, localState: state)
        defer { root.deactivate() }
        let target = try XCTUnwrap(MacContinueWatchingTarget(item: episode.taggingSource(root.account.id), root: root) { true })
        let revision = root.revision
        try await target.perform(.action(.removeFromContinueWatching)) { _, _ in false }
        XCTAssertTrue(http.sentPaths.isEmpty)
        XCTAssertEqual(root.revision, revision)
        try await target.perform(.action(.removeFromContinueWatching)) { _, _ in true }
        let next = try await root.provider.homeNextUp(libraryID: "shows", limit: 1)
        XCTAssertTrue(next.isEmpty)
        XCTAssertTrue(http.sentMethods.allSatisfy { $0 == .get })
    }

    func testEpisodeWatchlistResolvesAndChangesOnlyTheOwningSeries() async throws {
        let http = StubHTTPClient()
        let show = #"{"Items":[{"Id":"series","Type":"Series","Name":"Show","UserData":{"IsFavorite":true}}],"TotalRecordCount":1}"#
        http.stub(pathSuffix: "/Users/viewer/Items", json: show)
        http.stub(pathSuffix: "/Users/viewer/FavoriteItems/series", json: "{}")
        let root = try library(.jellyfin, http: http)
        defer { root.deactivate() }
        let episode = MediaItem(id: "episode", title: "Pilot", kind: .episode, seriesID: "series",
                                sourceAccountID: root.account.id)
        let target = try XCTUnwrap(MacContinueWatchingTarget(item: episode, root: root) { true })
        XCTAssertEqual(target.show?.sourceAccountID, root.account.id)
        try await target.perform(.resolveWatchlist) { action, subject in
            XCTAssertEqual(action, .removeFromWatchlist)
            XCTAssertEqual(subject.id, target.show?.id)
            return true
        }
        XCTAssertEqual(http.sentPaths.last, "/Users/viewer/FavoriteItems/series")
        XCTAssertEqual(http.sentMethods.last, .delete)
    }

    func testMergedFavoriteOnAnotherAccountDoesNotOfferRemovalOnThisOne() async throws {
        let http = StubHTTPClient()
        let path = "/Users/viewer/FavoriteItems/movie"
        http.stub(pathSuffix: path, json: "{}")
        let root = try library(.jellyfin, http: http)
        defer { root.deactivate() }
        let movie = MediaItem(id: "movie", title: "Film", kind: .movie, sourceAccountID: root.account.id,
                              isFavorite: true, sources: [
                                .init(accountID: root.account.id, itemID: "movie", kind: .movie),
                                .init(accountID: "other", itemID: "movie", kind: .movie, isFavorite: true)
                              ])
        let target = try XCTUnwrap(MacContinueWatchingTarget(item: movie, root: root) { true })
        XCTAssertFalse(target.actions.contains(.removeFromWatchlist))
        try await target.perform(.action(.addToWatchlist)) { _, _ in XCTFail(); return false }
        XCTAssertEqual(http.sentPaths, [path])
        XCTAssertEqual(http.sentMethods, [.post])
    }

    func testStaleMenuAndMissingSourceCannotWriteToTheCurrentAccount() async throws {
        let http = StubHTTPClient()
        let root = try library(.jellyfin, http: http)
        defer { root.deactivate() }
        let movie = MediaItem(id: "movie", title: "Film", kind: .movie, resumePosition: 120)
        XCTAssertNil(MacContinueWatchingTarget(item: movie, root: root) { true })
        XCTAssertNil(MacContinueWatchingTarget(item: movie.taggingSource("other"), root: root) { true })
        var current = true
        let target = try XCTUnwrap(MacContinueWatchingTarget(item: movie.taggingSource(root.account.id), root: root) { current })
        do {
            try await target.perform(.action(.removeFromContinueWatching)) { _, _ in
                current = false
                return true
            }
            XCTFail("The viewer changed during confirmation")
        } catch AppError.accessRestricted {}
        XCTAssertTrue(http.sentPaths.isEmpty)
    }

    func testMetadataRefreshUsesOnlyTheTaggedProviderAndNeverAnExternalTitle() async throws {
        for kind in [ProviderKind.jellyfin, .emby, .plex] {
            let http = StubHTTPClient()
            let root = try library(kind, http: http)
            defer { root.deactivate() }
            let item = MediaItem(id: "42", title: "Show", kind: .series, sourceAccountID: root.account.id)
            let path = kind == .plex ? "/library/metadata/42" : kind == .emby ? "/Users/viewer/Items/42" : "/Users/viewer/Items"
            let record = #"{"Id":"42","Type":"Series","Name":"Updated"}"#
            http.stub(pathSuffix: path, json: kind == .plex
                ? #"{"MediaContainer":{"Metadata":[{"ratingKey":"42","type":"show","title":"Updated"}]}}"#
                : kind == .emby ? record : #"{"Items":[\#(record)]}"#)
            var current = true
            let target = try XCTUnwrap(MacProviderActionTarget(item: item, root: root) { current })
            let revision = root.revision
            XCTAssertEqual(target.actions, [.refreshMetadata, .dropShow])
            try await target.perform(.refreshMetadata) { true }
            XCTAssertNotEqual(root.revision, revision)
            do {
                try await target.perform(.refreshMetadata) { false }
                XCTFail("A revoked grant refreshed the title")
            } catch AppError.accessRestricted {}
            current = false
            XCTAssertTrue(target.actions.isEmpty)
            do {
                try await target.perform(.refreshMetadata) { true }
                XCTFail("A retired menu refreshed the title")
            } catch AppError.accessRestricted {}
            XCTAssertNil(MacProviderActionTarget(item: item.taggingSource("other"), root: root) { true })
            var external = item
            external.locallyValidatedPlayableSource = false
            XCTAssertNil(MacProviderActionTarget(item: external, root: root) { true })
            XCTAssertEqual(http.sentPaths, [path])
            XCTAssertEqual(http.sentMethods, [.get])
        }
    }

    func testWatchedThroughStopsAtRevocationAndTrackerOnlyNeverWritesServerHistory() async throws {
        let http = StubHTTPClient()
        let root = try library(.jellyfin, http: http)
        defer { root.deactivate() }
        let episodes = ["a", "b", "c"].map {
            MediaItem(id: $0, title: $0, kind: .episode, seriesID: "show", seasonID: "season", sourceAccountID: root.account.id)
        }
        for episode in episodes { http.stub(pathSuffix: "/PlayedItems/\(episode.id)", json: "{}") }
        func target(_ rows: [MediaItem]) throws -> MacProviderActionTarget {
            try XCTUnwrap(MacProviderActionTarget(item: episodes[1], root: root, context: .init(orderedSiblings: rows)) { true })
        }
        let menu = try target(episodes)
        XCTAssertEqual(menu.actions, [.markWatchedUpToHere, .refreshMetadata, .dropShow])
        let mixed = try target([episodes[0].taggingSource("other"), episodes[1]])
        XCTAssertFalse(mixed.actions.contains(.markWatchedUpToHere))
        let hidden = try XCTUnwrap(MacProviderActionTarget(item: episodes[1].taggingLibrary("visible"), root: root,
            context: .init(orderedSiblings: [episodes[0].taggingLibrary("hidden"), episodes[1].taggingLibrary("visible")])) { true })
        root.home.setEnabled(false, for: "\(root.account.id):hidden")
        XCTAssertEqual(hidden.actions, [.refreshMetadata, .dropShow])
        root.home.setEnabled(true, for: "\(root.account.id):hidden")
        root.playback.trackerWatchHistory.setEnabled(true)
        XCTAssertNil(root.trackers)
        XCTAssertEqual(menu.actions, [.refreshMetadata, .dropShow])
        let show = MediaItem(id: "show", title: "Show", kind: .series, sourceAccountID: root.account.id)
        let seriesMenu = try XCTUnwrap(MacProviderActionTarget(item: show, root: root) { true })
        XCTAssertEqual(seriesMenu.actions, [.refreshMetadata, .dropShow])
        do {
            try await menu.perform(.markWatchedUpToHere) { true }
            XCTFail("A tracker-only batch needs a tracker destination")
        } catch AppError.accessRestricted {}
        XCTAssertTrue(http.sentPaths.isEmpty)
        root.playback.trackerWatchHistory.setEnabled(false)
        do {
            try await menu.perform(.markWatchedUpToHere) { http.sentPaths.isEmpty }
            XCTFail("A revoked account finished the batch")
        } catch AppError.accessRestricted {}
        XCTAssertEqual(http.sentPaths, ["/Users/viewer/PlayedItems/a"])
    }
}
