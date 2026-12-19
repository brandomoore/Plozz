import AVFoundation
import CoreModels
import os
import XCTest
#if os(macOS)
import AppKit
import SwiftUI
@testable import EnginePlozzigenMac
#else
import UIKit
@testable import EnginePlozzigen
@testable import FeaturePlayback
#endif

#if DEBUG
@MainActor
final class PlaybackComparisonTests: XCTestCase {
    func testMutedHDPlaybackAndBidirectionalSeeks() async throws {
        try await measurePlayback()
    }

    func testMutedSoftwarePlaybackAndBidirectionalSeeks() async throws {
        try await measurePlayback(softwareFixture: true)
    }

    #if os(macOS)
    func testMutedHDPlaybackWithDirectEngineSeeks() async throws {
        try await measurePlayback(directSeeks: true)
    }
    #endif

    private func measurePlayback(directSeeks: Bool = false, softwareFixture: Bool = false) async throws {
        let bundle = Bundle(for: Self.self)
        let filename = softwareFixture ? "glow-software.mkv" : "glow-hd.mp4"
        let targets = softwareFixture ? [4.0, 1, 6, 2] : [11.0, 3, 24, 7]
        #if os(macOS)
        // The default Mac scaler can expand the 160 × 90 software control to the full display.
        var settings = PlaybackSettings.default
        settings.videoUpscaling = .off
        print("PLAYBACK_COMPARE path=\(directSeeks ? "engine" : "MacPlayer") delay=\(PlaybackControlsDelay.seconds(after: .initialPresentation))")
        let url = try XCTUnwrap(bundle.url(forResource: filename, withExtension: nil))
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        window.orderBack(nil)
        defer { window.close() }
        #else
        let url = try XCTUnwrap(bundle.url(forResource: "Fixtures", withExtension: nil)).appendingPathComponent(filename)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        #endif
        let cpu = clock()
        let wall = ContinuousClock.now
        for cycle in 1...5 {
            let start = ContinuousClock.now
            #if os(macOS)
            let player = try MacPlayer(url: url, title: "Synthetic video", settings: settings)
            player.volume = 0
            let engine = player.engine
            let host = NSHostingView(rootView: MacPlayerView(player: player, close: {}))
            host.sizingOptions = []
            window.contentView = host
            defer { player.stop(); window.contentView = nil }
            let ready = { player.engine.hasFirstFrameReadyForDisplay && player.state == .playing && !player.engine.isSeeking }
            #else
            let player = try PlozzigenVideoEngine(videoUpscalingPreference: { .off })
            player.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true))
            let engine = player.playbackEngineForTesting
            let controller = PlayerInputViewController(engine: player, model: PlayerControlsModel(), actions: PlayerActions())
            controller.loadViewIfNeeded()
            controller.attachVideoSurface()
            window.rootViewController = controller
            window.makeKeyAndVisible()
            let load = Task {
                await player.load(request: PlaybackRequest(item: MediaItem(id: "comparison", title: "Synthetic video", kind: .movie),
                                                          streamURL: url), startPosition: 0)
            }
            defer { load.cancel(); player.stop(); window.rootViewController = nil }
            let ready = { player.isPlaybackPositionReady && !player.isPaused }
            #endif
            let software = SoftwareFrameTimes()
            engine.setSoftwareVideoFrameTimeObserver { frame in
                software.record(frame.presentation.seconds, generation: frame.generation)
            }
            defer { engine.setSoftwareVideoFrameTimeObserver(nil) }
            try await waitFor { engine.nativePlayerLayer?.player?.currentItem != nil || engine.softwarePresentationTimebase != nil }
            let surface = engine.nativePlayerLayer
            let item = surface?.player?.currentItem
            let timebase = engine.softwarePresentationTimebase
            let output = AVPlayerItemVideoOutput(outputSettings: nil)
            item?.add(output)
            defer { item?.remove(output) }

