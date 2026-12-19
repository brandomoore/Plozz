#if canImport(SwiftUI)
import CoreModels
@testable import FeatureSettings
import XCTest

final class CinemaPreviewSettingsSupportTests: XCTestCase {
    func testPlozzOnlyLibrariesDoNotImplicitlySwitchAnExistingServerSelection() throws {
        for provider in [ProviderKind.silo, .mediaShare] {
            let available = try XCTUnwrap(support([provider]))
            let saved = CinemaPreviewSettings(isEnabled: true, source: .server, trailerCount: 0)
            XCTAssertFalse(available.hasServer)
            XCTAssertFalse(available.isEnabled(saved))
            let enabled = available.enabling(saved, from: saved.source)
            XCTAssertEqual(enabled.source, .plozz)
            XCTAssertEqual(enabled.trailerCount, 2)
            XCTAssertTrue(available.isEnabled(enabled))
        }
    }

    func testAutomaticUsesOnlyEligibleProfileLibrariesAndRetainsOrderAcrossSourceChanges() throws {
        func library(_ kind: ProviderKind, _ id: String, _ type: MediaItemKind = .movie) -> AggregatedLibrary {
            AggregatedLibrary(
                accountID: kind.rawValue, accountName: "Viewer", serverName: "Server", providerKind: kind,
                library: MediaLibrary(id: id, title: "Movies", kind: type)
            )
        }
        let movies = [library(.plex, "1"), library(.jellyfin, "1"), library(.emby, "2"), library(.mediaShare, "movies")]
        let hidden = library(.plex, "3")
        let available = try XCTUnwrap(support(
            [.plex, .jellyfin, .emby, .mediaShare, .iptv],
            libraries: movies + [hidden, library(.plex, "tv", .series), library(.iptv, "vod"), library(.silo, "inactive")],
            disabled: [hidden.key]
        ))
        let keys = movies.map(\.key)
        XCTAssertEqual(available.trailerLibraries.map(\.key), keys)
        XCTAssertFalse(available.showsLibraryEditor(.init()))
        var settings = available.enabling(.init(), from: .automatic)
        XCTAssertTrue(available.showsLibraryEditor(settings))
        XCTAssertEqual(settings.libraries.sections(available: keys).enabled, keys)
        settings.libraries.apply(.init(enabled: [keys[3], keys[1], keys[0]], disabled: [keys[2]]), available: keys)
        let server = available.enabling(settings, from: .server)
        XCTAssertFalse(available.showsLibraryEditor(server))
        let restored = available.enabling(server, from: .plozz)
        XCTAssertTrue(available.showsLibraryEditor(restored))
        XCTAssertEqual(restored.libraries.sections(available: keys).enabled, [keys[3], keys[1], keys[0]])
        XCTAssertEqual(restored.libraries.hidden, [keys[2]])
        let single = try XCTUnwrap(support([.plex], libraries: [movies[0]]))
        XCTAssertFalse(single.showsLibraryEditor(restored))
        let excluded = try XCTUnwrap(support([.emby], libraries: [movies[2]]))
        XCTAssertTrue(excluded.showsLibraryEditor(restored), "The only remaining library must be recoverable.")
    }

    func testPlexOffersPreRollOnlyForMoviesWithoutHidingFiltersForOtherServers() throws {
        let plex = try XCTUnwrap(support([.plex, .silo]))
        let saved = CinemaPreviewSettings(isEnabled: true, source: .plozz, playBefore: .episodes)
        var server = plex.enabling(saved, from: .server)
        XCTAssertEqual(server.playBefore, .movies)
        XCTAssertTrue(plex.showsTrailerCount(server))
        XCTAssertTrue(plex.showsWatchedFilters(server))
        server.trailerCount = 0
        XCTAssertFalse(plex.showsWatchedFilters(server))
        for kind in [ProviderKind.jellyfin, .emby] {
            let native = try XCTUnwrap(support([kind]))
            let mixed = try XCTUnwrap(support([kind, .plex]))
            server.playBefore = .both
            XCTAssertTrue(native.hasServer)
            XCTAssertFalse(native.showsTrailerCount(server))
            XCTAssertTrue(mixed.showsTrailerCount(server))
            XCTAssertTrue(mixed.showsWatchedFilters(server))
            server.playBefore = .episodes
            XCTAssertFalse(plex.isEnabled(server))
            XCTAssertTrue(mixed.isEnabled(server))
            XCTAssertFalse(mixed.showsTrailerCount(server))
        }
    }

    func testOnlyActiveUnrestrictedVideoLibrariesContributeChoices() throws {
        XCTAssertNil(support([]))
        XCTAssertNil(support([.plex], isKids: true))
        XCTAssertNil(support([.subsonic, .iptv]))
        let movies = AggregatedLibrary(
            accountID: "iptv", accountName: "Viewer", serverName: "IPTV", providerKind: .iptv,
            library: MediaLibrary(id: "movies", title: "Movies", kind: .movie)
        )
        let vod = try XCTUnwrap(support([.iptv], libraries: [movies]))
        XCTAssertFalse(vod.hasServer)
        XCTAssertNil(support([.iptv], libraries: [movies], disabled: [movies.key]))
        var plexTV = movies
        plexTV.accountID = "plex"
        plexTV.providerKind = .plex
        plexTV.library.kind = .series
        XCTAssertFalse(try XCTUnwrap(support([.plex], libraries: [plexTV])).hasServer)
        XCTAssertNil(support([.plex], libraries: [plexTV, movies], disabled: [plexTV.key]))
    }

    private func support(
        _ providers: [ProviderKind], isKids: Bool = false,
        libraries: [AggregatedLibrary] = [], disabled: Set<String> = []
    ) -> CinemaPreviewSettingsSupport? {
        let accounts = providers.map { kind in
            Account(
                id: kind.rawValue,
                server: MediaServer(
                    id: kind.rawValue, name: "Server", baseURL: URL(string: "https://example.invalid")!, provider: kind
                ),
                userID: "viewer", userName: "Viewer", deviceID: "test"
            )
        }
        return CinemaPreviewSettingsSupport(
            isKids: isKids, accounts: accounts, libraries: libraries.isEmpty ? .idle : .loaded(libraries),
            disabledLibraryKeys: disabled
        )
    }
}
#endif
