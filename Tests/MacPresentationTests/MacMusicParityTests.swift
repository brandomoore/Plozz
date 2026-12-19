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
        XCTAssertEqual(guest.appearance.resolved(palette: .light, gradientEnabled: true), .artwork)
        XCTAssertEqual(guest.appearance.resolved(palette: .light, gradientEnabled: false), .light)
        guest.appearance = .dark
        XCTAssertEqual(guest.appearance.resolved(palette: .light, gradientEnabled: true), .dark)
        session.select(profile: firstID)
        XCTAssertEqual(session.musicPlayer?.appearance, .pureBlack)
    }

    func testNowPlayingRemembersLyricsPerViewerWithoutChangingOnlineLookup() throws {
        let session = try session()
        let firstID = session.profileID
        session.showNowPlaying()
        XCTAssertEqual(session.musicPanel, .artwork)
        session.musicPanel = .lyrics
        session.musicPanel = nil

        session.addProfile(named: "Guest")
        let guestID = session.profileID
        session.showNowPlaying()
        XCTAssertEqual(session.musicPanel, .artwork)
        session.musicPanel = .lyrics
        session.musicPanel = .artwork
        XCTAssertTrue(session.allowsLyricsFallback)

        session.select(profile: firstID)
        XCTAssertNil(session.musicPanel)
        session.showNowPlaying()
        XCTAssertEqual(session.musicPanel, .lyrics)
        session.select(profile: guestID)
        session.showNowPlaying()
        XCTAssertEqual(session.musicPanel, .artwork)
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
                track: track, policy: .serverFirst, isCurrent: { true }, allowsFallback: { true }, server: { server }
            ) { artist, fullLookup in
                XCTAssertTrue(fullLookup)
                queries.append(artist)
                return (timed.taggingSource(.lrclib), true)
            }
            XCTAssertEqual(result.lyrics?.source, server == timed ? .plex : .lrclib)
        }
        XCTAssertEqual(queries, ["Band", "Band"])
        let retained = try await MusicLyricsLookup.resolve(
            track: track, policy: .serverFirst, isCurrent: { true }, allowsFallback: { true }, server: { plain }
        ) { _, _ in (nil, false) }
        XCTAssertEqual(retained.lyrics, plain)
        let recovered = try await MusicLyricsLookup.resolve(
            track: track, policy: .serverFirst, isCurrent: { true }, allowsFallback: { true },
            server: { throw AppError.serverUnreachable }
        ) { _, _ in (timed.taggingSource(.lrclib), true) }
        XCTAssertEqual(recovered.lyrics?.source, .lrclib)
    }

    func testLyricsDoNotDiscloseDisabledCancelledOrUnauthorizedQueries() async throws {
        let track = MusicTrack(id: "1", title: "Song", artistName: "Band")
        let disabled = try await MusicLyricsLookup.resolve(
            track: track, policy: .serverFirst, isCurrent: { true }, allowsFallback: { false }, server: { nil }
        ) { _, _ in XCTFail("Disabled lookup"); return (nil, true) }
        XCTAssertNil(disabled.lyrics)
        XCTAssertFalse(disabled.isAuthoritative)
        for problem in [AppError.unauthorized, .accessRestricted, .cancelled] {
            do {
                _ = try await MusicLyricsLookup.resolve(
                    track: track, policy: .serverFirst, isCurrent: { true }, allowsFallback: { true }, server: { throw problem }
                ) { _, _ in XCTFail("Disclosed a restricted query"); return (nil, true) }
                XCTFail("Expected \(problem)")
            } catch { XCTAssertEqual(error as? AppError, problem) }
        }
        var current = true
        do {
            _ = try await MusicLyricsLookup.resolve(
                track: track, policy: .serverFirst, isCurrent: { current }, allowsFallback: { true }, server: { nil }
            ) { _, _ in
                current = false
                return (Lyrics(plainText: "Late response"), true)
            }
            XCTFail("Published lyrics for a retired player")
        } catch { XCTAssertEqual(error as? AppError, .accessRestricted) }
    }

    func testLyricsPreferServerDuringGraceAndRejectDeniedPendingResult() async throws {
        let track = MusicTrack(id: "1", title: "Song", artistName: "Band")
        let timed = Lyrics(lines: [.init(text: "Words", start: 1)], source: .jellyfin)
        for denied in [false, true] {
            let server = AsyncStream<Void>.makeStream()
            let deadline = AsyncStream<Void>.makeStream()
            defer { server.continuation.finish(); deadline.continuation.finish() }
            let armed = expectation(description: "Grace period started with synced lyrics in hand")
            let lookup = Task {
                try await MusicLyricsLookup.resolve(
                    track: track, policy: .parallelSynced(allowTitleOnlyFallback: true),
                    isCurrent: { true }, allowsFallback: { true },
                    server: {
                        for await _ in server.stream {}
                        if denied { throw AppError.unauthorized }
                        return timed
                    },
                    sleep: { duration in
                        XCTAssertEqual(duration, .milliseconds(300))
                        armed.fulfill()
                        for await _ in deadline.stream {}
                    }
                ) { _, _ in (timed.taggingSource(.lrclib), true) }
            }
            await fulfillment(of: [armed], timeout: 2)
            server.continuation.finish()
            do {
                let result = try await lookup.value
                XCTAssertFalse(denied)
                XCTAssertEqual(result.lyrics, timed)
            } catch {
                XCTAssertTrue(denied)
                XCTAssertEqual(error as? AppError, .unauthorized)
            }
        }
    }

    func testLyricsGraceDoesNotWaitForUncooperativeServer() async throws {
        let track = MusicTrack(id: "1", title: "Song", artistName: "Band")
        let timed = Lyrics(lines: [.init(text: "Words", start: 1)], source: .lrclib)
        let gate = AsyncStream<Void>.makeStream()
        let started = AsyncStream<Void>.makeStream()
        let blocked = Task { for await _ in gate.stream {} }
        let resolved = expectation(description: "Timed lyrics published before the server returns")
        let cancelled = expectation(description: "Losing server was cancelled")
        let lookup = Task {
            defer { resolved.fulfill() }
            return try await MusicLyricsLookup.resolve(
                track: track, policy: .parallelSynced(allowTitleOnlyFallback: true),
                isCurrent: { true }, allowsFallback: { true },
                server: {
                    started.continuation.finish()
                    await blocked.value
                    if Task.isCancelled { cancelled.fulfill() }
                    return timed.taggingSource(.plex)
                },
                sleep: { _ in }
            ) { _, _ in
                for await _ in started.stream {}
                return (timed, true)
            }
        }
        await fulfillment(of: [resolved], timeout: 2)
        gate.continuation.finish()
        let result = try await lookup.value
        XCTAssertEqual(result.lyrics, timed)
        XCTAssertTrue(result.isAuthoritative)
        await fulfillment(of: [cancelled], timeout: 2)
    }

    func testCancellingLyricsDuringGraceDiscardsOnlineCopyAndStopsBothTasks() async {
        let track = MusicTrack(id: "1", title: "Song", artistName: "Band")
        let server = AsyncStream<Void>.makeStream()
        let deadline = AsyncStream<Void>.makeStream()
        defer { server.continuation.finish(); deadline.continuation.finish() }
        let started = expectation(description: "Both server and grace period are pending")
        started.expectedFulfillmentCount = 2
        let cancelled = expectation(description: "Server and grace period cancelled")
        cancelled.expectedFulfillmentCount = 2
        let lookup = Task {
            try await MusicLyricsLookup.resolve(
                track: track, policy: .parallelSynced(allowTitleOnlyFallback: true),
                isCurrent: { true }, allowsFallback: { true },
                server: {
                    started.fulfill()
                    for await _ in server.stream {}
                    if Task.isCancelled { cancelled.fulfill() }
                    return nil
                },
                sleep: { _ in
                    started.fulfill()
                    for await _ in deadline.stream {}
                    if Task.isCancelled { cancelled.fulfill() }
                }
            ) { _, _ in (Lyrics(lines: [.init(text: "Words", start: 1)], source: .lrclib), true) }
        }
        await fulfillment(of: [started], timeout: 2)
        lookup.cancel()
        await fulfillment(of: [cancelled], timeout: 2)
        guard case .failure(let error) = await lookup.result else { return XCTFail("Published cancelled lyrics") }
        XCTAssertTrue(error is CancellationError)
    }

    func testLyricsOnlyTrustCompleteSyncedSearchesAndRespectOptOut() async throws {
        let track = MusicTrack(id: "1", title: "Song", artistName: "Band", duration: 180)
        let plain = Lyrics(plainText: "Words")
        for fullLookup in [true, false] {
            let result = try await MusicLyricsLookup.resolve(
                track: track, policy: .parallelSynced(allowTitleOnlyFallback: fullLookup),
                isCurrent: { true }, allowsFallback: { true }, server: { plain },
                sleep: { _ in XCTFail("Plain text cannot start the grace period") }
            ) { _, allowed in
                XCTAssertEqual(allowed, fullLookup)
                return (plain, true)
            }
            XCTAssertNil(result.lyrics)
            XCTAssertEqual(result.isAuthoritative, fullLookup)
        }
        var enabled = true
        let revoked = try await MusicLyricsLookup.resolve(
            track: track, policy: .parallelSynced(allowTitleOnlyFallback: true),
            isCurrent: { true }, allowsFallback: { enabled }, server: { nil }
        ) { _, _ in
            enabled = false
            return (Lyrics(lines: [.init(text: "Words", start: 1)], source: .lrclib), true)
        }
        XCTAssertNil(revoked.lyrics)
        XCTAssertFalse(revoked.isAuthoritative)
        do {
            _ = try await MusicLyricsLookup.resolve(
                track: track, policy: .parallelSynced(allowTitleOnlyFallback: true),
                isCurrent: { true }, allowsFallback: { true }, server: { nil }
            ) { _, _ in (nil, false) }
            XCTFail("An offline fallback cannot establish that lyrics are missing")
        } catch { XCTAssertEqual(error as? AppError, .serverUnreachable) }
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
