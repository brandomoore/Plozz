#if canImport(MediaPlayer)
import MediaPlayer
import AVFoundation
import XCTest
@testable import CoreUI

@MainActor
final class NowPlayingSessionTests: XCTestCase {
    func testPerPlayerSessionFollowsRuntimeAvailabilityAndUnbinds() {
        let player = AVPlayer()
        player.isMuted = true
        let backend = MediaPlayerNowPlayingBackend()
        backend.bind(player: player)
        if NSClassFromString("MPNowPlayingSession") != nil {
            XCTAssertTrue(backend.session?.players.first === player)
            XCTAssertEqual(backend.session?.automaticallyPublishesNowPlayingInfo, false)
        } else {
            XCTAssertNil(backend.session)
        }
        backend.bind(player: nil)
        XCTAssertNil(backend.session)
    }

    func testMissingPerPlayerSessionKeepsCommandsOnSharedCenter() {
        let player = AVPlayer()
        player.isMuted = true
        let backend = MediaPlayerNowPlayingBackend { _ in nil }
        let session = NowPlayingSession(ownership: NowPlayingOwnership(), backend: backend)
        session.activate(onCommand: { _ in }, onResigned: {})
        defer { session.invalidate() }
        session.bind(player: player)
        let commands = MPRemoteCommandCenter.shared()
        session.publish([:], state: .playing, transport: .init(canPlay: false, canPause: true))
        XCTAssertFalse(commands.playCommand.isEnabled)
        XCTAssertTrue(commands.pauseCommand.isEnabled)
        session.publish([:], state: .paused, transport: .init(canPlay: true, canPause: false))
        XCTAssertTrue(commands.playCommand.isEnabled)
        XCTAssertFalse(commands.pauseCommand.isEnabled)
    }

    #if os(tvOS)
    func testPausedVideoOffersResumeWithoutAdvertisingAnotherPause() {
        let session = NowPlayingSession()
        session.activate(onCommand: { _ in }, onResigned: {})
        defer { session.invalidate() }
        let commands = MPRemoteCommandCenter.shared()
        let video = [MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue]
        session.publish(video, state: .playing, transport: .init())
        XCTAssertTrue(commands.pauseCommand.isEnabled)
        session.publish(video, state: .paused, transport: .init(canPause: false))
        XCTAssertFalse(commands.pauseCommand.isEnabled)
        XCTAssertTrue(commands.playCommand.isEnabled)
        XCTAssertTrue(commands.togglePlayPauseCommand.isEnabled)
        session.publish(video, state: .playing, transport: .init())
        XCTAssertTrue(commands.pauseCommand.isEnabled)
    }
    #endif

    func testSpokenTransportUsesOnlyTheCurrentOwnersAdvertisedCommands() throws {
        let player = AVPlayer()
        player.isMuted = true
        let music = NowPlayingSession(ownership: .shared, backend: Backend())
        let video = NowPlayingSession(ownership: .shared, backend: Backend())
        defer { music.invalidate(); video.invalidate() }
        var received: [NowPlayingCommand] = []
        music.activate(onCommand: { received.append($0) }, onResigned: {})
        music.bind(player: player)
        music.publish([:], state: .paused, transport: .init(hasNext: true))
        try NowPlayingSession.perform(.nextTrack)
        XCTAssertThrowsError(try NowPlayingSession.perform(.seek(5)))
        try NowPlayingSession.setPlaybackVolume(0)
        XCTAssertEqual(player.volume, 0)
        video.activate(onCommand: { received.append($0) }, onResigned: {})
        video.publish([:], state: .playing, transport: .init(canSeek: true, skipBackward: 15))
        XCTAssertThrowsError(try NowPlayingSession.setPlaybackVolume(50))
        XCTAssertThrowsError(try NowPlayingSession.perform(.nextTrack))
        XCTAssertThrowsError(try NowPlayingSession.perform(.seek(.nan)))
        try NowPlayingSession.skip(forward: false)
        video.publish([:], state: .paused, transport: .init(canPause: false))
        try NowPlayingSession.perform(.pause)
        video.invalidate()
        XCTAssertThrowsError(try NowPlayingSession.perform(.play))
        XCTAssertEqual(received, [.nextTrack, .skip(-15)])
    }

