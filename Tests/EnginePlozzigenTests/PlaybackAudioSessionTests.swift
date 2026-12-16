#if os(tvOS) || os(iOS)
import AVFoundation
import CoreModels
import FeaturePlayback
import XCTest
import os
@testable import EnginePlozzigen

@MainActor
final class PlaybackAudioSessionTests: XCTestCase {
    func testPlozzigenClearsTrailerAndThemeMixingOnEveryLoad() async throws {
        let session = AVAudioSession.sharedInstance()
        let original = (session.category, session.mode, session.routeSharingPolicy, session.categoryOptions)
        defer { restore(original) }
        let engine = try PlozzigenVideoEngine()
        defer { engine.stop() }

        for mode: AVAudioSession.Mode in [.moviePlayback, .default, .moviePlayback] {
            try session.setCategory(.playback, mode: mode, options: [.mixWithOthers])
            #if !os(tvOS)
            let policy = session.routeSharingPolicy
            #endif
            await engine.load(request: requestWithoutSource, startPosition: 0)
            assertNonMixingVideo(session)
            #if os(tvOS)
            XCTAssertEqual(session.routeSharingPolicy, .longFormAudio)
            #else
            XCTAssertEqual(session.routeSharingPolicy, policy)
            #endif
            assertMissingSourceFailure(engine)
        }
    }

    func testNativeClearsPreviewMixingWhenTheSameEngineLoadsAgain() async throws {
        let session = AVAudioSession.sharedInstance()
        let original = (session.category, session.mode, session.routeSharingPolicy, session.categoryOptions)
        defer { restore(original) }
        let engine = NativeVideoEngine()
        defer { engine.stop() }

        for mode: AVAudioSession.Mode in [.moviePlayback, .default] {
            try session.setCategory(.playback, mode: mode, options: [.mixWithOthers])
            await engine.load(request: requestWithoutSource, startPosition: 0)
            assertNonMixingVideo(session)
            #if os(tvOS)
            XCTAssertEqual(session.routeSharingPolicy, .longFormAudio)
            #endif
            assertMissingSourceFailure(engine)
        }
    }

    func testSharedAndMutedChannelLoadsDoNotOverwriteTheOwnersAudioPolicy() async throws {
        let session = AVAudioSession.sharedInstance()
        let original = (session.category, session.mode, session.routeSharingPolicy, session.categoryOptions)
        defer { restore(original) }
        let engine = try PlozzigenVideoEngine()
        defer { engine.stop() }

        for policy in [
            LiveChannelOutputPolicy(isAudible: false),
            .init(isAudible: true, sharesAudioSession: true),
            .init(isAudible: false, sharesAudioSession: true)
        ] {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            engine.configureLiveOutput(policy)
            await engine.load(request: requestWithoutSource, startPosition: 0)
            XCTAssertEqual(session.mode, .default)
            XCTAssertTrue(session.categoryOptions.contains(.mixWithOthers))
            assertMissingSourceFailure(engine)
        }
    }

    func testLiveAudioSessionActivationSkipsWhenAttemptInvalidatedOrCancelled() async {
        let current = OSAllocatedUnfairLock<UInt64?>(initialState: 2)

        // Invalidated live attempt (e.g. engine.stop() raced activation) must not call setActive(true).
        do {
            try await PlozzigenVideoEngine.activateLiveAudioSession(
                for: 1, current: current, activate: { XCTFail("Stale activation") }
            )
            XCTFail("Stale live attempt must throw CancellationError instead of activating audio session.")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let gate = DispatchSemaphore(value: 0)
        let entered = expectation(description: "attempt ready")
        let task = Task.detached {
            entered.fulfill()
            gate.wait()
            try await PlozzigenVideoEngine.activateLiveAudioSession(
                for: 2, current: current, activate: { XCTFail("Cancelled activation") }
            )
        }
        await fulfillment(of: [entered], timeout: 5)
        task.cancel()
        gate.signal()
        do {
            try await task.value
            XCTFail("Cancelled live audio session activation must throw CancellationError.")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testInvalidationCannotOvertakeAnAdmittedLiveAudioActivation() async throws {
        let current = OSAllocatedUnfairLock<UInt64?>(initialState: 1)
        let entered = expectation(description: "audio activation in progress")
        let finish = DispatchSemaphore(value: 0)
        let worker = Task {
            try await PlozzigenVideoEngine.activateLiveAudioSession(for: 1, current: current) {
                entered.fulfill()
                XCTAssertEqual(finish.wait(timeout: .now() + 5), .success)
            }
        }
        await fulfillment(of: [entered], timeout: 5)
        let replaced = current.withLockIfAvailable { generation in generation = 2; return true }
        finish.signal()
        try await worker.value
        XCTAssertNil(replaced, "Replacement must serialize with the actual audio activation, not just its check.")
        current.withLock { $0 = 2 }
        do {
            try await PlozzigenVideoEngine.activateLiveAudioSession(for: 1, current: current) {
                XCTFail("The replaced channel must not activate audio")
            }
            XCTFail("Expected cancellation for the replaced channel")
        } catch is CancellationError {}
    }

    private var requestWithoutSource: PlaybackRequest {
        // Exercise the real load entry points without starting decoding or network I/O.
        var request = PlaybackRequest(
            item: MediaItem(id: "audio-session", title: "Audio session", kind: .movie),
            streamURL: URL(fileURLWithPath: "/unused.mp4")
        )
        request.streamURL = nil
        return request
    }

    private func assertNonMixingVideo(
        _ session: AVAudioSession, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(session.category, .playback, file: file, line: line)
        XCTAssertEqual(session.mode, .moviePlayback, file: file, line: line)
        XCTAssertEqual(session.categoryOptions, [], file: file, line: line)
    }

    private func assertMissingSourceFailure(
        _ engine: any VideoEngine, file: StaticString = #filePath, line: UInt = #line
    ) {
        guard case .failed = engine.status else {
            XCTFail("The source-free fixture must stop before media loading.", file: file, line: line)
            return
        }
    }

    private func restore(
        _ original: (AVAudioSession.Category, AVAudioSession.Mode,
                     AVAudioSession.RouteSharingPolicy, AVAudioSession.CategoryOptions)
    ) {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setActive(false)
            try session.setCategory(original.0, mode: original.1, policy: original.2, options: original.3)
        } catch {
            XCTFail("Could not restore the test process's audio session: \(error)")
        }
    }
}
#endif
