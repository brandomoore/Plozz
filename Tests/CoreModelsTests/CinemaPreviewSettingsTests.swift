import CoreModels
import XCTest

final class CinemaPreviewSettingsTests: XCTestCase {
    func testOnlyExplicitUnambiguousFolderMovieTagsAllowLookup() {
        XCTAssertEqual(CinemaPreview.folderMovieID(in: "Trailer [TMDb-123]"), 123)
        XCTAssertEqual(CinemaPreview.folderMovieID(in: "Trailer [TMDb-123].mp4"), 123)
        for name in ["Movie (2027)", "[tmdb-0]", "[tmdb-1] [tmdb-2]", "[tmdb-12] extra", "[tmdb-+1]"] {
            XCTAssertNil(CinemaPreview.folderMovieID(in: name))
        }
    }

    func testExistingTrailerLibraryRemainsRootOnly() throws {
        let json = #"{"isEnabled":true,"trailerFolderKey":"nas:root"}"#
        let settings = try JSONDecoder().decode(CinemaPreviewSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.trailerFolder, .init(libraryKey: "nas:root"))
    }

    func testMissingPreferenceInheritsAutomaticButSavedOffAndUnknownSettingsStayOff() throws {
        let older = try JSONDecoder().decode(PlaybackSettings.self, from: Data(#"{"showUpNextCard":false}"#.utf8))
        XCTAssertFalse(older.showUpNextCard)
        XCTAssertEqual(older.cinemaPreviews, CinemaPreviewSettings(
            isEnabled: true, source: .automatic, playBefore: .movies, trailerCount: 1
        ))
        let saved = #"{"cinemaPreviews":{"isEnabled":false,"source":"automatic","trailerCount":3,"playBefore":"both"}}"#
        let playback = try JSONDecoder().decode(PlaybackSettings.self, from: Data(saved.utf8))
        XCTAssertEqual(playback.cinemaPreviews, CinemaPreviewSettings(
            isEnabled: false, source: .automatic, playBefore: .both, trailerCount: 3
        ))
        for json in [
            #"{"showUpNextCard":false,"cinemaPreviews":null}"#,
            #"{"showUpNextCard":false,"cinemaPreviews":{"source":"automatic"}}"#,
            #"{"showUpNextCard":false,"cinemaPreviews":{"isEnabled":true,"source":"future"}}"#
        ] {
            let playback = try JSONDecoder().decode(PlaybackSettings.self, from: Data(json.utf8))
            XCTAssertFalse(playback.showUpNextCard)
            XCTAssertFalse(playback.cinemaPreviews.isEnabled)
        }
    }

    func testPlexPreRollOnlyDoesNotBecomeAnEmptyPlozzQueue() throws {
        let json = #"{"cinemaPreviews":{"isEnabled":true,"trailerCount":0}}"#
        var settings = try JSONDecoder().decode(PlaybackSettings.self, from: Data(json.utf8)).cinemaPreviews
        XCTAssertTrue(settings.isEnabled)
        XCTAssertEqual(settings.source, .server)
        XCTAssertEqual(settings.trailerCount, 0)
        settings.source = .plozz
        XCTAssertEqual(settings.trailerCount, 2)
        settings.trailerCount = -1
        XCTAssertEqual(settings.trailerCount, 1)
        settings.trailerCount = 20
        XCTAssertEqual(settings.trailerCount, 5)
        let invalid = #"{"source":"plozz","trailerCount":0}"#
        XCTAssertEqual(try JSONDecoder().decode(CinemaPreviewSettings.self, from: Data(invalid.utf8)).trailerCount, 1)
    }

    @MainActor
    func testChangesPersistAndTransferOnlyWithTheSelectedPlaybackProfile() throws {
        let suite = "CinemaPreviewSettings-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let primary = PlaybackSettingsStore(defaults: defaults)
        let guest = PlaybackSettingsStore(defaults: defaults, namespace: "guest")
        let model = PlaybackSettingsModel(store: guest)
        let previews = CinemaPreviewSettings(
            isEnabled: true, source: .plozz, playBefore: .both, trailerCount: 4,
            hideWatchedMovies: false, hideWatchedTrailers: false,
            libraries: .init(order: ["b:movies", "a:movies"], hidden: ["a:movies"]),
            trailerFolder: .init(libraryKey: "nas:trailers", path: [.init(id: "a", title: "Upcoming")], includeSubfolders: true)
        )
        model.settings.cinemaPreviews = previews
        XCTAssertEqual(guest.load().cinemaPreviews, previews)
        let entries = ProfileSettingsTransfer.capture(namespace: "guest", defaults: defaults)
        ProfileSettingsTransfer.apply(entries, namespace: "receiver", defaults: defaults)
        XCTAssertEqual(PlaybackSettingsStore(defaults: defaults, namespace: "receiver").load().cinemaPreviews, previews)
        XCTAssertEqual(primary.load().cinemaPreviews, .init(source: .automatic, trailerCount: 1))
        let primaryModel = PlaybackSettingsModel(store: primary)
        primaryModel.settings.cinemaPreviews.isEnabled = false
        XCTAssertFalse(primary.load().cinemaPreviews.isEnabled)
        XCTAssertEqual(guest.load().cinemaPreviews, previews)
    }
}