    func testNewOwnerResignsPreviousPlayerAndRejectsItsLateMetadata() {
        let ownership = NowPlayingOwnership()
        let musicBackend = Backend()
        let videoBackend = Backend()
        let music = NowPlayingSession(ownership: ownership, backend: musicBackend)
        let video = NowPlayingSession(ownership: ownership, backend: videoBackend)
        var resigned = false
        music.activate(onCommand: { _ in }, onResigned: { resigned = true })
        music.publish(["title": "Music"], state: .playing, transport: .init())

        video.activate(onCommand: { _ in }, onResigned: {})
        video.publish(["title": "Video"], state: .playing, transport: .init(canSeek: true))
        music.publish(["title": "Late artwork"], state: .paused, transport: .init())
        music.invalidate()

        XCTAssertTrue(resigned)
        XCTAssertFalse(music.isActive)
        XCTAssertTrue(video.isActive)
        XCTAssertEqual(musicBackend.publications.count, 1)
        XCTAssertEqual(musicBackend.clearCount, 1)
        XCTAssertEqual(videoBackend.publications.last?["title"] as? String, "Video")
        XCTAssertEqual(videoBackend.clearCount, 0)
        XCTAssertEqual(videoBackend.transport, .init(canSeek: true))
        video.invalidate()
    }

    func testQueuedCommandCannotCrossAnOwnershipOrActivationChange() async throws {
        let ownership = NowPlayingOwnership()
        let backend = Backend()
        let session = NowPlayingSession(ownership: ownership, backend: backend)
        var received: [NowPlayingCommand] = []
        session.activate(onCommand: { received.append($0) }, onResigned: {})
        let oldHandler = try XCTUnwrap(backend.handler)
        oldHandler(.play)
        session.invalidate()

        let delivered = expectation(description: "Current activation receives pause")
        session.activate(onCommand: {
            received.append($0)
            delivered.fulfill()
        }, onResigned: {})
        oldHandler(.nextTrack)
        backend.handler?(.pause)
        await fulfillment(of: [delivered], timeout: 1)

        XCTAssertEqual(received, [.pause])
        session.invalidate()
    }

    func testRepeatedActivationDoesNotInstallDuplicateTargets() {
        let backend = Backend()
        let session = NowPlayingSession(ownership: NowPlayingOwnership(), backend: backend)
        session.activate(onCommand: { _ in }, onResigned: {})
        session.activate(onCommand: { _ in }, onResigned: {})

        XCTAssertEqual(backend.installCount, 1)
        session.invalidate()
        session.invalidate()
        XCTAssertEqual(backend.clearCount, 1)
    }

    func testDelayedDeinitCannotClearTheNewOwner() async {
        let ownership = NowPlayingOwnership()
        let oldBackend = Backend()
        let nextBackend = Backend()
        var old: NowPlayingSession? = NowPlayingSession(ownership: ownership, backend: oldBackend)
        old?.activate(onCommand: { _ in }, onResigned: {})
        weak var released = old
        old = nil
        XCTAssertNil(released)

        let next = NowPlayingSession(ownership: ownership, backend: nextBackend)
        next.activate(onCommand: { _ in }, onResigned: {})
        next.publish(["title": "Next"], state: .playing, transport: .init())
        await Task.yield()

        XCTAssertTrue(next.isActive)
        XCTAssertEqual(oldBackend.clearCount, 0)
        XCTAssertEqual(nextBackend.clearCount, 0)
        next.invalidate()
    }

    func testRapidStationSwitchesRejectLatePlayerBindings() {
        let ownership = NowPlayingOwnership()
        var previous: NowPlayingSession?
        var previousBackend: Backend?
        for _ in 0..<3 {
            let backend = Backend()
            let current = NowPlayingSession(ownership: ownership, backend: backend)
            let player = AVPlayer()
            previous?.invalidate()
            current.activate(onCommand: { _ in }, onResigned: {})
            current.bind(player: player)
            previous?.bind(player: player)
            previous?.invalidate()
            XCTAssertNil(previousBackend?.player)
            XCTAssertTrue(backend.player === player)
            XCTAssertEqual(backend.clearCount, 0)
            previous = current
            previousBackend = backend
        }
        previous?.invalidate()
    }

    private final class Backend: NowPlayingBackend {
        var player: AVPlayer?
        func bind(player: AVPlayer?) { self.player = player }
        var handler: (@Sendable (NowPlayingCommand) -> Void)?
        var publications: [[String: Any]] = []
        var transport = NowPlayingTransport()
        var installCount = 0
        var clearCount = 0

        func install(_ handler: @escaping @Sendable (NowPlayingCommand) -> Void) {
            self.handler = handler
            installCount += 1
        }

        func publish(_ info: [String: Any], state: MPNowPlayingPlaybackState, transport: NowPlayingTransport) {
            publications.append(info)
            self.transport = transport
        }

        func removeHandlers() {
            handler = nil
        }

        func clear() {
            player = nil
            clearCount += 1
        }
    }
}
#endif
