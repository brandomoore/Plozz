import CoreModels
import struct CoreModels.MusicTrack
import FeatureAuthCore
import SharedRendering
import SwiftUI
import XCTest
@testable import AppShellMac
@testable import EnginePlozzigenMac
@testable import FeatureMusicCore

@MainActor
final class MacMusicParityTests: XCTestCase {
    private func session() throws -> MacSession {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore())
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        return session
    }

    func testMusicAppearanceFollowsViewerAndGradientUnlessOverridden() throws {
        let session = try session()
        let firstID = session.profileID
        let first = try XCTUnwrap(session.musicPlayer)
        first.appearance = .pureBlack
        session.addProfile(named: "Guest")
        let guest = try XCTUnwrap(session.musicPlayer)
        XCTAssertFalse(first === guest)
        XCTAssertEqual(guest.appearance, .matchTheme)
        XCTAssertEqual(MacMusicStyle(guest.appearance, palette: .light, gradientEnabled: true).appearance, .artwork)
        XCTAssertEqual(MacMusicStyle(guest.appearance, palette: .light, gradientEnabled: false).scheme, .light)
        guest.appearance = .dark
        XCTAssertEqual(MacMusicStyle(guest.appearance, palette: .light, gradientEnabled: true).appearance, .dark)
        session.select(profile: firstID)
        XCTAssertEqual(session.musicPlayer?.appearance, .pureBlack)
    }

    func testPlaylistMetadataFillsLyricsQueryWithoutReplacingIdentity() {
        var entry = MusicTrack(id: "1", title: "Song", albumTitle: "My album", sourceAccountID: "first")
        entry.playlistEntryID = "second-copy"
        let details = MusicTrack(id: "1", title: "Other title", albumTitle: "Album", artistName: "Band",
                                 duration: 186, sourceAccountID: "first")
        let resolved = entry.fillingMusicDetails(from: details)
        XCTAssertTrue(entry.isSameQueueEntry(as: resolved))
        XCTAssertEqual(resolved.title, "Song")
        XCTAssertEqual(resolved.albumTitle, "My album")
        XCTAssertEqual(resolved.artistName, "Band")
        XCTAssertEqual(resolved.duration, 186)
        XCTAssertEqual(entry.fillingMusicDetails(from: details.taggingSource("second")), entry)
    }

    func testLyricsPreferServerTimingThenOnlineTimingThenServerText() async throws {
        let track = MusicTrack(id: "1", title: "Song", artistName: " Band ")
        let timed = Lyrics(lines: [.init(text: "Words", start: 2)], source: .plex)
        let plain = Lyrics(plainText: "Words").taggingSource(.jellyfin)
        var queries: [String] = []
        for server in [timed, plain, nil] {
            let result = try await MusicLyricsLookup.resolve(
                track: track, isCurrent: { true }, allowsFallback: { true }, server: { server }
            ) { artist in
                queries.append(artist)
                return (timed.taggingSource(.lrclib), true)
            }
            XCTAssertEqual(result?.source, server == timed ? .plex : .lrclib)
        }
        XCTAssertEqual(queries, ["Band", "Band"])
        let retained = try await MusicLyricsLookup.resolve(
            track: track, isCurrent: { true }, allowsFallback: { true }, server: { plain }
        ) { _ in (nil, false) }
        XCTAssertEqual(retained, plain)
        let recovered = try await MusicLyricsLookup.resolve(
            track: track, isCurrent: { true }, allowsFallback: { true }, server: { throw AppError.serverUnreachable }
        ) { _ in (timed.taggingSource(.lrclib), true) }
        XCTAssertEqual(recovered?.source, .lrclib)
    }

    func testLyricsDoNotDiscloseDisabledCancelledOrUnauthorizedQueries() async throws {
        let track = MusicTrack(id: "1", title: "Song", artistName: "Band")
        let disabled = try await MusicLyricsLookup.resolve(
            track: track, isCurrent: { true }, allowsFallback: { false }, server: { nil }
        ) { _ in XCTFail("Disabled lookup"); return (nil, true) }
        XCTAssertNil(disabled)
        for problem in [AppError.unauthorized, .accessRestricted, .cancelled] {
            do {
                _ = try await MusicLyricsLookup.resolve(
                    track: track, isCurrent: { true }, allowsFallback: { true }, server: { throw problem }
                ) { _ in XCTFail("Disclosed a restricted query"); return (nil, true) }
                XCTFail("Expected \(problem)")
            } catch { XCTAssertEqual(error as? AppError, problem) }
        }
        var current = true
        do {
            _ = try await MusicLyricsLookup.resolve(
                track: track, isCurrent: { current }, allowsFallback: { true }, server: { nil }
            ) { _ in
                current = false
                return (Lyrics(plainText: "Late response"), true)
            }
            XCTFail("Published lyrics for a retired player")
        } catch { XCTAssertEqual(error as? AppError, .accessRestricted) }
    }

    func testQueueDragAndCompletionKeepOccurrenceAndRejectRetiredEvents() async throws {
        let session = try session()
        let server = try LoopbackHTTPServer { request in
            let id = request.target.prefix { $0 != "?" }.split(separator: "/").last ?? ""
            return .json(#"{"Id":"\#(id)","Name":"Song","Type":"Audio","Container":"wav"}"#)
        }
        addTeardownBlock { await server.stop() }
        let source = MediaServer(id: "music", name: "Music", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: source, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        defer { session.cancelPreparation(); session.closePlayer(); session.library?.deactivate() }
        func preparedPlayer() async throws -> MacPlayer {
            let deadline = ContinuousClock.now + .seconds(5)
            while session.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(session.busy)
            return try XCTUnwrap(session.player)
        }
        let song = MusicTrack(id: "1", title: "Song")
        session.playTracks([song, song, song], startingAt: 0)
        let first = try await preparedPlayer()
        let ids = session.queueOccurrences
        let drag = MacMusicQueueDrag(revision: session.musicQueueRevision, occurrence: ids[1])
        XCTAssertFalse(session.moveMusic(drag, to: ids[0], for: first))
        XCTAssertTrue(session.moveMusic(drag, to: ids[2], for: first))
        XCTAssertEqual(session.queueOccurrences, [ids[0], ids[2], ids[1]])
        XCTAssertFalse(session.moveMusic(drag, to: ids[2], for: first))
        session.playTracks([song], startingAt: 0)
        XCTAssertTrue(session.player === first)
        XCTAssertEqual(session.musicPanel, .artwork)
        session.editQueue(.play(ids[1]), for: first)
        let last = try await preparedPlayer()
        session.finished(first)
        XCTAssertFalse(session.musicFinished)
        session.finished(last)
        XCTAssertTrue(session.musicFinished)
        XCTAssertTrue(session.player === last)
        XCTAssertEqual(session.queueOccurrences, [ids[0], ids[2], ids[1]])
        XCTAssertEqual(session.queueIndex, 2)
        session.repeatMode = .all
        session.finished(last)
        XCTAssertFalse(session.busy)
        session.toggleMusic(last)
        let replay = try await preparedPlayer()
        XCTAssertFalse(replay === last)
        XCTAssertFalse(session.musicFinished)
        XCTAssertEqual(session.queueIndex, 2)
        session.finished(last)
        XCTAssertTrue(session.player === replay)
        session.closePlayer()
        XCTAssertTrue(session.queue.isEmpty)
    }
}