            // The transport clock can publish a seek target before a picture exists there.
            var decoded = -1.0
            var previousGeneration: UInt64?
            func decode() -> Bool {
                guard ready() else { return false }
                if let timebase {
                    guard let time = software.latestDue(at: CMTimebaseGetTime(timebase).seconds,
                                                        after: previousGeneration) else { return false }
                    decoded = time
                    return true
                }
                guard let surface, let item, surface.isReadyForDisplay, surface.player?.currentItem === item else { return false }
                var displayed = CMTime.invalid
                guard output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &displayed) != nil,
                      let time = engine.presentationAxisMap.sourceSeconds(forItemSeconds: displayed.seconds),
                      time.isFinite else { return false }
                decoded = time
                return true
            }
            try await waitFor { decode() && abs(decoded) < 0.5 }
            let frame = start.duration(to: .now)
            let first = decoded
            XCTAssertEqual(engine.volume, 0)
            try await waitFor { decode() && decoded >= 1 && engine.currentTime >= 1 }
            let decoder = try XCTUnwrap(engine.activeVideoDecoder)
            let route = timebase == nil ? "native" : "software"
            XCTAssertNotEqual(item == nil, timebase == nil, "Expected exactly one presentation path")
            if softwareFixture {
                XCTAssertNotNil(timebase)
                XCTAssertTrue(decoder.hasPrefix("libavcodec "), "Unexpected decoder: \(decoder)")
            }
            print("PLAYBACK_COMPARE cycle=\(cycle) frame=\(frame) first=\(first) fixture=\(filename) decoder=\(decoder) route=\(route)")
            for target in targets {
                previousGeneration = software.generation
                let seek = ContinuousClock.now
                #if os(macOS)
                if directSeeks {
                    await engine.seek(to: target)
                } else {
                    let operation = try XCTUnwrap(player.seek(target))
                    await operation.value
                }
                #else
                await player.seek(to: target)
                #endif
                let returned = seek.duration(to: .now)
                try await waitFor { decode() && abs(decoded - target) < 0.5 }
                let elapsed = seek.duration(to: .now)
                let landed = decoded
                XCTAssertLessThan(abs(engine.currentTime - target), 0.5)
                try await waitFor { decode() && decoded > landed + 0.25 }
                let advancing = seek.duration(to: .now)
                XCTAssertLessThan(decoded - landed, 1.5)
                try await waitFor { ready() && engine.currentTime > landed + 0.25 }
                XCTAssertEqual(engine.volume, 0)
                print("PLAYBACK_COMPARE cycle=\(cycle) target=\(target) seek=\(elapsed) advancing=\(advancing) landed=\(landed) advanced=\(decoded) returned=\(returned) frameWait=\(elapsed - returned)")
            }
            XCTAssertTrue(engine.nativePlayerLayer?.player?.currentItem === item)
            XCTAssertTrue(engine.softwarePresentationTimebase === timebase)
            XCTAssertEqual(engine.activeVideoDecoder, decoder)
            let events = item?.accessLog()?.events ?? []
            func total(_ key: KeyPath<AVPlayerItemAccessLogEvent, Int>) -> String {
                guard !events.isEmpty, events.allSatisfy({ $0[keyPath: key] >= 0 }) else { return "unavailable" }
                return String(events.reduce(0) { $0 + $1[keyPath: key] })
            }
            let drops = item == nil ? engine.liveTelemetry?.droppedFrameCount.map(String.init) ?? "unavailable" : total(\.numberOfDroppedVideoFrames)
            print("PLAYBACK_COMPARE cycle=\(cycle) stalls=\(total(\.numberOfStalls)) dropped=\(drops)")
        }
        var usage = rusage()
        XCTAssertEqual(getrusage(RUSAGE_SELF, &usage), 0)
        print("PLAYBACK_COMPARE wall=\(wall.duration(to: .now)) cpu=\(Double(clock() - cpu) / Double(CLOCKS_PER_SEC)) peakRSS=\(usage.ru_maxrss)")
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw XCTWaiterError.timeout }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private enum XCTWaiterError: Error { case timeout }
}

/// Software renderers enqueue ahead of playback. Count only frames whose PTS
/// has reached the compositor clock, and discard the old queue on a seek flush.
private final class SoftwareFrameTimes: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (generation: UInt64(0), times: [Double]()))

    func record(_ time: Double, generation: UInt64) {
        guard time.isFinite else { return }
        state.withLock { state in
            guard generation >= state.generation else { return }
            if state.generation != generation {
                state.generation = generation
                state.times.removeAll(keepingCapacity: true)
            }
            if state.times.count == 64 { state.times.removeFirst() }
            state.times.append(time)
        }
    }

    var generation: UInt64 { state.withLock { $0.generation } }

    func latestDue(at time: Double, after previous: UInt64?) -> Double? {
        state.withLock { state in
            if let previous, state.generation <= previous { return nil }
            return state.times.last { $0 <= time }
        }
    }
}
#endif
