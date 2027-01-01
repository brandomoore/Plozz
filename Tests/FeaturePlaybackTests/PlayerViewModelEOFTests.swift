#if canImport(AVFoundation)
import AVFoundation
import XCTest
import CoreModels
import CoreUI
import MediaPlayer
import MetadataKit
@testable import FeaturePlayback
#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class PlayerViewModelEOFTests: XCTestCase {
    func testCinemaScrubCrossesClipBoundaryWithoutResumingOrReportingFeatureProgress() async throws {
        let feature = MediaItem(id: "feature", title: "Feature", kind: .movie)
        let advertised = MediaItem(id: "other", title: "Other movie", kind: .movie)
        let intro = MediaItem(id: "intro", title: "Studio", kind: .video, runtime: 6)
        let trailer = MediaItem(id: "preview", title: "Trailer", kind: .video, runtime: 25)
        let provider = RecordingPlaybackProvider(request: .init(
            item: intro, streamURL: URL(string: "https://fixture.invalid/intro.mp4")!
        ), requestsByItemID: [trailer.id: .init(
            item: trailer, streamURL: URL(string: "https://fixture.invalid/trailer.mp4")!, startPosition: 18
        )])
        let session = CinemaPreviewSession()
        let loaded = expectation(description: "Both clips loaded")
        loaded.expectedFulfillmentCount = 2
        var engines: [SpyVideoEngine] = []
        var watched: [String] = []
        let run = Task {
            try await session.run(feature: feature, discover: {
                [.init(clip: intro), .init(clip: trailer, advertised: advertised, isTrailer: true)]
            }, isCurrent: { true }, makePlayer: { clip, position in
                let engine = SpyVideoEngine()
                engine.duration = clip.runtime ?? 0
                engine.hasPresentedVideoFrame = clip.id == intro.id
                let model = PlayerViewModel(
                    provider: provider, itemID: clip.id, startPosition: position,
                    engineFactory: .init(makeNative: { _ in engine }, makePlozzigen: { engine }),
                    onPlaybackStopped: { _, _ in XCTFail("No feature progress from a preview") },
                    onPlaybackStarted: { _ in XCTFail("No feature session from a preview") },
                    cinemaSession: session
                )
                engines.append(engine)
                Task {
                    await model.load()
                    XCTAssertEqual(model.phase, .ready)
                    XCTAssertTrue(engine.lastLoadedRequest?.suppressOrdinaryWatchReporting == true)
                    loaded.fulfill()
                    if clip.id == intro.id {
                        model.setPaused(true)
                        session.seek(to: 10)
                    } else {
                        XCTAssertTrue(engine.isPaused)
                        XCTAssertTrue(model.awaitingFirstFrame)
                        XCTAssertFalse(model.showBringUpSpinner, "A paused decoder must not hide Play or Skip")
                        XCTAssertEqual(engine.currentTime, 4)
                        XCTAssertEqual(session.offset, 6)
                        XCTAssertEqual(session.duration, 31)
                        XCTAssertEqual(model.controls.title, advertised.title)
                        model.setPaused(false)
                        engine.onEnded?()
                        engine.onEnded?()
                    }
                }
                return model
            }, markWatched: { watched.append($0.clip.id) })
        }
        await fulfillment(of: [loaded], timeout: 5)
        if engines.count != 2 { session.cancel() }
        try await run.value
        XCTAssertEqual(watched, [trailer.id])
        XCTAssertEqual(engines.map(\.stopCount), [1, 1])
        XCTAssertNil(session.player)
        let reports = await provider.reports
        XCTAssertTrue(reports.isEmpty)
    }

    func testCinemaSkipsFailedClipAndStopsOnPlayFeatureWithoutMarkingSkippedTrailers() async throws {
        let session = CinemaPreviewSession()
        let feature = MediaItem(id: "feature", title: "Feature", kind: .episode)
        var attempted: [String] = []
        try await session.run(feature: feature, discover: {
            ["broken", "skip", "play", "unused"].map {
                CinemaPreview(clip: MediaItem(id: $0, title: "Preview", kind: .video), isTrailer: true)
            }
        }, isCurrent: { true }, makePlayer: { clip, _ in
            attempted.append(clip.id)
            let provider = RecordingPlaybackProvider(request: .init(
                item: clip, streamURL: URL(string: "https://fixture.invalid/clip.mp4")!
            ))
            let engine = SpyVideoEngine()
            let model = PlayerViewModel(
                provider: provider, itemID: clip.id,
                engineFactory: .init(makeNative: { _ in engine }, makePlozzigen: { engine }),
                cinemaSession: session
            )
            Task {
                if clip.id == "broken" { session.failed(model) }
                else if clip.id == "skip" { session.skip() }
                else { session.playFeature() }
            }
            return model
        }, markWatched: { _ in XCTFail("Skipped and failed trailers must not count") })
        XCTAssertEqual(attempted, ["broken", "skip", "play"])
    }

    #if canImport(UIKit)
    func testCinemaActionsFollowQueueOrderIncludingIntrosAndSingleClips() async throws {
        let first = CinemaPreview(clip: .init(id: "first", title: "First", kind: .video), isTrailer: true)
        let second = CinemaPreview(clip: .init(id: "second", title: "Second", kind: .video), isTrailer: true)
        let intro = CinemaPreview(clip: .init(id: "intro", title: "Studio", kind: .video))
        for (queue, expected) in [
            ([first, second, intro], ["Next Trailer", "Next", "Skip"]),
            ([intro, first], ["Next", "Skip Trailer"]),
            ([first], ["Skip Trailer"]),
            ([intro], ["Skip"])
        ] {
            let session = CinemaPreviewSession()
            var labels: [String] = []
            try await session.run(feature: .init(id: "episode", title: "Episode", kind: .episode), discover: {
                queue
            }, isCurrent: { true }, makePlayer: { clip, _ in
                labels.append(String(localized: session.cinemaActionTitle))
                XCTAssertEqual(session.next != nil, labels.count < queue.count)
                let provider = RecordingPlaybackProvider(request: .init(
                    item: clip, streamURL: URL(string: "https://fixture.invalid/clip.mp4")!
                ))
                let engine = SpyVideoEngine()
                Task { session.skip() }
                return PlayerViewModel(
                    provider: provider, itemID: clip.id,
                    engineFactory: .init(makeNative: { _ in engine }, makePlozzigen: { engine }),
                    cinemaSession: session
                )
            }, markWatched: { _ in XCTFail("Skipping a clip must not mark it watched") })
            XCTAssertEqual(labels, expected)
        }
    }

    func testCinemaTransportScansAcrossClipsAndBackWithoutChangingLocalClocks() async throws {
        let session = CinemaPreviewSession()
        let intro = MediaItem(id: "intro", title: "Studio", kind: .video, runtime: 5)
        let trailer = MediaItem(id: "trailer", title: "Trailer", kind: .video, runtime: 20)
        let provider = RecordingPlaybackProvider(request: .init(
            item: intro, streamURL: URL(string: "https://fixture.invalid/intro.mp4")!
        ))
        var landings: [TimeInterval] = []
        try await session.run(feature: .init(id: "movie", title: "Movie", kind: .movie), discover: {
            [.init(clip: intro), .init(clip: trailer, isTrailer: true)]
        }, isCurrent: { true }, makePlayer: { clip, position in
            let engine = SpyVideoEngine()
            engine.status = .ready
            let player = PlayerViewModel(
                provider: provider, itemID: clip.id,
                engineFactory: .init(makeNative: { _ in engine }, makePlozzigen: { engine }),
                cinemaSession: session
            )
            let controls = player.controls
            controls.duration = clip.runtime ?? 0
            controls.currentSeconds = position
            controls.bufferedSeconds = position + 2
            landings.append(position)
            Task {
                defer { session.playFeature() } // Also ends the test if a seek fails to advance.
                XCTAssertFalse(controls.controlsVisible)
                XCTAssertFalse(controls.intendsPause, "A temporary scrub pause must not transfer")
                XCTAssertEqual(controls.timelineDuration, 25)
                if landings.count == 2 {
                    XCTAssertEqual(clip.id, trailer.id)
                    XCTAssertEqual(controls.displaySeconds, 8)
                    XCTAssertEqual(controls.bufferedFraction, 10.0 / 25)
                    XCTAssertNil(controls.currentClipTime(at: 4))
                    XCTAssertEqual(controls.currentClipTime(at: 5), 0)
                }
                guard landings.count <= 2 else { return }
                let input = PlayerInputViewController(engine: engine, model: controls, actions: .init(
                    seek: { _ in XCTFail("A queue seek must not go directly to the clip") },
                    togglePlayPause: player.togglePlayPause
                ))
                defer { input.viewDidDisappear(false) }
                input.advanceRemoteScan(forward: landings.count == 1)
                input.advanceRemoteScan(elapsed: 1)
                XCTAssertEqual(controls.displaySeconds, landings.count == 1 ? 8 : 0)
                XCTAssertEqual(controls.currentSeconds, position)
                XCTAssertEqual(controls.duration, clip.runtime)
                input.handleSelect()
            }
            return player
        }, markWatched: { _ in XCTFail("Scrubbing must not finish a clip") })
        XCTAssertEqual(landings, [0, 3, 0])
    }
    #endif

    func testCinemaRevocationStopsAPausedClipWithoutStartingTheFeature() async throws {
        let session = CinemaPreviewSession()
        let clip = MediaItem(id: "clip", title: "Trailer", kind: .video)
        let provider = RecordingPlaybackProvider(request: .init(
            item: clip, streamURL: URL(string: "https://fixture.invalid/clip.mp4")!
        ))
        let engine = SpyVideoEngine()
        var authorized = true
        do {
            try await session.run(
                feature: .init(id: "movie", title: "Movie", kind: .movie),
                discover: { [.init(clip: clip, isTrailer: true)] }, isCurrent: { authorized },
                makePlayer: { _, _ in
                    let model = PlayerViewModel(
                        provider: provider, itemID: clip.id,
                        engineFactory: .init(makeNative: { _ in engine }, makePlozzigen: { engine }),
                        cinemaSession: session
                    )
                    Task {
                        await model.load()
                        model.setPaused(true)
                        authorized = false
                    }
                    return model
                }, markWatched: { _ in XCTFail("Revoked playback cannot write history") }
            )
            XCTFail("A revoked session must not hand off to the feature")
        } catch is CancellationError {}
        XCTAssertFalse(authorized)
        XCTAssertNil(session.player)
        XCTAssertEqual(engine.stopCount, 1)
    }

    func testCinemaAuthorizationChangeDuringLookupCancelsInsteadOfStartingFeature() async {
        let session = CinemaPreviewSession()
        var authorized = true
        do {
            try await session.run(
                feature: MediaItem(id: "movie", title: "Movie", kind: .movie),
                discover: { authorized = false; return [] }, isCurrent: { authorized },
                makePlayer: { _, _ in XCTFail("Stale request"); throw AppError.unauthorized },
                markWatched: { _ in XCTFail("Stale request") }
            )
            XCTFail("Feature must not start")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testPlayerUpscalingChangesResolveAutomaticWithoutReloadingThePlayerModel() async {
        for kind in [ProviderKind.jellyfin, .plex] {
            let item = MediaItem(id: "animation", title: "Animation fixture", kind: .movie, genres: ["Animation"])
            let provider = RecordingPlaybackProvider(
                request: .init(item: item, streamURL: URL(string: "https://fixture.invalid/movie.mkv")!),
                kind: kind
            )
            let engine = SpyVideoEngine()
            engine.canChangeVideoUpscaling = true
            engine.capabilities.insert(.audioDelay)
            let model = PlayerViewModel(
                provider: provider, itemID: item.id,
                playbackSettings: .init(useCommunityMarkers: false, videoUpscaling: .standard),
                engineFactory: .init(makeNative: { _ in engine }, makePlozzigen: { engine })
            )
            await model.load()
            engine.currentTime = 137
            engine.pause()
            model.setSubtitleDelay(0.25)
            model.setAudioDelay(-0.15)
            for selection in [VideoUpscaling.off, .animation, .automatic] {
                model.setVideoUpscaling(selection)
                await model.videoUpscalingTask?.value
                XCTAssertEqual(model.controls.upscaling.selection, selection)
                XCTAssertNil(model.controls.upscaling.error)
            }
            XCTAssertEqual(engine.upscalingChanges, [.off, .animation, .automatic(isAnimation: true)])
            XCTAssertEqual(engine.loadCount, 1)
            XCTAssertEqual(engine.currentTime, 137)
            XCTAssertTrue(engine.isPaused)
            XCTAssertEqual(model.controls.subtitleDelaySeconds, 0.25)
            XCTAssertEqual(model.controls.audioDelaySeconds, -0.15)
            XCTAssertEqual(engine.lastLoadedRequest?.videoUpscaling, .standard)
            await model.stop()
        }
    }

    func testUpscalingFailureAndStoppedReloadDoNotPublishAnUnappliedSelection() async {
        let item = MediaItem(id: "upscale", title: "Fixture", kind: .movie)
        let provider = RecordingPlaybackProvider(
            request: .init(item: item, streamURL: URL(string: "https://fixture.invalid/movie.mkv")!)
        )
        let engine = SpyVideoEngine()
        engine.canChangeVideoUpscaling = true
        let model = PlayerViewModel(
            provider: provider, itemID: item.id,
            playbackSettings: .init(useCommunityMarkers: false),
            engineFactory: .init(makeNative: { _ in engine }, makePlozzigen: { engine })
        )
        await model.load()
        engine.upscalingError = .serverUnreachable
        model.setVideoUpscaling(.off)
        await model.videoUpscalingTask?.value
        XCTAssertEqual(model.controls.upscaling.selection, .automatic)
        XCTAssertNotNil(model.controls.upscaling.error)
        engine.upscalingError = nil
        let gate = PreCommitYieldGate()
        engine.upscalingGate = gate
        let entered = expectation(description: "Upscaling correction entered")
        engine.upscalingStarted = { entered.fulfill() }
        model.setVideoUpscaling(.animation)
        let pending = model.videoUpscalingTask
        await fulfillment(of: [entered], timeout: 3)
        model.setVideoUpscaling(.off)
        XCTAssertEqual(gate.entryCount, 1, "Only one correction may rebuild the session at a time.")
        await model.stop()
        gate.releaseNext()
        await pending?.value
        XCTAssertEqual(model.controls.upscaling.selection, .automatic)
        XCTAssertNil(model.controls.upscaling.error)
        XCTAssertFalse(model.controls.upscaling.isChanging)
    }

    func testAudioSyncHonorsEngineSupportRangeAndReset() async {
        let (model, engine, _) = makeViewModel()
        await model.load()
        model.setAudioDelay(1)
        XCTAssertEqual(model.controls.audioDelaySeconds, 0)
        engine.capabilities.insert(.audioDelay)
        for (requested, expected) in [(0.05, 0.05), (-0.05, -0.05), (3.0, 3.0), (-3.0, -3.0),
                                      (10.0, 10.0), (-10.0, -10.0), (11.0, 10.0), (-11.0, -10.0), (0.0, 0.0)] {
            model.setAudioDelay(requested)
            XCTAssertEqual(engine.audioDelaySeconds, expected)
            XCTAssertEqual(model.controls.audioDelaySeconds, expected)
        }
        engine.onTracksChanged?()
        engine.isSessionReloading = true
        engine.capabilities = []
        engine.onTracksChanged?()
        engine.onProgress?()
        XCTAssertTrue(model.controls.engineCapabilities.contains(.audioDelay))
        model.setAudioDelay(1)
        XCTAssertEqual(engine.audioDelaySeconds, 0, "A visible control still checks current engine support.")
        engine.isSessionReloading = false
        engine.onTracksChanged?()
        XCTAssertFalse(model.controls.engineCapabilities.contains(.audioDelay))
        engine.capabilities.insert(.audioDelay)
        model.setAudioDelay(.nan)
        XCTAssertEqual(model.controls.audioDelaySeconds, 0)
        await model.stop()
        model.setAudioDelay(1)
        XCTAssertEqual(engine.audioDelaySeconds, 0)
    }

    func testLiveAudioSyncNeverFallsBackToTheReloadingSetter() async {
        let (model, engine, _) = makeViewModel()
        await model.load()
        engine.capabilities.insert(.audioDelay)
        let initialChanges = engine.audioDelayChanges
        XCTAssertFalse(model.setAudioDelayLive(0.01))
        XCTAssertEqual(model.controls.audioDelaySeconds, 0)
        XCTAssertEqual(engine.audioDelayChanges, initialChanges)
        engine.acceptsLiveAudioDelay = true
        for (requested, expected) in [(0.01, 0.01), (-0.01, -0.01), (3.0, 3.0), (-3.0, -3.0),
                                      (11.0, 10.0), (-11.0, -10.0), (0, 0)] {
            XCTAssertTrue(model.setAudioDelayLive(requested))
            XCTAssertEqual(model.controls.audioDelaySeconds, expected)
        }
        XCTAssertFalse(model.setAudioDelayLive(.nan))
        engine.capabilities = []
        XCTAssertFalse(model.setAudioDelayLive(1))
        engine.capabilities.insert(.audioDelay)
        await model.stop()
        XCTAssertFalse(model.setAudioDelayLive(1))
        XCTAssertEqual(engine.audioDelayChanges, initialChanges)
    }

    func testAudioSyncHoldUsesFineStepsAcceleratesAndCommitsOnlyOnce() {
        var adjustment = PlayerAudioSyncAdjustment()
        XCTAssertEqual(adjustment.nudge(from: 0, forward: true, repeating: false), 0.01)
        for index in 1...11 {
            XCTAssertEqual(adjustment.nudge(from: 0, forward: true, repeating: true),
                           Double(index + 1) / 100, accuracy: 0.000001)
        }
        XCTAssertEqual(adjustment.nudge(from: 0, forward: true, repeating: true), 0.17)
        XCTAssertEqual(adjustment.finish(), 0.17)
        XCTAssertNil(adjustment.finish(), "Release and recognizer reset must not apply twice.")
        XCTAssertEqual(adjustment.nudge(from: 0.17, forward: false, repeating: false), 0.16)
        XCTAssertNil(adjustment.finish(cancelled: true))
        XCTAssertNil(adjustment.value)
        XCTAssertEqual(adjustment.nudge(from: 2, forward: true, repeating: false), 2.01)
        _ = adjustment.finish(cancelled: true)
        XCTAssertEqual(adjustment.nudge(from: 10, forward: true, repeating: false), 10)
        _ = adjustment.finish(cancelled: true)
        XCTAssertEqual(adjustment.nudge(from: -10, forward: false, repeating: false), -10)
        adjustment.set(.nan)
        adjustment.set(.infinity)
        XCTAssertEqual(adjustment.finish(), -10)
    }

    func testLiveTVAudioSyncPreservesItsLimitForPreviewAndCommit() async {
        let clock = AudioSyncTestClock()
        let editor = PlayerAudioSyncEditor(range: PlayerAudioSyncAdjustment.liveRange,
                                          sleep: { await clock.sleep(for: $0) })
        var applied: [TimeInterval] = []
        let commit: (TimeInterval) -> Void = { applied.append($0) }
        for (index, requested) in [10.0, -10.0].enumerated() {
            editor.beginEditing()
            editor.change(to: requested, current: 0, applyLive: { _ in false }, commit: commit)
            XCTAssertEqual(editor.value, requested > 0 ? 2 : -2)
            XCTAssertNil(editor.commitTask)
            editor.endEditing(commit: commit)
            await clock.waitForSleeps(index + 1)
            let pending = editor.commitTask
            clock.advance(by: .milliseconds(600))
            await pending?.value
        }
        XCTAssertEqual(applied, [2, -2])
    }

    func testAudioSyncRapidReleasesCommitOnceAfterQuietPeriodPlayingOrPaused() async {
        for paused in [false, true] {
            let (model, engine, _) = makeViewModel()
            await model.load()
            engine.capabilities.insert(.audioDelay)
            if paused { engine.pause() } else { engine.play() }
            let baseline = engine.audioDelayChanges
            let clock = AudioSyncTestClock()
            let editor = PlayerAudioSyncEditor(sleep: { await clock.sleep(for: $0) })

            editor.nudge(from: 0, forward: false, repeating: false,
                         applyLive: model.setAudioDelayLive, commit: model.setAudioDelay)
            editor.endEditing(commit: model.setAudioDelay)
            let first = editor.commitTask
            await clock.waitForSleeps(1)
            clock.advance(by: .milliseconds(300))
            editor.nudge(from: model.controls.audioDelaySeconds, forward: false, repeating: false,
                         applyLive: model.setAudioDelayLive, commit: model.setAudioDelay)
            editor.endEditing(commit: model.setAudioDelay)
            let last = editor.commitTask
            await clock.waitForSleeps(2)
            XCTAssertEqual(editor.value, -0.02, "Separate presses accumulate the pending value, not engine readback.")
            XCTAssertEqual(model.controls.audioDelaySeconds, 0)
            clock.advance(by: .milliseconds(300))
            await first?.value
            XCTAssertEqual(engine.audioDelayChanges, baseline, "The superseded deadline cannot apply.")
            clock.advance(by: .milliseconds(299))
            XCTAssertEqual(engine.audioDelayChanges, baseline)
            clock.advance(by: .milliseconds(1))
            await last?.value
            XCTAssertEqual(engine.audioDelayChanges, baseline + [-0.02])
            XCTAssertNil(editor.value)
            XCTAssertEqual(engine.isPaused, paused)
            await model.stop()
        }
    }

    func testAudioSyncHoldDoesNotReloadDuringInitialGapOrAtBound() async {
        let clock = AudioSyncTestClock()
        let editor = PlayerAudioSyncEditor(sleep: { await clock.sleep(for: $0) })
        var applied: [TimeInterval] = []
        let commit: (TimeInterval) -> Void = { applied.append($0) }
        editor.nudge(from: 9.99, forward: true, repeating: false, applyLive: { _ in false }, commit: commit)
        clock.advance(by: .seconds(1))
        XCTAssertNil(editor.commitTask, "An active hold has no reload deadline, including its initial gap.")
        for _ in 0..<20 {
            editor.nudge(from: 9.99, forward: true, repeating: true, applyLive: { _ in false }, commit: commit)
            clock.advance(by: .milliseconds(80))
        }
        XCTAssertEqual(editor.value, 10)
        XCTAssertTrue(applied.isEmpty)
        editor.endEditing(commit: commit)
        await clock.waitForSleeps(1)
        let pending = editor.commitTask
        clock.advance(by: .milliseconds(600))
        await pending?.value
        XCTAssertEqual(applied, [10])
    }

    func testAudioSyncLiveCorrectionAndReturnToActualValueNeedNoReload() async {
        let clock = AudioSyncTestClock()
        let editor = PlayerAudioSyncEditor(sleep: { await clock.sleep(for: $0) })
        var actual = 0.0
        var reloads: [TimeInterval] = []
        let commit: (TimeInterval) -> Void = { reloads.append($0) }
        editor.nudge(from: actual, forward: true, repeating: false, applyLive: { actual = $0; return true },
                     commit: commit)
        editor.endEditing(commit: commit)
        XCTAssertEqual(actual, 0.01)
        XCTAssertNil(editor.commitTask)
        editor.change(to: -0.2, current: actual, applyLive: { _ in false }, commit: commit)
        await clock.waitForSleeps(1)
        let obsolete = editor.commitTask
        editor.change(to: actual, current: actual, applyLive: { _ in XCTFail("Already applied"); return false },
                      commit: commit)
        clock.advance(by: .seconds(1))
        await obsolete?.value
        XCTAssertNil(editor.value)
        XCTAssertTrue(reloads.isEmpty)
    }

    func testAudioSyncResetAndCancellationSupersedePendingChanges() async {
        let clock = AudioSyncTestClock()
        let editor = PlayerAudioSyncEditor(sleep: { await clock.sleep(for: $0) })
        var applied: [TimeInterval] = []
        let commit: (TimeInterval) -> Void = { applied.append($0) }
        editor.change(to: 0.5, current: 0.2, applyLive: { _ in false }, commit: commit)
        await clock.waitForSleeps(1)
        let obsolete = editor.commitTask
        editor.cancel()
        editor.change(to: 0, current: 0.2, applyLive: { _ in false }, commit: commit)
        await clock.waitForSleeps(2)
        let reset = editor.commitTask
        clock.advance(by: .milliseconds(600))
        await obsolete?.value
        await reset?.value
        XCTAssertEqual(applied, [0])

        editor.change(to: 0.1, current: 0, applyLive: { _ in false }, commit: commit)
        await clock.waitForSleeps(3)
        let cancelled = editor.commitTask
        editor.cancel()
        clock.advance(by: .seconds(1))
        await cancelled?.value
        XCTAssertEqual(applied, [0])
        XCTAssertNil(editor.value)
    }

    func testAudioSyncPendingCommitIsCancelledBeforeNewPlaybackAndStop() async {
        let (model, engine, _) = makeViewModel()
        engine.capabilities.insert(.audioDelay)
        let editor = model.controls.audioSyncAdjustment
        var applied: [TimeInterval] = []
        editor.change(to: 0.5, current: 0, applyLive: { _ in false }, commit: { applied.append($0) })
        let beforeLoad = editor.commitTask
        await model.load()
        await beforeLoad?.value
        XCTAssertNil(editor.value)
        XCTAssertTrue(applied.isEmpty)
        editor.change(to: 0.2, current: 0, applyLive: { _ in false }, commit: { applied.append($0) })
        let beforeStop = editor.commitTask
        await model.stop()
        await beforeStop?.value
        XCTAssertNil(editor.value)
        XCTAssertTrue(applied.isEmpty)
    }

    func testProfileUpscalingChoiceIsAppliedBeforeEngineLoadAcrossProviders() async throws {
        for kind in [ProviderKind.jellyfin, .plex] {
            for mode in VideoUpscaling.allCases {
                let item = MediaItem(id: "upscaling", title: "Upscaling fixture", kind: .movie)
                var request = PlaybackRequest(
                    item: item, streamURL: URL(string: "https://fixture.invalid/movie.mkv")!
                )
                request.videoUpscaling = .animation
                let provider = RecordingPlaybackProvider(request: request, kind: kind)
                let engine = SpyVideoEngine()
                let model = PlayerViewModel(
                    provider: provider, itemID: item.id,
                    playbackSettings: .init(videoUpscaling: mode),
                    engineFactory: .init(makeNative: { _ in engine }, makePlozzigen: { engine })
                )
                await model.load()
                XCTAssertEqual(model.phase, .ready)
                XCTAssertEqual(
                    engine.lastLoadedRequest?.videoUpscaling,
                    PlaybackVideoUpscaling(mode)
                )
                await model.stop()
            }
        }
    }

    func testAutomaticUpscalingUsesTheEpisodeParentWithoutOverridingStandard() async throws {
        for kind in [ProviderKind.jellyfin, .plex] {
            for mode in [VideoUpscaling.automatic, .standard] {
                var episode = MediaItem(id: "episode", title: "Episode", kind: .episode, seriesID: "series")
                episode.sourceAccountID = "account"
                var series = MediaItem(id: "series", title: "Series", kind: .series, genres: ["Animation"])
                series.sourceAccountID = "account"
                let url = URL(string: "https://fixture.invalid/video.mkv")!
                let provider = RecordingPlaybackProvider(
                    request: .init(item: episode, streamURL: url), kind: kind,
                    requestsByItemID: ["series": .init(item: series, streamURL: url)]
                )
                let engine = SpyVideoEngine()
                let model = PlayerViewModel(
                    provider: provider, itemID: episode.id,
                    playbackSettings: .init(useCommunityMarkers: false, videoUpscaling: mode),
                    engineFactory: .init(makeNative: { _ in engine }, makePlozzigen: { engine })
                )
                await model.load()
                XCTAssertEqual(model.phase, .ready)
                XCTAssertEqual(engine.lastLoadedRequest?.videoUpscaling, mode == .automatic ? .automatic(isAnimation: true) : .standard)
                await model.stop()
            }
        }
    }

    func testAutomaticUpscalingFallsBackForMissingSeriesButDoesNotLoadAfterCancellation() async {
        for error in [AppError.notFound, .cancelled] {
            let episode = MediaItem(id: "episode", title: "Episode", kind: .episode, seriesID: "series")
            let provider = RecordingPlaybackProvider(
                request: .init(item: episode, streamURL: URL(string: "https://fixture.invalid/video.mkv")!)
            )
            await provider.setItemError(error)
            let engine = SpyVideoEngine()
            let model = PlayerViewModel(
                provider: provider, itemID: episode.id,
                playbackSettings: .init(useCommunityMarkers: false, videoUpscaling: .automatic),
                engineFactory: .init(makeNative: { _ in engine }, makePlozzigen: { engine })
            )
            await model.load()
            if error == .cancelled {
                XCTAssertNil(engine.lastLoadedRequest)
            } else {
                XCTAssertEqual(model.phase, .ready)
                XCTAssertEqual(engine.lastLoadedRequest?.videoUpscaling, .automatic(isAnimation: false))
            }
            await model.stop()
        }
    }

    func testPostCreditsTailPreservesOrdinaryEOFAutoplayAcrossProviders() async throws {
        for kind in [ProviderKind.jellyfin, .plex] {
            for autoplay in [true, false] {
                let first = MediaItem(id: "first", title: "First", kind: .episode, runtime: 300)
                let next = MediaItem(id: "next", title: "Next", kind: .episode)
                let provider = RecordingPlaybackProvider(
                    request: .init(item: first, streamURL: URL(string: "https://fixture.invalid/video.mp4")!),
                    kind: kind, segments: [.init(id: "credits", kind: .credits, start: 100, end: 250)]
                )
                let engine = SpyVideoEngine()
                engine.duration = 300
                let model = PlayerViewModel(
                    provider: provider, itemID: first.id, episodeItem: first,
                    playbackSettings: .init(useCommunityMarkers: false, autoPlayNextEpisode: autoplay),
                    engineFactory: .init(makeNative: { _ in engine }),
                    neighborResolver: { (nil, next) }
                )
                await model.load()
                let deadline = ContinuousClock.now + .seconds(3)
                while model.controls.skipSegments.segments.isEmpty, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertEqual(model.controls.skipSegments.segments.first?.end, 250)
                XCTAssertEqual(model.nextEpisode?.id, next.id)
                model.controls.currentSeconds = 120
                XCTAssertTrue(model.controls.upNextActive)
                XCTAssertNil(model.pendingNextEpisode)
                model.controls.currentSeconds = 275
                XCTAssertTrue(model.controls.upNextActive)
                XCTAssertNil(model.pendingNextEpisode)
                XCTAssertNil(model.controls.activeSkipSegment)
                model.selectUpNextCard()
                XCTAssertEqual(model.pendingNextEpisode?.id, next.id)
                XCTAssertTrue(model.restoreUpNextAfterCancelledChoice())
                XCTAssertNil(model.pendingNextEpisode)
                XCTAssertTrue(model.controls.upNextActive)
                engine.currentTime = 300
                engine.onEnded?()
                XCTAssertEqual(model.pendingNextEpisode?.id, autoplay ? next.id : nil)
                XCTAssertEqual(model.shouldDismiss, !autoplay)
                await model.stop()
            }
        }
    }

    #if canImport(UIKit)
    func testMoviePreferencesUseSelectedAccountWhenResolvedItemIsUntagged() async throws {
        let suite = "TitleAccountMemory-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SeriesTrackPreferenceStore(defaults: defaults)
        let tracks = [
            MediaTrack(id: 1, kind: .audio, displayTitle: "English", language: "eng", isDefault: true),
            MediaTrack(id: 2, kind: .audio, displayTitle: "French", language: "fra")
        ]
        for account in ["secondary", "primary", "secondary"] {
            let item = MediaItem(id: "1", title: "Film", kind: .movie,
                                 providerIDs: ["Imdb": account == "secondary" ? "tt123" : "tt456"])
            var selected = item
            selected.sourceAccountID = account
            let engine = SpyVideoEngine()
            engine.supportsActivePictureAnalysis = true
            engine.audioTracks = tracks
            let provider = RecordingPlaybackProvider(
                request: .init(item: item, streamURL: URL(string: "https://fixture.invalid/movie.mp4")!,
                               audioTracks: tracks), kind: .plex
            )
            let model = PlayerViewModel(
                provider: provider, itemID: item.id, episodeItem: selected,
                seriesTrackStore: store, seriesAccountFallbackID: "primary",
                engineFactory: .init(makeNative: { _ in engine })
            )
            await model.load()
            XCTAssertEqual(model.phase, .ready)
            if account == "primary" {
                XCTAssertFalse(engine.lastLoadedRequest?.preferredAudioLanguages.contains("fr") ?? false)
                XCTAssertEqual(model.controls.videoZoom.settings, .onDemandDefault)
            } else {
                model.selectAudioOption(id: 2)
                model.controls.videoZoom.setCustomPercent(117)
                let memory = SeriesTrackMemory(store: store, accountFallbackID: account,
                                               rememberAudio: false, rememberSubtitle: false, zoomPlatform: .current)
                XCTAssertEqual(memory.rememberedAudioLanguage(for: item), "fr")
                XCTAssertEqual(memory.rememberedVideoZoom(for: item),
                               .init(mode: .custom, customPercent: 117))
            }
            await model.stop()
        }
    }

    func testMovieLanguageAndZoomRestoreBeforeLoadAcrossProfilesAndProviders() async throws {
        for kind in [ProviderKind.jellyfin, .plex] {
            let suite = "TitlePlayback-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let item = MediaItem(id: "movie", title: "Film", kind: .movie, providerIDs: ["Imdb": "tt123"])
            let tracks = [
                MediaTrack(id: 1, kind: .audio, displayTitle: "English", language: "eng", isDefault: true),
                MediaTrack(id: 2, kind: .audio, displayTitle: "French", language: "fra")
            ]
            let provider = RecordingPlaybackProvider(
                request: .init(item: item, streamURL: URL(string: "https://fixture.invalid/movie.mp4")!,
                               audioTracks: tracks), kind: kind
            )
            for visit in 0..<3 {
                let engine = SpyVideoEngine()
                engine.supportsActivePictureAnalysis = true
                engine.audioTracks = tracks
                let store = SeriesTrackPreferenceStore(defaults: defaults, namespace: visit == 2 ? "other" : nil)
                var zoomDefaults = VideoZoomDefaults()
                zoomDefaults[.current] = .init(mode: .stretch)
                let model = PlayerViewModel(
                    provider: provider, itemID: item.id,
                    playbackSettings: .init(rememberAudioTrackPerSeries: false, videoZoom: zoomDefaults),
                    seriesTrackStore: store, engineFactory: .init(makeNative: { _ in engine })
                )
                let expected = visit == 1 ? PlayerVideoZoom(mode: .custom, customPercent: 117) : .init(mode: .stretch)
                engine.onLoad = { [weak model] in
                    XCTAssertEqual(model?.controls.videoZoom.settings, expected, "Restore before engine load.")
                }
                await model.load()
                XCTAssertEqual(model.phase, .ready)
                XCTAssertEqual(engine.lastLoadedRequest?.preferredAudioLanguages.contains("fr"), visit == 1)
                if visit == 0 {
                    XCTAssertNil(defaults.data(forKey: "com.plozz.seriesTrackPreferences"),
                                 "The automatic default must not create title records.")
                    model.selectAudioOption(id: 2)
                    model.controls.videoZoom.setCustomPercent(117)
                }
                await model.stop()
            }
        }
    }

    func testAutoCropFramingFollowsTheProfileAcrossDifferentMoviesBeforeLoad() async throws {
        for kind in [ProviderKind.jellyfin, .plex] {
            let suite = "MovieAutoCrop-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let visits: [(id: String, namespace: String?, expectedMode: VideoZoomPreference.Mode,
                          expectedSafe: Bool, pinchToEdges: Bool?)] = [
                ("first", nil, .fit, false, false),
                ("second", nil, .fit, false, nil),
                ("old-title", nil, .picture, false, true),
                ("first", nil, .fit, false, nil),
                ("second", "guest", .fit, false, nil)
            ]
            for visit in visits {
                let settings = PlaybackSettingsModel(store: PlaybackSettingsStore(
                    defaults: defaults, namespace: visit.namespace
                ))
                let titles = SeriesTrackPreferenceStore(defaults: defaults, namespace: visit.namespace)
                let item = MediaItem(id: visit.id, title: "Film", kind: .movie,
                                     sourceAccountID: "account")
                if visit.id == "old-title" {
                    let memory = SeriesTrackMemory(store: titles, accountFallbackID: "account",
                                                   rememberAudio: false, rememberSubtitle: false, zoomPlatform: .current)
                    memory.recordVideoZoom(.init(mode: .picture), for: item)
                }
                let engine = SpyVideoEngine()
                engine.supportsActivePictureAnalysis = true
                let provider = RecordingPlaybackProvider(
                    request: .init(item: item, streamURL: URL(string: "https://fixture.invalid/movie.mp4")!),
                    kind: kind
                )
                let model = PlayerViewModel(
                    provider: provider, itemID: item.id, episodeItem: item,
                    playbackSettings: settings.settings, seriesTrackStore: titles,
                    engineFactory: .init(makeNative: { _ in engine })
                )
                model.controls.videoZoom.bindAutoCropFraming(to: settings, platform: .current)
                engine.onLoad = { [weak model] in
                    XCTAssertEqual(model?.controls.videoZoom.settings.mode, visit.expectedMode)
                    XCTAssertEqual(model?.controls.videoZoom.settings.pictureFitsInsideSafeArea, visit.expectedSafe,
                                   "Apply shared framing before the first frame, including the Auto-crop reset.")
                }
                await model.load()
                XCTAssertEqual(model.phase, .ready)
                if let fillsScreen = visit.pinchToEdges {
                    model.controls.videoZoom.setPinchZoom(fillsScreen: fillsScreen)
                }
                await model.stop()
            }
        }
    }

    func testDiscPlaylistSelectionIsBoundToCatalogAndSuppressesLibraryProgress() async throws {
        let request = try discRequest()
        let item = request.item
        let provider = RecordingPlaybackProvider(request: request)
        let engine = SpyVideoEngine()
        let video = DiscVideo(playlist: 2, duration: 6, chapterCount: 1)
        engine.discVideoCatalog = [video]
        let stopped = PlaybackStoppedRecorder()
        let discarded = PlaybackStoppedRecorder()
        let model = PlayerViewModel(
            provider: provider, itemID: item.id,
            engineFactory: .init(makeNative: { _ in SpyVideoEngine() }, makePlozzigen: { engine }),
            onPlaybackStopped: { stopped.record(position: $0, percent: $1) },
            onPlaybackStoppedWithoutProgress: { discarded.record(position: 0, percent: 0) }
        )
        await model.load()
        XCTAssertTrue(model.hasDiscVideos)
        XCTAssertThrowsError(try model.playDiscVideo(video))
        let catalog = try await model.loadDiscVideos()
        XCTAssertEqual(catalog, [video])
        XCTAssertThrowsError(try model.playDiscVideo(.init(playlist: 3, duration: 6, chapterCount: 1)))
        engine.currentTime = 8
        try model.playDiscVideo(video)
        for _ in 0..<1000 where engine.lastLoadedRequest?.discPlaylistOverride != 2 || model.phase != .ready {
            await Task.yield()
        }
        let selected = try XCTUnwrap(engine.lastLoadedRequest)
        XCTAssertEqual(selected.discPlaylistOverride, 2)
        XCTAssertTrue(selected.suppressOrdinaryWatchReporting)
        XCTAssertNil(selected.item.runtime)
        XCTAssertEqual(engine.currentTime, 0)
        XCTAssertThrowsError(try model.playDiscVideo(video), "Old catalogs cannot control a replacement attempt")
        let before = await provider.reports
        XCTAssertEqual(before.last?.event, .stop)
        XCTAssertEqual(before.last?.progress.positionSeconds, 8)
        engine.currentTime = 5
        engine.onProgress?()
        model.playVideoWithoutMenus()
        for _ in 0..<1000 where engine.lastLoadedRequest?.discPlaylistOverride != nil || model.phase != .ready {
            await Task.yield()
        }
        XCTAssertNil(engine.lastLoadedRequest?.discPlaylistOverride)
        XCTAssertEqual(engine.lastLoadedRequest?.suppressOrdinaryWatchReporting, false)
        XCTAssertEqual(engine.currentTime, 8, "Returning to the feature restores its own timeline")
        _ = try await model.loadDiscVideos()
        try model.playDiscVideo(video)
        for _ in 0..<1000 where engine.lastLoadedRequest?.discPlaylistOverride != 2 || model.phase != .ready {
            await Task.yield()
        }
        let beforeEnd = await provider.reports
        engine.onEnded?()
        XCTAssertTrue(model.shouldDismiss)
        XCTAssertNil(model.pendingNextEpisode)
        await model.stop()
        let after = await provider.reports
        XCTAssertEqual(after.count, beforeEnd.count)
        XCTAssertEqual(stopped.count, 0, "A disc extra must not update the shell's movie progress")
        XCTAssertNotNil(discarded.onlyCall, "Release the previously registered feature session without a mutation")
        await model.stop()
        XCTAssertEqual(discarded.count, 1)
    }

    private func discRequest() throws -> PlaybackRequest {
        let item = MediaItem(id: "disc", title: "Disc", kind: .movie, runtime: 120)
        let anchor = try NetworkFileLocator(
            accountID: "fixture", sourceID: "fixture", credentialRevision: CredentialRevision(),
            relativePath: "Movie/BDMV/index.bdmv",
            representation: .init(
                size: 40, identity: .init(kind: .strongETag, value: "\"index\""), consistency: .changeDetecting
            ), formatHint: .init(container: "bdmv")
        )
        let disc = try NetworkDiscLocator(anchor: anchor, files: [.init(path: "BDMV/index.bdmv", locator: anchor)])
        var request = PlaybackRequest(item: item, streamURL: URL(fileURLWithPath: "/fixture/index.bdmv"))
        request.playbackSource = .networkDisc(disc)
        return request
    }

    func testFailedDiscRetryKeepsShellProgressSuppressedWithoutARequest() async throws {
        var request = try discRequest()
        request.discPlaylistOverride = 2
        let provider = RecordingPlaybackProvider(request: request)
        let engine = SpyVideoEngine()
        let stopped = PlaybackStoppedRecorder()
        let discarded = PlaybackStoppedRecorder()
        let model = PlayerViewModel(
            provider: provider, itemID: request.item.id,
            engineFactory: .init(makeNative: { _ in SpyVideoEngine() }, makePlozzigen: { engine }),
            onPlaybackStopped: { stopped.record(position: $0, percent: $1) },
            onPlaybackStoppedWithoutProgress: { discarded.record(position: 0, percent: 0) }
        )
        await model.load()
        engine.currentTime = 45
        engine.onProgress?()
        model.handoffSetPhase(.failed(.unknown("Fixture disc failure")))
        await provider.setPlaybackInfoError(.notFound)
        model.retryPlayback()
        let deadline = ContinuousClock.now + .seconds(5)
        while model.phase == .loading, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .failed = model.phase else { return XCTFail("Expected failed resolution") }
        await model.stop()
        XCTAssertEqual(stopped.count, 0)
        XCTAssertEqual(discarded.count, 1)
    }
    #endif

    func testSongTapStopsOnPauseSeekAndStopAcrossProviders() async throws {
        for kind in [ProviderKind.jellyfin, .plex] {
            let item = MediaItem(id: "song", title: "Song fixture", kind: .movie)
            let provider = RecordingPlaybackProvider(
                request: .init(item: item, streamURL: URL(string: "https://fixture.invalid/video.mp4")!),
                kind: kind
            )
            let engine = SpyVideoEngine()
            engine.providesSongTap = true
            engine.duration = 120
            let model = PlayerViewModel(provider: provider, itemID: item.id, engineFactory: .init(makeNative: { _ in engine }))
            await model.load()
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertTrue(engine.songTapActive)
            XCTAssertTrue(model.controls.songRecognition.isAvailable)
            model.controls.songRecognition.state = .found(.init(title: "Current", artist: nil, artworkURL: nil, appleMusicURL: nil))
            model.setPaused(true)
            XCTAssertFalse(engine.songTapActive)
            XCTAssertNotEqual(model.controls.songRecognition.state, .idle, "Pause retains the current card without processing audio.")
            model.requestSeek(to: 20, origin: "song-test")
            XCTAssertEqual(model.controls.songRecognition.state, .idle)
            XCTAssertTrue(model.controls.songRecognition.isAvailable, "A seek must preserve the song slot's geometry.")
            XCTAssertFalse(engine.songTapActive)
            model.setPaused(false)
            XCTAssertFalse(engine.songTapActive, "Resuming during a pending seek must not analyze pre-seek audio.")
            let deadline = ContinuousClock.now + .seconds(2)
            while !engine.songTapActive, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(engine.songTapActive)
            let installs = engine.songTapInstalls
            await model.handoffPlayResolved(
                .init(item: item, streamURL: URL(string: "https://fixture.invalid/reloaded.mp4")!),
                engineKind: .native, startPosition: 20
            )
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertGreaterThan(engine.songTapInstalls, installs, "Engine handoffs must replace the old recognition owner.")
            XCTAssertTrue(engine.songTapActive)
            engine.onEnded?()
            XCTAssertFalse(engine.songTapActive, "Natural EOF must immediately stop recognition.")
            await model.stop()
            XCTAssertFalse(engine.songTapActive)
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertFalse(engine.songTapActive, "Cancelled recognition must not resurrect after stop.")
        }
    }

    func testDisabledSongRecognitionNeverInstallsATap() async throws {
        let item = MediaItem(id: "song-off", title: "Song fixture", kind: .movie)
        let provider = RecordingPlaybackProvider(request: .init(
            item: item, streamURL: URL(string: "https://fixture.invalid/video.mp4")!
        ))
        let engine = SpyVideoEngine()
        engine.providesSongTap = true
        var settings = PlaybackSettings()
        settings.identifySongs = false
        let model = PlayerViewModel(
            provider: provider, itemID: item.id, playbackSettings: settings,
            engineFactory: .init(makeNative: { _ in engine })
        )
        await model.load()
        model.setPaused(true)
        model.setPaused(false)
        model.requestSeek(to: 10, origin: "song-off-test")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(engine.songTapInstalls, 0)
        XCTAssertFalse(model.controls.songRecognition.isAvailable)
        await model.stop()
    }

    func testLocalPlaybackBypassesServerResolutionAcrossProviders() async {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie)
        let localURL = URL(fileURLWithPath: "/fixture/download.mp4")
        for kind in [ProviderKind.jellyfin, .plex, .emby, .silo] {
            let provider = RecordingPlaybackProvider(
                request: .init(item: item, streamURL: URL(string: "https://fixture.invalid/remote.mp4")!),
                kind: kind
            )
            let engine = SpyVideoEngine()
            let model = PlayerViewModel(
                provider: provider, itemID: item.id, mediaSourceID: "remote-4k",
                offlineItem: item,
                offlinePlaybackResolver: LocalPlaybackFixture(files: [item.id: localURL]),
                playbackSettings: .init(showUpNextCard: false),
                engineFactory: .init(makeNative: { _ in engine })
            )
            await model.load()
            let calls = await provider.playbackInfoCallCountValue()
            XCTAssertEqual(calls, 0, kind.rawValue)
            XCTAssertEqual(engine.lastLoadedRequest?.streamURL, localURL)
            await model.stop()
        }
    }

    func testEpisodePrefetchResolvesTheIncomingDownloadBeforeTheServer() async throws {
        let current = MediaItem(id: "current", title: "Current", kind: .episode)
        let next = MediaItem(id: "next", title: "Next", kind: .episode)
        let localURL = URL(fileURLWithPath: "/fixture/next.mp4")
        let provider = RecordingPlaybackProvider(request: .init(
            item: next, streamURL: URL(string: "https://fixture.invalid/next.mp4")!
        ))
        let model = PlayerViewModel(
            provider: provider, itemID: current.id, offlineItem: current,
            offlinePlaybackResolver: LocalPlaybackFixture(files: [
                current.id: URL(fileURLWithPath: "/fixture/current.mp4"),
                next.id: localURL
            ]),
            engineFactory: .init(makeNative: { _ in SpyVideoEngine() })
        )
        await model.load()
        for forceTranscode in [false, true] {
            let resolved = try await model.upNextResolveAndRoute(item: next, forceTranscode: forceTranscode)
            XCTAssertEqual(resolved.request.item.id, next.id)
            XCTAssertEqual(resolved.request.streamURL, localURL)
        }
        let calls = await provider.playbackInfoCallCountValue()
        XCTAssertEqual(calls, 0)
        await model.stop()
    }

    func testNewlyAvailableDownloadSupersedesAnAdoptedServerStream() async {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie)
        let localURL = URL(fileURLWithPath: "/fixture/download.mp4")
        let remote = PlaybackRequest(
            item: item, streamURL: URL(string: "https://fixture.invalid/remote.mp4")!
        )
        let provider = RecordingPlaybackProvider(request: remote)
        let engine = SpyVideoEngine()
        let model = PlayerViewModel(
            provider: provider, itemID: item.id, offlineItem: item,
            offlinePlaybackResolver: LocalPlaybackFixture(files: [item.id: localURL]),
            playbackSettings: .init(showUpNextCard: false),
            engineFactory: .init(makeNative: { _ in engine }),
            adoptedResolved: .init(itemID: item.id, request: remote, engineKind: .native)
        )
        await model.load()
        let calls = await provider.playbackInfoCallCountValue()
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(engine.lastLoadedRequest?.streamURL, localURL)
        await model.stop()
    }

    func testSkipContentGatesUseTheSharedClassificationOnBothProviders() async throws {
        let fixtures: [(MediaItem, ContentCategory)] = [
            (.init(id: "movie", title: "Movie", kind: .movie), .movie),
            (.init(id: "episode", title: "Episode", kind: .episode), .tvShow),
            (.init(id: "anime", title: "Anime", kind: .episode, providerIDs: ["AniList": "100"]), .anime),
            (.init(id: "anime-film", title: "Anime film", kind: .movie, genres: ["Anime"]), .anime)
        ]
        let segment = MediaSegment(id: "intro", kind: .intro, start: 10, end: 70)
        for providerKind in [ProviderKind.jellyfin, .plex] {
            for (item, category) in fixtures {
                for enabled in [false, true] {
                    let provider = RecordingPlaybackProvider(
                        request: .init(item: item, streamURL: URL(string: "https://fixture.invalid/video.mp4")!),
                        kind: providerKind, segments: [segment]
                    )
                    let engine = SpyVideoEngine()
                    let settings = PlaybackSettings(
                        skipIntros: .autoDelay,
                        skipContentCategories: enabled ? [category] : Set(ContentCategory.allCases).subtracting([category]),
                        skipAutomaticDelaySeconds: 17, useCommunityMarkers: false,
                        showUpNextCard: false
                    )
                    let viewModel = PlayerViewModel(
                        provider: provider, itemID: item.id, playbackSettings: settings,
                        engineFactory: .init(makeNative: { _ in engine })
                    )
                    await viewModel.load()
                    for _ in 0..<1_000 where enabled && viewModel.controls.skipSegments.segments.isEmpty {
                        await Task.yield()
                    }
                    let calls = await provider.segmentCallCount
                    XCTAssertEqual(calls, enabled ? 1 : 0, "\(providerKind) \(item.id)")
                    viewModel.controls.currentSeconds = 20
                    XCTAssertEqual(viewModel.controls.skipMode, enabled ? .autoDelay : .off)
                    XCTAssertEqual(viewModel.controls.automaticSkipDelay, enabled ? 17 : 0)
                    XCTAssertEqual(viewModel.controls.skipButtonVisible, enabled)
                    await viewModel.stop()
                }
            }
        }
    }

    func testContentSpecificMarkerModesReachPlaybackOnBothProviders() async {
        let fixtures: [(MediaItem, SkipIntrosMode, TimeInterval, TimeInterval)] = [
            (.init(id: "movie", title: "Movie", kind: .movie), .autoDelay, 17, 3),
            (.init(id: "episode", title: "Episode", kind: .episode), .on, 0, 8),
            (.init(id: "anime", title: "Anime", kind: .episode, providerIDs: ["AniList": "100"]), .off, 0, 9),
            (.init(id: "anime-film", title: "Anime film", kind: .movie, genres: ["Anime"]), .off, 0, 9)
        ]
        var settings = PlaybackSettings(useCommunityMarkers: false, showUpNextCard: false)
        settings.setConfiguredSkipMode(.autoDelay, for: .intro, category: .movie)
        settings.setSkipAutomaticDelay(17, for: .intro, category: .movie)
        settings.setConfiguredSkipMode(.off, for: .intro, category: .anime)
        for (category, seconds) in [(ContentCategory.movie, 3), (.tvShow, 8), (.anime, 9)] {
            settings.setConfiguredSkipMode(.autoDelay, for: .credits, category: category)
            settings.setSkipAutomaticDelay(seconds, for: .credits, category: category)
        }
        for providerKind in [ProviderKind.jellyfin, .plex] {
            for (item, introMode, introDelay, creditsDelay) in fixtures {
                let provider = RecordingPlaybackProvider(
                    request: .init(item: item, streamURL: URL(string: "https://fixture.invalid/video.mp4")!),
                    kind: providerKind, segments: [
                        .init(id: "intro", kind: .intro, start: 10, end: 70),
                        .init(id: "credits", kind: .credits, start: 100, end: 170)
                    ]
                )
                let engine = SpyVideoEngine()
                let model = PlayerViewModel(
                    provider: provider, itemID: item.id, playbackSettings: settings,
                    engineFactory: .init(makeNative: { _ in engine })
                )
                await model.load()
                for _ in 0..<1_000 where model.controls.skipSegments.segments.isEmpty { await Task.yield() }
                XCTAssertEqual(model.controls.skipSegments.segments.count, 2)
                model.controls.currentSeconds = 20
                XCTAssertEqual(model.controls.skipMode, introMode, "\(providerKind) \(item.id)")
                XCTAssertEqual(model.controls.automaticSkipDelay, introDelay)
                XCTAssertEqual(model.controls.skipButtonVisible, introMode != .off)
                model.controls.currentSeconds = 120
                XCTAssertEqual(model.controls.skipMode, .autoDelay)
                XCTAssertEqual(model.controls.automaticSkipDelay, creditsDelay)
                await model.stop()
            }
        }
    }

    func testAutoSkipNeverChainsIntoABogusMarkerAtTheLanding() async throws {
        let item = MediaItem(id: "episode", title: "Episode", kind: .episode, runtime: 2_400)
        // An outro covering everything after the intro is not closing credits. Exclude it
        // so an automatic intro skip cannot chain into it.
        let provider = RecordingPlaybackProvider(
            request: .init(item: item, streamURL: URL(string: "https://fixture.invalid/video.mp4")!),
            segments: [
                .init(id: "intro", kind: .intro, start: 54.346, end: 82.5),
                .init(id: "credits", kind: .credits, start: 82.5, end: 2_400)
            ]
        )
        let engine = SpyVideoEngine()
        engine.duration = 2_400
        let model = PlayerViewModel(
            provider: provider, itemID: item.id,
            playbackSettings: .init(
                skipIntros: .autoInstant, useCommunityMarkers: false, autoPlayNextEpisode: false
            ),
            engineFactory: .init(makeNative: { _ in engine })
        )
        await model.load()
        let deadline = ContinuousClock.now + .seconds(3)
        while model.controls.skipSegments.segments.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.controls.skipSegments.segments.map(\.kind), [.intro],
                       "The outro that runs from the intro's end to EOF is malformed and absent.")

        model.controls.currentSeconds = 60
        model.autoSkipActiveSegment()

        XCTAssertEqual(model.controls.pendingSeekTarget, 82.5)
        XCTAssertEqual(model.controls.skipSegments.skippedLanding, 82.5)
        XCTAssertNil(model.controls.activeSkipSegment)
        model.controls.currentSeconds = 88
        XCTAssertNil(model.controls.activeSkipSegment,
                     "A skip only skips its own segment; there is nothing else to chain into.")
        await model.stop()
    }

    func testOneSkipPressSeeksToTheWholeSegmentEndOnceAndRemovesTheButton() async throws {
        let item = MediaItem(id: "episode", title: "Episode", kind: .episode, runtime: 1_800)
        let intro = MediaSegment(
            id: "theintrodb-intro-0", kind: .intro, start: 54.346, end: 82.5
        )
        let provider = RecordingPlaybackProvider(
            request: .init(item: item, streamURL: URL(string: "https://fixture.invalid/video.mp4")!),
            segments: [intro]
        )
        let engine = SpyVideoEngine()
        engine.duration = 1_800
        let model = PlayerViewModel(
            provider: provider, itemID: item.id,
            playbackSettings: .init(skipIntros: .on, useCommunityMarkers: false),
            engineFactory: .init(makeNative: { _ in engine })
        )
        await model.load()
        let deadline = ContinuousClock.now + .seconds(3)
        while model.controls.skipSegments.segments.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.controls.skipSegments.segments.map(\.end), [82.5])
        model.controls.currentSeconds = 54.4
        XCTAssertTrue(model.controls.skipButtonVisible)

        model.skipActiveSegment()

        XCTAssertEqual(
            model.controls.pendingSeekTarget, 82.5,
            "Skip seeks to the whole segment's end, never a ±skip interval."
        )
        XCTAssertFalse(model.controls.skipButtonVisible, "The button leaves after its single press.")
        let seekDeadline = ContinuousClock.now + .seconds(3)
        while engine.currentTime != 82.5, ContinuousClock.now < seekDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(engine.currentTime, 82.5)
        XCTAssertEqual(model.controls.currentSeconds, 82.5)
        XCTAssertNil(model.controls.activeSkipSegment, "One press skips the segment exactly once.")
        await model.stop()
    }

    func testDisabledSkipContentStillLoadsUpNextMarkersWithoutCommunityLookupOrSkipButton() async {
        let item = MediaItem(
            id: "movie", title: "Movie", kind: .movie, providerIDs: ["Imdb": "tt1234567"]
        )
        let marker = MediaSegment(id: "intro", kind: .intro, start: 10, end: 70)
        let provider = RecordingPlaybackProvider(
            request: .init(item: item, streamURL: URL(string: "https://fixture.invalid/video.mp4")!),
            segments: [marker]
        )
        let engine = SpyVideoEngine()
        let community = RecordingCommunityMarkers()
        let viewModel = PlayerViewModel(
            provider: provider, itemID: item.id,
            playbackSettings: .init(skipIntros: .autoInstant, skipContentCategories: [.tvShow, .anime]),
            communitySkipMarkers: community,
            engineFactory: .init(makeNative: { _ in engine })
        )
        await viewModel.load()
        for _ in 0..<1_000 where viewModel.controls.skipSegments.segments.isEmpty {
            await Task.yield()
        }
        XCTAssertEqual(viewModel.controls.skipSegments.segments, [marker])
        XCTAssertEqual(viewModel.controls.skipModes, .allOff)
        viewModel.controls.currentSeconds = 20
        XCTAssertFalse(viewModel.controls.skipButtonVisible)
        let queries = await community.queries
        XCTAssertTrue(queries.isEmpty)
        await viewModel.stop()
    }

    func testSharedInstantDefaultAndAnimeExceptionReachPlaybackOnBothProviders() async {
        let fixtures: [(MediaItem, Bool)] = [
            (.init(id: "movie", title: "Movie", kind: .movie), false),
            (.init(id: "episode", title: "Episode", kind: .episode), false),
            (.init(id: "anime", title: "Anime", kind: .episode, providerIDs: ["AniList": "100"]), true),
            (.init(id: "anime-film", title: "Anime film", kind: .movie, genres: ["Anime"]), true)
        ]
        var settings = PlaybackSettings(useCommunityMarkers: false, showUpNextCard: false)
        settings.setConfiguredSkipMode(.autoInstant)
        settings.setConfiguredSkipMode(.on, for: .intro, category: .anime)
        for inherits in [false, true] {
            if inherits { settings.useDefaultSkipRule(for: .intro, category: .anime) }
            for providerKind in [ProviderKind.jellyfin, .plex] {
                for (item, anime) in fixtures {
                    let provider = RecordingPlaybackProvider(
                        request: .init(item: item, streamURL: URL(string: "https://fixture.invalid/video.mp4")!),
                        kind: providerKind, segments: [
                            .init(id: "intro", kind: .intro, start: 10, end: 70),
                            .init(id: "credits", kind: .credits, start: 100, end: 170)
                        ]
                    )
                    let engine = SpyVideoEngine()
                    let model = PlayerViewModel(
                        provider: provider, itemID: item.id, playbackSettings: settings,
                        engineFactory: .init(makeNative: { _ in engine })
                    )
                    await model.load()
                    for _ in 0..<1_000 where model.controls.skipSegments.segments.isEmpty { await Task.yield() }
                    XCTAssertEqual(model.controls.skipSegments.segments.count, 2)
                    model.controls.currentSeconds = 20
                    XCTAssertEqual(model.controls.skipMode, anime && !inherits ? .on : .autoInstant)
                    XCTAssertEqual(model.controls.automaticSkipDelay, 0)
                    model.controls.currentSeconds = 120
                    XCTAssertEqual(model.controls.skipMode, .autoInstant)
                    await model.stop()
                }
            }
        }
    }

    func testAutomaticSkipUsesTheActiveMarkerDuration() {
        let controls = PlayerControlsModel()
        controls.skipModes = SkipMarkerModes(
            base: .autoDelay, automaticDelay: 13, automaticDelayOverrides: [.credits: 27]
        )
        controls.skipSegments.segments = [
            .init(id: "intro", kind: .intro, start: 10, end: 60),
            .init(id: "credits", kind: .credits, start: 100, end: 200)
        ]
        controls.currentSeconds = 20
        XCTAssertEqual(controls.automaticSkipDelay, 13)
        controls.currentSeconds = 110
        XCTAssertEqual(controls.automaticSkipDelay, 27)
    }

    func testCommunityMarkersResolveSeriesOrderAndTVDBEvenWithExistingTMDB() async throws {
        let item = MediaItem(id: "episode", title: "Episode", kind: .episode,
                             seasonNumber: 1, episodeNumber: 2, seriesID: "series",
                             providerIDs: ["SeriesTmdb": "1396", "Tvdb": "349232"])
        let series = MediaItem(id: "series", title: "Series", kind: .series, episodeOrdering: .dvd,
                               providerIDs: ["Tvdb": "81189", "Tmdb": "999"])
        let provider = RecordingPlaybackProvider(request: .init(
            item: series, streamURL: URL(string: "https://fixture.invalid/video.mp4")!
        ))
        let service = RecordingCommunityMarkers()
        _ = await PlayerViewModel.communitySegments(
            for: item, sources: [.introDB, .theIntroDB], duration: 3000, provider: provider,
            seriesIDResolver: { XCTFail("Do not fetch the same series twice"); return nil }, service: service
        )
        let queries = await service.queries
        let query = try XCTUnwrap(queries.first)
        XCTAssertEqual(query.tvdbID, "81189")
        XCTAssertEqual(query.tvdbEpisodeID, "349232")
        XCTAssertEqual(query.tmdbID, "1396")
        XCTAssertEqual(query.episodeOrdering, .dvd)
        XCTAssertEqual(query.duration, 3000)
        let requests = await provider.itemCallCount
        XCTAssertEqual(requests, 1)
    }

    func testCommunityResolverFillsTVDBWithoutReplacingKnownSeriesIDs() async throws {
        let item = MediaItem(id: "episode", title: "Episode", kind: .episode,
                             seasonNumber: 1, episodeNumber: 2, providerIDs: ["SeriesTmdb": "1396"])
        let provider = RecordingPlaybackProvider(request: .init(
            item: item, streamURL: URL(string: "https://fixture.invalid/video.mp4")!
        ))
        let service = RecordingCommunityMarkers()
        _ = await PlayerViewModel.communitySegments(
            for: item, sources: [.theIntroDB], duration: nil, provider: provider,
            seriesIDResolver: { ["Tvdb": "81189", "Tmdb": "999"] }, service: service
        )
        let query = await service.queries.first
        XCTAssertEqual(query?.tvdbID, "81189")
        XCTAssertEqual(query?.tmdbID, "1396")
        let requests = await provider.itemCallCount
        XCTAssertEqual(requests, 0)
    }

    func testCombinedEpisodesAndDisabledCommunityDoNotFetchMetadata() async {
        var item = MediaItem(id: "episode", title: "Episode", kind: .episode,
                             seasonNumber: 1, episodeNumber: 2, episodeNumberEnd: 3, seriesID: "series")
        let provider = RecordingPlaybackProvider(request: .init(
            item: item, streamURL: URL(string: "https://fixture.invalid/video.mp4")!
        ))
        let service = RecordingCommunityMarkers()
        _ = await PlayerViewModel.communitySegments(
            for: item, sources: [.theIntroDB], duration: 3000, provider: provider,
            seriesIDResolver: nil, service: service
        )
        item.episodeNumberEnd = nil
        _ = await PlayerViewModel.communitySegments(
            for: item, sources: [], duration: 3000, provider: provider,
            seriesIDResolver: nil, service: service
        )
        let queries = await service.queries
        let requests = await provider.itemCallCount
        XCTAssertTrue(queries.isEmpty)
        XCTAssertEqual(requests, 0)
    }

    func testCancelledCommunityLookupDoesNotPublishOrCallService() async {
        let item = MediaItem(id: "episode", title: "Episode", kind: .episode,
                             seasonNumber: 1, episodeNumber: 2)
        let provider = RecordingPlaybackProvider(request: .init(
            item: item, streamURL: URL(string: "https://fixture.invalid/video.mp4")!
        ))
        let service = RecordingCommunityMarkers()
        let lookup = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await PlayerViewModel.communitySegments(
                for: item, sources: [.theIntroDB], duration: 3000, provider: provider,
                seriesIDResolver: nil, service: service
            )
        }
        let segments = await lookup.value
        let queries = await service.queries
        XCTAssertTrue(segments.isEmpty)
        XCTAssertTrue(queries.isEmpty)
    }

    func testCenterSpinnerDisappearsForDisplayedVideoWhileScrubSeekRemainsPending() async {
        let request = PlaybackRequest(
            item: .init(id: "movie", title: "Movie", kind: .movie),
            streamURL: URL(string: "https://fixture.test/movie.mp4")!, startPosition: 134
        )
        let engine = SpyVideoEngine()
        let viewModel = PlayerViewModel(
            provider: RecordingPlaybackProvider(request: request), itemID: "movie",
            engineFactory: .init(makeNative: { _ in engine })
        )
        await viewModel.load()
        XCTAssertTrue(viewModel.showBringUpSpinner)
        viewModel.controls.isSeeking = true
        engine.currentTime = 0.5
        engine.hasPresentedVideoFrame = true
        XCTAssertFalse(viewModel.showBringUpSpinner)
        XCTAssertTrue(viewModel.controls.isSeeking, "The center cover must not fake completion of the scrub-bar seek")
        engine.isPaused = true
        XCTAssertFalse(viewModel.showBringUpSpinner, "An already displayed paused picture needs no center cover")
        await viewModel.stop()
    }

    func testSequenceCardsFillThePlayerBandWithRoomForArtworkAndTitles() {
        for metrics in [PlayerCardMetrics.tv, .horizontalWide, .horizontalNarrow] {
            let layout = PlayerSequenceLayout(
                metrics: metrics, cardMetrics: .standard, contained: false,
                hasError: false
            )
            XCTAssertEqual(layout.rowHeight, metrics.cardHeight)
            XCTAssertGreaterThan(layout.cardWidth, metrics.castCardWidth)
            XCTAssertGreaterThan(layout.imageHeight, metrics.castHeadshot * 0.9)
            XCTAssertGreaterThanOrEqual(
                layout.titleHeight, metrics.castNameSize * (layout.compact ? 1 : 2)
            )
            XCTAssertEqual(layout.cardWidth - layout.imageWidth, layout.cardMetrics.cardInset * 2)
            XCTAssertEqual(
                layout.imageHeight + layout.titleHeight + layout.cardMetrics.cardInset * 2
                    + layout.cardMetrics.landscapeCaptionInset
                    + layout.cardMetrics.landscapeCaptionTopSpacing,
                layout.rowHeight
            )

            let episodes = PlayerSequenceLayout(
                metrics: metrics, cardMetrics: .standard, contained: true,
                hasError: false
            )
            XCTAssertEqual(
                episodes.rowHeight + episodes.containerVerticalInset * 2,
                metrics.cardHeight
            )
            XCTAssertEqual(episodes.columnSpacing, metrics.columnSpacing)
            XCTAssertEqual(layout.columnSpacing, metrics.columnSpacing)
            XCTAssertGreaterThan(episodes.imageHeight, metrics.castHeadshot * 0.85)
            #if canImport(UIKit)
            XCTAssertEqual(
                episodes.titleHeight,
                ceil(UIFont.systemFont(ofSize: metrics.castNameSize, weight: .semibold).lineHeight)
            )
            #endif
            XCTAssertEqual(episodes.bottomInset, episodes.cardMetrics.cardInset)
            XCTAssertEqual(episodes.episodeOffset(for: 0), 0)
            XCTAssertEqual(episodes.episodeOffset(for: 1), episodes.cardWidth + episodes.columnSpacing)
            XCTAssertEqual(
                episodes.imageHeight + episodes.titleHeight + episodes.cardMetrics.landscapeCaptionTopSpacing
                    + episodes.cardMetrics.cardInset + episodes.bottomInset,
                episodes.rowHeight
            )
        }

        let portrait = PlayerSequenceLayout(
            metrics: .verticalNarrow, cardMetrics: .standard, contained: true,
            hasError: false
        )
        XCTAssertEqual(
            portrait.rowHeight + portrait.containerVerticalInset * 2,
            portrait.metrics.cardHeight
        )
        let tv = PlayerSequenceLayout(
            metrics: .tv, cardMetrics: .standard, contained: false,
            hasError: false
        )
        XCTAssertGreaterThan(tv.imageHeight, 175)
        let tvEpisodes = PlayerSequenceLayout(
            metrics: .tv, cardMetrics: .standard, contained: true, hasError: false
        )
        XCTAssertGreaterThan(tvEpisodes.imageHeight, 205)
        XCTAssertGreaterThan(tvEpisodes.imageWidth, 365)
        XCTAssertEqual(tvEpisodes.columnSpacing, 28)
        XCTAssertEqual(tvEpisodes.columnSpacing + tvEpisodes.cardMetrics.cardInset * 2, 52)
    }

    func testHorizontalEpisodeAndPlaylistRailsFitAQuarterStillWithoutTakingCaptionSpace() {
        for width: CGFloat in [393, 668, 1024, 1640, 1920] {
            for metrics in [PlayerCardMetrics.tv, .horizontalWide, .horizontalNarrow] {
                for contained in [true, false] {
                    let layout = PlayerSequenceLayout(metrics: metrics, cardMetrics: .standard, contained: contained,
                                                      hasError: false, viewportWidth: width)
                    let pitch = layout.cardWidth + layout.columnSpacing
                    let available = width - layout.cardMetrics.cardInset
                    let lastLeading = floor(available / pitch) * pitch
                    XCTAssertEqual((available - lastLeading) / layout.imageWidth, 0.25, accuracy: 0.0001)
                    XCTAssertLessThanOrEqual(layout.imageHeight + layout.titleHeight + layout.cardMetrics.cardInset
                                             + layout.bottomInset + layout.cardMetrics.landscapeCaptionTopSpacing,
                                             layout.rowHeight + 0.01)
                }
            }
        }
    }

    func testMobileWakeIntentCoversStartupAndBufferingButRespectsPause() async {
        let (viewModel, engine, _) = makeViewModel()
        XCTAssertEqual(viewModel.phase, .loading)
        XCTAssertFalse(engine.preventsDisplaySleep)
        XCTAssertTrue(viewModel.wantsForegroundDisplayAwake)

        viewModel.setPaused(true)
        XCTAssertFalse(viewModel.wantsForegroundDisplayAwake)
        viewModel.setPaused(false)
        XCTAssertTrue(viewModel.wantsForegroundDisplayAwake)

        await viewModel.load()
        XCTAssertEqual(viewModel.phase, .ready)
        engine.isPaused = true
        viewModel.controls.isPaused = true
        XCTAssertFalse(engine.preventsDisplaySleep)
        XCTAssertTrue(viewModel.wantsForegroundDisplayAwake,
                      "Waiting for frames is not a user pause")
        viewModel.setPaused(true)
        XCTAssertFalse(viewModel.wantsForegroundDisplayAwake)
        viewModel.setPaused(false)
        XCTAssertTrue(viewModel.wantsForegroundDisplayAwake)
        await viewModel.stop()
        XCTAssertFalse(viewModel.wantsForegroundDisplayAwake)
    }

    func testMobileWakeIntentEndsOnFailureAndReturnsForRetry() async {
        let (viewModel, _, _) = makeViewModel()
        await viewModel.load()
        XCTAssertTrue(viewModel.wantsForegroundDisplayAwake)
        viewModel.handoffSetPhase(.failed(.serverUnreachable))
        XCTAssertFalse(viewModel.wantsForegroundDisplayAwake)
        viewModel.handoffSetPhase(.loading)
        XCTAssertTrue(viewModel.wantsForegroundDisplayAwake)
        await viewModel.stop()
        XCTAssertFalse(viewModel.wantsForegroundDisplayAwake)
    }

    func testMobileWakeIntentEndsAtEOFEvenBeforePresentationDismisses() async {
        let (viewModel, engine, _) = makeViewModel()
        await viewModel.load()
        XCTAssertTrue(viewModel.wantsForegroundDisplayAwake)
        engine.onEnded?()
        XCTAssertFalse(viewModel.wantsForegroundDisplayAwake)
        await viewModel.stop()
    }

    func testDecoderPausedDuringStartupDoesNotBecomePausedPlaybackIntent() async {
        let (viewModel, engine, provider) = makeViewModel()
        engine.isPaused = true
        viewModel.controls.isPaused = true
        XCTAssertTrue(viewModel.wantsForegroundDisplayAwake)
        await viewModel.load()
        XCTAssertFalse(engine.isPaused)
        XCTAssertFalse(viewModel.controls.intendsPause)
        XCTAssertTrue(viewModel.wantsForegroundDisplayAwake)
        let reports = await provider.reports
        XCTAssertEqual(reports.first?.event.rawValue, "start")
        XCTAssertEqual(reports.first?.progress.isPaused, false)
        await viewModel.stop()
    }

    func testFailedEngineLoadDoesNotPublishReadyBeforeItsFailureCallbackRuns() async {
        let (viewModel, engine, provider) = makeViewModel()
        engine.failureDuringLoad = .invalidResponse
        await viewModel.load()
        XCTAssertEqual(engine.status, .failed(.invalidResponse))
        XCTAssertNotEqual(viewModel.phase, .ready)
        let reports = await provider.reports
        XCTAssertFalse(reports.contains { $0.event == .start })
        await viewModel.stop()
    }

    func testCancelledEngineLoadDoesNotPublishReadyOrPlaybackStart() async {
        let (viewModel, engine, provider) = makeViewModel()
        engine.cancelDuringLoad = true
        await viewModel.load()
        XCTAssertEqual(engine.status, .ready,
                       "Cancellation must win even if an engine returns a ready status")
        XCTAssertNotEqual(viewModel.phase, .ready)
        let reports = await provider.reports
        XCTAssertFalse(reports.contains { $0.event == .start })
        await viewModel.stop()
    }

    func testNowPlayingFollowsPauseSpeedAndEndsBeforeTransportDrain() async {
        let publisher = VideoNowPlayingPublisherSpy()
        let (viewModel, engine, _) = makeViewModel(nowPlayingPublisher: publisher)
        await viewModel.load()
        XCTAssertTrue(publisher.isActive)
        XCTAssertEqual(publisher.info[MPMediaItemPropertyTitle] as? String, "Movie")
        engine.preventsDisplaySleep = true
        viewModel.setPlaybackSpeed(1.5)
        XCTAssertEqual(publisher.info[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1.5)
        engine.maximumPlaybackSpeed = 2
        viewModel.setPlaybackSpeed(4)
        XCTAssertEqual(viewModel.controls.playbackSpeed, 2)
        XCTAssertEqual(publisher.info[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 2)
        publisher.command?(.pause)
        XCTAssertTrue(engine.isPaused)
        XCTAssertEqual(publisher.info[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
        publisher.command?(.play)
        XCTAssertTrue(viewModel.wantsForegroundDisplayAwake)

        let drain = PreCommitYieldGate()
        engine.drainGate = drain
        let stop = Task { await viewModel.stop() }
        await waitForGate(drain, entries: 1)
        XCTAssertFalse(publisher.isActive)
        XCTAssertTrue(publisher.info.isEmpty)
        XCTAssertFalse(viewModel.wantsForegroundDisplayAwake,
                       "A stopped player must release its lease before transport cleanup finishes")
        drain.releaseNext()
        await stop.value
    }

    func testNaturalEndClearsNowPlayingBeforeShellDismisses() async {
        let publisher = VideoNowPlayingPublisherSpy()
        let (viewModel, engine, _) = makeViewModel(nowPlayingPublisher: publisher)
        await viewModel.load()
        engine.onEnded?()
        XCTAssertTrue(viewModel.shouldDismiss)
        XCTAssertFalse(publisher.isActive)
        await viewModel.stop()
    }

    func testPlaylistCardOffersTheNextSlotAtCreditsWithoutAutoplayOrStreamPrefetch() async throws {
        let movie = MediaItem(id: "repeat", title: "Movie", kind: .movie, parentTitle: "Library", runtime: 300)
        let provider = RecordingPlaybackProvider(
            request: .init(item: movie, streamURL: URL(string: "https://fixture.invalid/movie.mp4")!),
            playlistMembers: [movie, movie], segments: [.init(kind: .credits, start: 200, end: 260)]
        )
        let context = VideoPlaylistPlaybackContext(
            origin: .init(playlistID: "playlist", accountID: "account", index: 0, totalCount: 2,
                          item: movie.taggingSource("account")), provider: provider
        )
        let engine = SpyVideoEngine()
        let model = PlayerViewModel(
            provider: provider, itemID: movie.id,
            playbackSettings: .init(skipIntros: .off, autoPlayNextPlaylistItem: false),
            engineFactory: .init(makeNative: { _ in engine }), playlistContext: context
        )
        await model.load()
        let deadline = ContinuousClock.now + .seconds(3)
        while (model.controls.upNextCard.info == nil || model.controls.skipSegments.segments.isEmpty),
              ContinuousClock.now < deadline { await Task.yield() }
        let info = try XCTUnwrap(model.controls.upNextCard.info)
        XCTAssertEqual(info.playlistIndex, 1)
        XCTAssertEqual(info.item.sourceAccountID, "account")
        model.controls.duration = 300
        model.controls.currentSeconds = 199
        XCTAssertFalse(model.controls.upNextActive)
        model.controls.currentSeconds = 200
        XCTAssertTrue(model.controls.upNextActive)
        XCTAssertFalse(model.controls.skipButtonVisible)
        XCTAssertNil(model.pendingPlaylistSelection)
        let streamRequests = await provider.playbackInfoCallCount
        XCTAssertEqual(streamRequests, 1)

        model.selectUpNextCard()
        XCTAssertEqual(model.pendingPlaylistSelection?.index, 1)
        XCTAssertEqual(context.currentIndex, 0)
        XCTAssertTrue(model.restoreUpNextAfterCancelledChoice())
        XCTAssertNil(model.pendingPlaylistSelection)
        model.selectUpNextCard()
        engine.onEnded?()
        XCTAssertFalse(model.shouldDismiss)
        XCTAssertFalse(model.restoreUpNextAfterCancelledChoice())
        XCTAssertEqual(model.pendingPlaylistSelection?.index, 1)
        await model.stop()
    }

    func testPlaylistOrderOverridesEpisodeAutoplayAtNaturalEnd() async {
        let first = MediaItem(id: "first", title: "First", kind: .episode, seriesID: "series", seasonID: "season")
        let second = MediaItem(id: "second", title: "Second", kind: .movie)
        let request = PlaybackRequest(
            item: first, streamURL: URL(string: "https://example.test/first.m3u8")!
        )
        let provider = RecordingPlaybackProvider(request: request, playlistMembers: [first, second])
        let origin = VideoPlaylistPlaybackOrigin(
            playlistID: "playlist", accountID: "account", index: 0, totalCount: 2,
            item: first.taggingSource("account")
        )
        let context = VideoPlaylistPlaybackContext(origin: origin, provider: provider)
        let engine = SpyVideoEngine()
        let viewModel = PlayerViewModel(
            provider: provider, itemID: first.id, episodeItem: first,
            playbackSettings: .init(autoPlayNextEpisode: false, autoPlayNextPlaylistItem: true),
            engineFactory: EngineFactory(makeNative: { _ in engine }),
            neighborResolver: { (nil, MediaItem(id: "other", title: "Series successor", kind: .episode)) },
            playlistContext: context
        )
        await viewModel.load()
        let deadline = ContinuousClock.now + .seconds(3)
        while viewModel.controls.upNextCard.info == nil, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(viewModel.controls.upNextCard.info?.item.id, second.id)
        engine.onEnded?()
        for _ in 0..<100 where viewModel.pendingPlaylistSelection == nil {
            await Task.yield()
        }
        XCTAssertEqual(viewModel.pendingPlaylistSelection?.index, 1)
        XCTAssertEqual(viewModel.pendingPlaylistSelection?.item.id, second.id)
        XCTAssertEqual(viewModel.pendingPlaylistSelection?.item.sourceAccountID, "account")
        XCTAssertNil(viewModel.pendingNextEpisode)
        XCTAssertFalse(viewModel.shouldDismiss)
        await viewModel.stop()
    }

    func testExternalEpisodeDoesNotPrefetchOrAutoAdvance() async {
        let first = MediaItem(id: "first", title: "First", kind: .episode)
        let next = MediaItem(
            id: "external", title: "External", kind: .episode,
            versions: [.init(id: "next.strmlnk", container: "strmlnk")]
        )
        let request = PlaybackRequest(
            item: first, streamURL: URL(string: "https://example.test/first.m3u8")!
        )
        let provider = RecordingPlaybackProvider(request: request)
        let engine = SpyVideoEngine()
        let resolved = expectation(description: "Neighbors resolved")
        let viewModel = PlayerViewModel(
            provider: provider, itemID: first.id, episodeItem: first,
            playbackSettings: .init(autoPlayNextEpisode: true),
            engineFactory: EngineFactory(makeNative: { _ in engine }),
            neighborResolver: {
                resolved.fulfill()
                return (next, next)
            }
        )
        await viewModel.load()
        await fulfillment(of: [resolved], timeout: 2)
        XCTAssertNil(viewModel.previousEpisode)
        XCTAssertNil(viewModel.nextEpisode)
        XCTAssertFalse(viewModel.controls.infoCard.hasNextEpisode)
        engine.onEnded?()
        XCTAssertTrue(viewModel.shouldDismiss)
        XCTAssertNil(viewModel.pendingNextEpisode)
        await viewModel.stop()
    }

    func testPlaylistAutoplayOffDoesNotFallThroughToEpisodeAutoplay() async {
        let first = MediaItem(id: "first", title: "First", kind: .episode, seriesID: "series", seasonID: "season")
        let next = MediaItem(id: "second", title: "Second", kind: .episode)
        let request = PlaybackRequest(
            item: first, streamURL: URL(string: "https://example.test/first.m3u8")!
        )
        let provider = RecordingPlaybackProvider(request: request, playlistMembers: [first, next])
        let context = VideoPlaylistPlaybackContext(
            origin: .init(playlistID: "playlist", accountID: "account", index: 0, totalCount: 2,
                          item: first.taggingSource("account")),
            provider: provider
        )
        let engine = SpyVideoEngine()
        let viewModel = PlayerViewModel(
            provider: provider, itemID: first.id, episodeItem: first,
            playbackSettings: .init(autoPlayNextEpisode: true, autoPlayNextPlaylistItem: false),
            engineFactory: EngineFactory(makeNative: { _ in engine }),
            neighborResolver: { (nil, next) },
            playlistContext: context
        )
        await viewModel.load()
        engine.onEnded?()
        XCTAssertTrue(viewModel.shouldDismiss)
        XCTAssertNil(viewModel.pendingNextEpisode)
        XCTAssertNil(viewModel.pendingPlaylistSelection)
        await viewModel.stop()
    }

    func testPlaylistContextPagesByIndexSoRepeatedMembersKeepTheirPositions() async throws {
        let repeated = MediaItem(id: "repeat", title: "Repeated", kind: .movie)
        let entries = (0..<50).map { index in
            index == 24 || index == 25
                ? repeated
                : MediaItem(id: "\(index)", title: "Movie \(index)", kind: .movie)
        }
        let provider = RecordingPlaybackProvider(
            request: PlaybackRequest(
                item: repeated, streamURL: URL(string: "https://example.test/repeat.m3u8")!
            ),
            playlistMembers: entries
        )
        let context = VideoPlaylistPlaybackContext(
            origin: .init(
                playlistID: "playlist", accountID: "account", index: 0,
                totalCount: entries.count, item: entries[0].taggingSource("account")
            ),
            provider: provider
        )
        let seeded = try await context.item(at: 0)
        let initialRequests = await provider.playlistMemberRequests
        let firstRepeat = try await context.item(at: 24)
        let secondRepeat = try await context.item(at: 25)
        let pageRequests = await provider.playlistMemberRequests
        XCTAssertEqual(seeded?.id, "0")
        XCTAssertEqual(initialRequests, 0)
        XCTAssertEqual(firstRepeat?.id, "repeat")
        XCTAssertEqual(secondRepeat?.id, "repeat")
        XCTAssertEqual(pageRequests, 1)
        XCTAssertEqual(context.items[24]?.sourceAccountID, "account")
        context.advance(to: 25)
        XCTAssertEqual(context.currentIndex, 25)
        let last = try await context.item(at: 49)
        let finalRequests = await provider.playlistMemberRequests
        XCTAssertEqual(last?.id, "49")
        XCTAssertEqual(finalRequests, 2)
    }

    func testPlaylistContextFillsShortServerPagesWithoutReordering() async throws {
        let entries = (0..<28).map {
            MediaItem(id: "\($0)", title: "Movie \($0)", kind: .movie)
        }
        let provider = RecordingPlaybackProvider(
            request: PlaybackRequest(
                item: entries[0], streamURL: URL(string: "https://example.test/movie.m3u8")!
            ),
            playlistMembers: entries,
            playlistPageLimit: 7
        )
        let context = VideoPlaylistPlaybackContext(
            origin: .init(
                playlistID: "playlist", accountID: "account", index: 0,
                totalCount: entries.count, item: entries[0].taggingSource("account")
            ),
            provider: provider
        )
        let nearEnd = try await context.item(at: 23)
        let last = try await context.item(at: 27)
        let requests = await provider.playlistMemberRequests
        XCTAssertEqual(nearEnd?.id, "23")
        XCTAssertEqual(last?.id, "27")
        XCTAssertEqual(requests, 5)
        XCTAssertEqual(context.items[27]?.sourceAccountID, "account")
    }

    func testEpisodeBrowserUsesThePlayingServersHierarchyInsteadOfRetargetedParents() async {
        for staleParentExists in [false, true] {
            let playing = MediaItem(
                id: "plex-episode", title: "Playing", kind: .episode,
                seriesID: "plex-series", seasonID: "plex-season"
            )
            var opened = playing.taggingSource("plex-account")
            opened.seriesID = "old-series"
            opened.seasonID = "old-season"
            let season = MediaItem(id: "plex-season", title: "Season", kind: .season)
            let provider = RecordingPlaybackProvider(
                request: PlaybackRequest(
                    item: playing, streamURL: URL(string: "https://example.test/episode.m3u8")!
                ),
                kind: .plex,
                childrenByParent: [
                    "plex-series": [season], "plex-season": [playing],
                    "old-series": [MediaItem(id: "unrelated", title: "Wrong show", kind: .episode)]
                ]
            )
            if !staleParentExists { await provider.setChildError(AppError.notFound, for: "old-series") }
            let browser = PlayerEpisodeBrowser(item: opened, provider: provider)
            await browser.loadIfNeeded()
            await browser.loadIfNeeded()
            XCTAssertNil(browser.loadError)
            XCTAssertEqual(browser.episodes.map(\.item.id), [playing.id])
            XCTAssertEqual(browser.initialEntryID?.seasonID, "plex-season")
            XCTAssertEqual(browser.episodes.first?.item.sourceAccountID, "plex-account")
            let children = await provider.requestedChildIDs()
            let metadataRequests = await provider.itemCallCount
            XCTAssertEqual(children, ["plex-series", "plex-season"])
            XCTAssertEqual(metadataRequests, 1)
        }
    }

    func testEpisodeBrowserDoesNotBrowseMetadataForADifferentEpisode() async {
        let opened = MediaItem(id: "playing", title: "Playing", kind: .episode, seriesID: "series")
        let unrelated = MediaItem(id: "different", title: "Wrong episode", kind: .episode, seriesID: "other")
        let provider = RecordingPlaybackProvider(request: PlaybackRequest(
            item: unrelated, streamURL: URL(string: "https://example.test/episode.m3u8")!
        ))
        let browser = PlayerEpisodeBrowser(item: opened, provider: provider)
        await browser.loadIfNeeded()
        XCTAssertEqual(browser.loadError, .invalidResponse)
        XCTAssertFalse(browser.hasLoaded)
        let children = await provider.requestedChildIDs()
        XCTAssertTrue(children.isEmpty)
    }

    func testEpisodeBrowserResolvesMissingOpeningParentsAndRetriesMetadataFailures() async throws {
        let playing = MediaItem(id: "episode", title: "Playing", kind: .episode, seriesID: "series")
        var opened = playing
        opened.seriesID = nil
        let provider = RecordingPlaybackProvider(
            request: PlaybackRequest(
                item: playing, streamURL: URL(string: "https://example.test/episode.m3u8")!
            ),
            childrenByParent: ["series": [playing]]
        )
        let player = PlayerViewModel(provider: provider, itemID: opened.id, episodeItem: opened)
        let browser = try XCTUnwrap(player.episodeBrowser)
        for error: any Error in [CancellationError(), AppError.cancelled, URLError(.cancelled)] {
            await provider.setItemError(error)
            await browser.loadIfNeeded()
            XCTAssertEqual(browser.loadError, .cancelled, "Provider cancellation on an active panel must offer Retry.")
            XCTAssertFalse(browser.isLoading)
            XCTAssertFalse(browser.hasLoaded)
        }
        await provider.setItemError(AppError.serverUnreachable)
        await browser.loadIfNeeded()
        XCTAssertEqual(browser.loadError, .serverUnreachable)
        XCTAssertFalse(browser.hasLoaded)
        await provider.setItemError(nil)
        await browser.loadIfNeeded()
        XCTAssertNil(browser.loadError)
        XCTAssertEqual(browser.episodes.map(\.item.id), [playing.id])
        await player.stop()
    }

    func testEpisodeBrowserShowsLooseEpisodesAndAvoidsRepeatedDiscovery() async {
        let episode = MediaItem(
            id: "loose", title: "Special", kind: .episode,
            seriesID: "series", seasonID: nil
        ).taggingSource("account")
        var future = MediaItem(id: "future", title: "Upcoming", kind: .episode)
        future.scheduledAirDate = .distantFuture
        let provider = RecordingPlaybackProvider(
            request: PlaybackRequest(
                item: episode, streamURL: URL(string: "https://example.test/special.m3u8")!
            ),
            childrenByParent: ["series": [episode, future]]
        )
        let browser = PlayerEpisodeBrowser(item: episode, provider: provider)
        await browser.loadIfNeeded()
        await browser.loadIfNeeded()
        XCTAssertTrue(browser.seasons.isEmpty)
        XCTAssertEqual(browser.episodes.map(\.item.id), ["loose"])
        XCTAssertEqual(browser.episodes.first?.item.sourceAccountID, "account")
        let requests = await provider.childRequests
        XCTAssertEqual(requests, 1)
    }

    func testReopenedEpisodePanelCompletesAfterItsCancelledLoadDrains() async throws {
        let playing = MediaItem(
            id: "playing", title: "Playing", kind: .episode, seriesID: "series"
        )
        let provider = RecordingPlaybackProvider(
            request: PlaybackRequest(
                item: playing, streamURL: URL(string: "https://example.test/episode.m3u8")!
            ),
            childrenByParent: ["series": [playing]]
        )
        let browser = PlayerEpisodeBrowser(item: playing, provider: provider)
        let gate = PreCommitYieldGate()
        await provider.setChildGate(gate, for: "series")
        let firstOpening = Task { await browser.loadIfNeeded() }
        await waitForGate(gate, entries: 1)
        firstOpening.cancel()
        var reopenedFinished = false
        let reopened = Task {
            await browser.loadIfNeeded()
            reopenedFinished = true
        }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(reopenedFinished, "The reopened panel must await or replace the old request, not skip loading.")
        await provider.setChildGate(nil, for: "series")
        gate.releaseNext()
        await firstOpening.value
        await reopened.value
        XCTAssertTrue(browser.hasLoaded)
        XCTAssertFalse(browser.isLoading)
        XCTAssertNil(browser.loadError)
        XCTAssertEqual(browser.episodes.map(\.item.id), [playing.id])
        let requests = await provider.requestedChildIDs()
        XCTAssertEqual(requests, ["series", "series"], "Only the cancelled request is retried.")
    }

    func testConcurrentEpisodeOpeningsJoinTheSameUncancelledLoad() async {
        let playing = MediaItem(id: "playing", title: "Playing", kind: .episode, seriesID: "series")
        let provider = RecordingPlaybackProvider(
            request: PlaybackRequest(item: playing, streamURL: URL(string: "https://example.test/episode.m3u8")!),
            childrenByParent: ["series": [playing]]
        )
        let browser = PlayerEpisodeBrowser(item: playing, provider: provider)
        let gate = PreCommitYieldGate()
        await provider.setChildGate(gate, for: "series")
        let first = Task { await browser.loadIfNeeded() }
        await waitForGate(gate, entries: 1)
        let second = Task { await browser.loadIfNeeded() }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(gate.entryCount, 1)
        gate.releaseNext()
        await first.value
        await second.value
        XCTAssertTrue(browser.hasLoaded)
        let requests = await provider.requestedChildIDs()
        XCTAssertEqual(requests, ["series"])
    }

    func testStoppingPlayerCancelsEpisodeLoadAndPreventsLatePublication() async throws {
        let playing = MediaItem(id: "playing", title: "Playing", kind: .episode, seriesID: "series")
        let provider = RecordingPlaybackProvider(
            request: PlaybackRequest(item: playing, streamURL: URL(string: "https://example.test/episode.m3u8")!),
            childrenByParent: ["series": [playing]]
        )
        let player = PlayerViewModel(provider: provider, itemID: playing.id, episodeItem: playing)
        let browser = try XCTUnwrap(player.episodeBrowser)
        let gate = PreCommitYieldGate()
        await provider.setChildGate(gate, for: "series")
        let opening = Task { await browser.loadIfNeeded() }
        await waitForGate(gate, entries: 1)
        await player.stop()
        gate.releaseNext()
        await opening.value
        await browser.loadIfNeeded()
        XCTAssertFalse(browser.hasLoaded)
        XCTAssertFalse(browser.isLoading)
        XCTAssertNil(browser.loadError)
        XCTAssertTrue(browser.episodes.isEmpty)
        let requests = await provider.requestedChildIDs()
        XCTAssertEqual(requests, ["series"])
    }

    func testReopenedEpisodeEdgesResumeCancelledLoadsWithoutAnotherScroll() async {
        let playing = MediaItem(
            id: "middle", title: "Playing", kind: .episode, seriesID: "series", seasonID: "season-2"
        )
        let seasons = (1...3).map { MediaItem(id: "season-\($0)", title: "Season", kind: .season) }
        let provider = RecordingPlaybackProvider(
            request: PlaybackRequest(item: playing, streamURL: URL(string: "https://example.test/episode.m3u8")!),
            childrenByParent: [
                "series": seasons, "season-1": [MediaItem(id: "earlier", title: "Earlier", kind: .episode)],
                "season-2": [playing], "season-3": [MediaItem(id: "later", title: "Later", kind: .episode)]
            ]
        )
        let browser = PlayerEpisodeBrowser(item: playing, provider: provider)
        await browser.loadIfNeeded()
        let previous = PreCommitYieldGate()
        let next = PreCommitYieldGate()
        await provider.setChildGate(previous, for: "season-1")
        await provider.setChildGate(next, for: "season-3")
        let oldPrevious = Task { await browser.loadPrevious() }
        let oldNext = Task { await browser.loadNext() }
        await waitForGate(previous, entries: 1)
        await waitForGate(next, entries: 1)
        oldPrevious.cancel()
        oldNext.cancel()
        let newPrevious = Task { await browser.loadPrevious() }
        let newNext = Task { await browser.loadNext() }
        for _ in 0..<20 { await Task.yield() }
        await provider.setChildGate(nil, for: "season-1")
        await provider.setChildGate(nil, for: "season-3")
        previous.releaseNext()
        next.releaseNext()
        await oldPrevious.value
        await oldNext.value
        await newPrevious.value
        await newNext.value
        XCTAssertEqual(browser.episodes.map(\.item.id), ["earlier", "middle", "later"])
        XCTAssertNil(browser.previousLoadError)
        XCTAssertNil(browser.nextLoadError)
    }

    func testOneSeasonBrowserShowsEpisodesWithoutLoadingOtherSeasons() async {
        let season = MediaItem(
            id: "only-season", title: "Book One: A Very Long Season Name",
            kind: .season, seasonNumber: 1
        )
        let episode = MediaItem(
            id: "first", title: "Opening", kind: .episode,
            episodeNumber: 1, seriesID: "series", seasonID: season.id
        )
        let provider = RecordingPlaybackProvider(
            request: PlaybackRequest(
                item: episode, streamURL: URL(string: "https://example.test/episode.m3u8")!
            ),
            childrenByParent: ["series": [season], season.id: [episode]]
        )
        let browser = PlayerEpisodeBrowser(item: episode, provider: provider)
        await browser.loadIfNeeded()
        await browser.loadPrevious()
        await browser.loadNext()
        XCTAssertEqual(browser.episodes.map(\.badge), ["S1 · E1"])
        XCTAssertNil(browser.previousSeasonIndex)
        XCTAssertNil(browser.nextSeasonIndex)
        let requests = await provider.requestedChildIDs()
        XCTAssertEqual(requests, ["series", "only-season"])
    }

    func testLoadingEarlierSeasonKeepsRenderedEpisodeValuesAndFocusStable() async {
        let seasonOne = MediaItem(id: "season-one", title: "Season 1", kind: .season)
        let seasonTwo = MediaItem(id: "season-two", title: "Season 2", kind: .season)
        let episode = MediaItem(
            id: "two-1", title: "First", kind: .episode,
            seriesID: "series", seasonID: seasonTwo.id
        )
        let provider = RecordingPlaybackProvider(
            request: PlaybackRequest(
                item: episode, streamURL: URL(string: "https://example.test/episode.m3u8")!
            ),
            childrenByParent: [
                "series": [seasonOne, seasonTwo],
                seasonOne.id: [MediaItem(id: "one-1", title: "Pilot", kind: .episode)],
                seasonTwo.id: (1...3).map {
                    MediaItem(id: "two-\($0)", title: "Episode \($0)", kind: .episode)
                }
            ]
        )
        let browser = PlayerEpisodeBrowser(item: episode, provider: provider)
        await browser.loadIfNeeded()
        let visibleEntries = browser.episodes
        let initialID = browser.initialEntryID
        XCTAssertEqual(visibleEntries.map(\.item.id), ["two-1", "two-2", "two-3"])

        await browser.loadPrevious()
        XCTAssertEqual(browser.episodes.map(\.item.id), ["one-1", "two-1", "two-2", "two-3"])
        XCTAssertEqual(visibleEntries[2].item.id, "two-3",
                       "An in-flight SwiftUI row must keep captured values after prepending")
        XCTAssertEqual(browser.initialEntryID, initialID)
        XCTAssertEqual(browser.previousSeasonIndex, nil)
        XCTAssertEqual(browser.nextSeasonIndex, nil)
    }

    func testLongRunningShowLoadsOnlyAdjacentSeasonsAndKeepsNumberedCardsDistinct() async {
        let seasons = (1...30).map { (number: Int) in
            MediaItem(
                id: "season-\(number)", title: "Book \(number): A Very Long Season Name",
                kind: .season, seasonNumber: number
            )
        }
        let playing = MediaItem(
            id: "shared-episode", title: "Chapter", kind: .episode,
            episodeNumber: 1, seriesID: "series", seasonID: seasons[14].id
        )
        var children: [String: [MediaItem]] = ["series": seasons]
        for season in seasons {
            children[season.id] = [
                MediaItem(
                    id: "shared-episode", title: "Chapter", kind: .episode,
                    episodeNumber: 1, seriesID: "series", seasonID: season.id
                )
            ]
        }
        let provider = RecordingPlaybackProvider(
            request: PlaybackRequest(
                item: playing, streamURL: URL(string: "https://example.test/episode.m3u8")!
            ),
            childrenByParent: children
        )
        let browser = PlayerEpisodeBrowser(item: playing, provider: provider)
        await browser.loadIfNeeded()
        XCTAssertEqual(browser.episodes.map(\.badge), ["S15 · E1"])
        let initialRequests = await provider.requestedChildIDs()
        XCTAssertEqual(initialRequests, ["series", "season-15"])

        let initialID = browser.initialEntryID
        await browser.loadPrevious()
        await browser.loadNext()
        XCTAssertEqual(browser.episodes.map(\.badge), ["S14 · E1", "S15 · E1", "S16 · E1"])
        XCTAssertEqual(Set(browser.episodes.map(\.id)).count, 3)
        XCTAssertEqual(browser.initialEntryID, initialID)
        let requests = await provider.requestedChildIDs()
        XCTAssertEqual(
            requests,
            ["series", "season-15", "season-14", "season-16"]
        )

        for _ in 17...30 { await browser.loadNext() }
        for _ in 1...13 { await browser.loadPrevious() }
        XCTAssertEqual(browser.episodes.map(\.badge),
                       (1...30).map { "S\($0) · E1" })
        XCTAssertNil(browser.previousSeasonIndex)
        XCTAssertNil(browser.nextSeasonIndex)
        let allRequests = await provider.requestedChildIDs()
        XCTAssertEqual(allRequests.count, 31)
    }

    func testEpisodeBrowserSkipsEmptySeasonsAndRetriesFailedNeighbor() async {
        let seasons = (1...4).map {
            MediaItem(id: "season-\($0)", title: "Season \($0)", kind: .season)
        }
        let episode = MediaItem(
            id: "first", title: "First", kind: .episode,
            seriesID: "series", seasonID: seasons[0].id
        )
        let provider = RecordingPlaybackProvider(
            request: PlaybackRequest(
                item: episode, streamURL: URL(string: "https://example.test/episode.m3u8")!
            ),
            childrenByParent: [
                "series": seasons,
                seasons[1].id: [episode],
                seasons[3].id: [MediaItem(id: "last", title: "Last", kind: .episode)]
            ]
        )
        let browser = PlayerEpisodeBrowser(item: episode, provider: provider)
        await browser.loadIfNeeded()
        XCTAssertEqual(browser.episodes.map(\.item.id), ["first"])
        XCTAssertEqual(browser.nextSeasonIndex, 2)

        await provider.setChildError(AppError.serverUnreachable, for: seasons[2].id)
        await browser.loadNext()
        XCTAssertEqual(browser.nextLoadError, .serverUnreachable)
        XCTAssertEqual(browser.nextSeasonIndex, 2)
        await provider.setChildError(nil, for: seasons[2].id)
        await browser.retryNext()
        XCTAssertNil(browser.nextLoadError)
        XCTAssertEqual(browser.episodes.map(\.item.id), ["first", "last"])
        XCTAssertNil(browser.nextSeasonIndex)
        let requests = await provider.requestedChildIDs()
        XCTAssertEqual(
            requests,
            ["series", "season-1", "season-2", "season-3", "season-3", "season-4"]
        )
    }

    func testProviderCancellationOnAnActiveEpisodePanelOffersRetry() async {
        let seasons = (1...3).map {
            MediaItem(id: "season-\($0)", title: "Season", kind: .season)
        }
        let playing = MediaItem(
            id: "middle", title: "Middle", kind: .episode,
            seriesID: "series", seasonID: seasons[1].id
        )
        let cancellations: [any Error] = [
            CancellationError(), AppError.cancelled, URLError(.cancelled)
        ]
        for cancellation in cancellations {
            let provider = RecordingPlaybackProvider(
                request: PlaybackRequest(
                    item: playing, streamURL: URL(string: "https://example.test/episode.m3u8")!
                ),
                childrenByParent: [
                    "series": seasons,
                    seasons[0].id: [MediaItem(id: "earlier", title: "Earlier", kind: .episode)],
                    seasons[1].id: [playing],
                    seasons[2].id: [MediaItem(id: "later", title: "Later", kind: .episode)]
                ]
            )
            let browser = PlayerEpisodeBrowser(item: playing, provider: provider)
            XCTAssertFalse(browser.hasLoaded)
            await provider.setChildError(cancellation, for: "series")
            await browser.loadIfNeeded()
            XCTAssertEqual(browser.loadError, .cancelled)
            XCTAssertFalse(browser.isLoading)
            XCTAssertFalse(browser.hasLoaded)
            await provider.setChildError(nil, for: "series")
            await browser.loadIfNeeded()
            XCTAssertTrue(browser.hasLoaded)
            XCTAssertEqual(browser.episodes.map(\.item.id), ["middle"])

            await provider.setChildError(cancellation, for: seasons[0].id)
            await provider.setChildError(cancellation, for: seasons[2].id)
            await browser.loadPrevious()
            await browser.loadNext()
            XCTAssertEqual(browser.previousLoadError, .cancelled)
            XCTAssertEqual(browser.nextLoadError, .cancelled)
            XCTAssertFalse(browser.isLoadingPrevious)
            XCTAssertFalse(browser.isLoadingNext)
            XCTAssertEqual(browser.previousSeasonIndex, 0)
            XCTAssertEqual(browser.nextSeasonIndex, 2)
            XCTAssertEqual(browser.episodes.map(\.item.id), ["middle"])

            await provider.setChildError(nil, for: seasons[0].id)
            await provider.setChildError(nil, for: seasons[2].id)
            await browser.retryPrevious()
            await browser.retryNext()
            XCTAssertEqual(browser.episodes.map(\.item.id), ["earlier", "middle", "later"])
        }
    }

    func testCancelledEdgeTaskPreservesProgressPastEmptySeasonsAndCanResume() async {
        let seasons = (1...5).map {
            MediaItem(id: "season-\($0)", title: "Season", kind: .season)
        }
        let playing = MediaItem(
            id: "middle", title: "Middle", kind: .episode,
            seriesID: "series", seasonID: seasons[2].id
        )
        let provider = RecordingPlaybackProvider(
            request: PlaybackRequest(
                item: playing, streamURL: URL(string: "https://example.test/episode.m3u8")!
            ),
            childrenByParent: [
                "series": seasons,
                seasons[0].id: [MediaItem(id: "earlier", title: "Earlier", kind: .episode)],
                seasons[2].id: [playing],
                seasons[4].id: [MediaItem(id: "later", title: "Later", kind: .episode)]
            ]
        )
        let browser = PlayerEpisodeBrowser(item: playing, provider: provider)
        await browser.loadIfNeeded()
        let previous = PreCommitYieldGate()
        let next = PreCommitYieldGate()
        await provider.setChildGate(previous, for: seasons[0].id)
        await provider.setChildGate(next, for: seasons[4].id)
        let previousTask = Task { await browser.loadPrevious() }
        let nextTask = Task { await browser.loadNext() }
        await waitForGate(previous, entries: 1)
        await waitForGate(next, entries: 1)
        XCTAssertEqual(browser.previousSeasonIndex, 0)
        XCTAssertEqual(browser.nextSeasonIndex, 4)
        previousTask.cancel()
        nextTask.cancel()
        previous.releaseNext()
        next.releaseNext()
        await previousTask.value
        await nextTask.value
        XCTAssertNil(browser.previousLoadError)
        XCTAssertNil(browser.nextLoadError)
        XCTAssertFalse(browser.isLoadingPrevious)
        XCTAssertFalse(browser.isLoadingNext)
        XCTAssertEqual(browser.episodes.map(\.item.id), ["middle"])
        XCTAssertEqual(browser.previousSeasonIndex, 0)
        XCTAssertEqual(browser.nextSeasonIndex, 4)

        await provider.setChildGate(nil, for: seasons[0].id)
        await provider.setChildGate(nil, for: seasons[4].id)
        await browser.loadPrevious()
        await browser.loadNext()
        XCTAssertEqual(browser.episodes.map(\.item.id), ["earlier", "middle", "later"])
        let requests = await provider.requestedChildIDs()
        XCTAssertEqual(requests.filter { $0 == seasons[1].id }.count, 1)
        XCTAssertEqual(requests.filter { $0 == seasons[3].id }.count, 1)
    }

    func testPlaylistPageFailureCanRetryWithoutLosingSeededSelection() async throws {
        let first = MediaItem(id: "first", title: "First", kind: .movie)
        let second = MediaItem(id: "second", title: "Second", kind: .movie)
        let provider = RecordingPlaybackProvider(
            request: PlaybackRequest(
                item: first, streamURL: URL(string: "https://example.test/first.m3u8")!
            ),
            playlistMembers: [first, second]
        )
        let context = VideoPlaylistPlaybackContext(
            origin: .init(
                playlistID: "playlist", accountID: "account", index: 0,
                totalCount: 2, item: first.taggingSource("account")
            ),
            provider: provider
        )
        await provider.setPlaylistMemberError(.serverUnreachable)
        do {
            _ = try await context.item(at: 1)
            XCTFail("A failed page must not look like the end of the playlist")
        } catch {
            XCTAssertEqual(error as? AppError, .serverUnreachable)
        }
        XCTAssertEqual(context.loadError, .serverUnreachable)
        XCTAssertEqual(context.items[0]?.id, "first")
        await provider.setPlaylistMemberError(nil)
        context.retry()
        let recovered = try await context.item(at: 1)
        let requestCount = await provider.playlistMemberRequests
        XCTAssertEqual(recovered?.id, second.id)
        XCTAssertNil(context.loadError)
        XCTAssertEqual(requestCount, 2)
    }

    func testPlaylistAutoplayFailureDismissesEndedPlayerInsteadOfFreezing() async {
        let first = MediaItem(id: "first", title: "First", kind: .movie)
        let request = PlaybackRequest(
            item: first, streamURL: URL(string: "https://example.test/first.m3u8")!
        )
        let provider = RecordingPlaybackProvider(request: request)
        await provider.setPlaylistMemberError(.serverUnreachable)
        let context = VideoPlaylistPlaybackContext(
            origin: .init(
                playlistID: "playlist", accountID: "account", index: 0,
                totalCount: 2, item: first.taggingSource("account")
            ),
            provider: provider
        )
        let engine = SpyVideoEngine()
        let viewModel = PlayerViewModel(
            provider: provider, itemID: first.id,
            playbackSettings: .init(autoPlayNextPlaylistItem: true),
            engineFactory: EngineFactory(makeNative: { _ in engine }),
            playlistContext: context
        )
        await viewModel.load()
        engine.onEnded?()
        for _ in 0..<100 where !viewModel.shouldDismiss {
            await Task.yield()
        }
        XCTAssertTrue(viewModel.shouldDismiss)
        XCTAssertEqual(context.loadError, .serverUnreachable)
        XCTAssertNil(viewModel.pendingNextEpisode)
        await viewModel.stop()
    }

    func testLegacyAudioSettingsPreserveTrackPreferencesAcrossHandoff() async throws {
        for enabled in [false, true] {
            let settings = try JSONDecoder().decode(
                PlaybackSettings.self, from: Data("""
                {"trueHDAtmosEnabled":\(enabled),"dolbyVisionFELEnabled":\(enabled)}
                """.utf8)
            )
            let (viewModel, engine, _) = makeViewModel(
                playbackSettings: settings
            )
            await viewModel.load()
            var handoff = try XCTUnwrap(engine.lastLoadedRequest)
            handoff.preferredAudioLanguages = ["ja"]
            handoff.preferredAudioTrackID = 3
            await viewModel.handoffPlayResolved(handoff, engineKind: .native, startPosition: 10)
            XCTAssertEqual(engine.loadCount, 2)
            XCTAssertEqual(engine.lastLoadedRequest?.preferredAudioLanguages, ["ja"])
            XCTAssertEqual(engine.lastLoadedRequest?.preferredAudioTrackID, 3)
            await viewModel.stop()
        }
    }

    func testBackgroundAudioPreferenceReachesEngineAndPreservesPlatformDefault() async {
        let publisher = VideoNowPlayingPublisherSpy()
        let (viewModel, engine, _) = makeViewModel(
            playbackSettings: .init(backgroundAudio: true), nowPlayingPublisher: publisher
        )
        await viewModel.load()
        XCTAssertTrue(engine.backgroundAudioEnabled)
        viewModel.didEnterBackground()
        #if os(iOS)
        XCTAssertFalse(engine.isPaused)
        XCTAssertTrue(publisher.transport.canPlay)
        #else
        XCTAssertTrue(engine.isPaused, "tvOS never opts into audio-only background video")
        XCTAssertFalse(publisher.transport.canPlay)
        #endif
        await viewModel.stop()
    }

    func testDefaultBackgroundPauseCannotBeUndoneBySystemPlay() async {
        let publisher = VideoNowPlayingPublisherSpy()
        let (viewModel, engine, _) = makeViewModel(nowPlayingPublisher: publisher)
        await viewModel.load()
        XCTAssertFalse(engine.backgroundAudioEnabled)
        viewModel.didEnterBackground()
        publisher.command?(.play)
        XCTAssertTrue(engine.isPaused)
        XCTAssertFalse(publisher.transport.canPlay)
        await viewModel.resumeAfterBackground()
        publisher.command?(.play)
        XCTAssertFalse(engine.isPaused)
        await viewModel.stop()
    }

    func testViewerResumeSeeksBeforePlayingAndHonorsTheSelectedInterval() async throws {
        let (model, engine, _) = makeViewModel(playbackSettings: .init(resumeRewindInterval: .ten))
        engine.duration = 120
        await model.load()
        engine.currentTime = 47
        model.togglePlayPause()
        model.togglePlayPause()
        XCTAssertEqual(model.controls.pendingSeekTarget, 37)
        XCTAssertTrue(engine.isPaused)
        let deadline = ContinuousClock.now + .seconds(2)
        while engine.isPaused, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(engine.isPaused)
        XCTAssertEqual(engine.currentTime, 37)
        await model.stop()
    }

    func testSystemResumeClampsToStartAndAnotherPauseWins() async {
        let publisher = VideoNowPlayingPublisherSpy()
        let (model, engine, _) = makeViewModel(nowPlayingPublisher: publisher)
        engine.duration = 120
        await model.load()
        engine.currentTime = 3
        publisher.command?(.pause)
        publisher.command?(.play)
        XCTAssertEqual(model.controls.pendingSeekTarget, 0)
        model.togglePlayPause()
        let deadline = ContinuousClock.now + .seconds(2)
        while model.controls.isSeeking, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertFalse(model.controls.isSeeking)
        XCTAssertTrue(engine.isPaused)
        XCTAssertEqual(engine.currentTime, 0)
        await model.stop()
    }

    func testResumeRespectsOffScrubAutomaticPauseAndExplicitSeek() async {
        for interval in [ResumeRewindInterval.off, .five] {
            let (model, engine, _) = makeViewModel(playbackSettings: .init(resumeRewindInterval: interval))
            engine.duration = 120
            await model.load()
            engine.currentTime = 47
            model.controls.isScrubbing = interval != .off
            model.togglePlayPause()
            model.togglePlayPause()
            model.controls.isScrubbing = false
            XCTAssertNil(model.controls.pendingSeekTarget)
            model.setPaused(true)
            model.togglePlayPause()
            XCTAssertNil(model.controls.pendingSeekTarget)
            model.togglePlayPause()
            await model.seek(to: 80)
            model.togglePlayPause()
            XCTAssertEqual(model.controls.pendingSeekTarget, 80)
            XCTAssertFalse(engine.isPaused)
            await model.stop()
        }
    }

    func testSystemPlayPauseRevealsTransportWithTheIntentAlreadyApplied() async {
        // tvOS delivers remote presses through Now Playing. The transport countdown reads
        // intent synchronously, before the next engine poll.
        let publisher = VideoNowPlayingPublisherSpy()
        let (viewModel, engine, _) = makeViewModel(nowPlayingPublisher: publisher)
        await viewModel.load()
        let controls = viewModel.controls
        var pausedAtReveal: [Bool] = []
        controls.remotePlayPause.onSystemCommand = { [unowned controls] in
            pausedAtReveal.append(controls.isPaused && controls.intendsPause)
        }
        publisher.command?(.togglePlayPause)
        XCTAssertTrue(engine.isPaused)
        publisher.command?(.play)
        XCTAssertFalse(engine.isPaused)
        XCTAssertEqual(pausedAtReveal, [true, false], "Each command reveals once, after it is applied")
        await viewModel.stop()
    }

    func testSystemCommandEchoingARemotePressDoesNotToggleBack() async {
        let publisher = VideoNowPlayingPublisherSpy()
        let (viewModel, engine, _) = makeViewModel(nowPlayingPublisher: publisher)
        await viewModel.load()
        var reveals = 0
        viewModel.controls.remotePlayPause.onSystemCommand = { reveals += 1 }
        XCTAssertTrue(viewModel.controls.remotePlayPause.admit(.press))
        viewModel.togglePlayPause()
        XCTAssertTrue(engine.isPaused)
        publisher.command?(.togglePlayPause)
        XCTAssertTrue(engine.isPaused, "One press must not pause and then resume")
        XCTAssertEqual(reveals, 0, "The press already revealed the transport")
        await viewModel.stop()
    }

    func testLosingNowPlayingPausesWithoutCountingAsRemoteInput() async {
        let publisher = VideoNowPlayingPublisherSpy()
        let (viewModel, engine, _) = makeViewModel(nowPlayingPublisher: publisher)
        await viewModel.load()
        var reveals = 0
        viewModel.controls.remotePlayPause.onSystemCommand = { reveals += 1 }
        publisher.resign()
        XCTAssertTrue(engine.isPaused)
        XCTAssertEqual(reveals, 0)
        XCTAssertTrue(viewModel.controls.remotePlayPause.admit(.press),
                      "A press right after losing Now Playing is the viewer's, not an echo")
        await viewModel.stop()
    }

    func testSystemCommandAfterStopDoesNotRevealTheTransport() async {
        let publisher = VideoNowPlayingPublisherSpy()
        let (viewModel, _, _) = makeViewModel(nowPlayingPublisher: publisher)
        await viewModel.load()
        var reveals = 0
        viewModel.controls.remotePlayPause.onSystemCommand = { reveals += 1 }
        await viewModel.stop()
        viewModel.nowPlayingSetPaused(true)
        XCTAssertEqual(reveals, 0)
    }

    #if os(iOS)
    func testSystemResumeRebuildsThePausedBackgroundPipelineWhenEnabled() async {
        let publisher = VideoNowPlayingPublisherSpy()
        let (viewModel, engine, _) = makeViewModel(
            playbackSettings: .init(backgroundAudio: true), nowPlayingPublisher: publisher
        )
        await viewModel.load()
        viewModel.didEnterBackground()
        publisher.command?(.pause)
        XCTAssertTrue(engine.isPaused)
        XCTAssertFalse(publisher.transport.canSeek, "A torn-down pipeline cannot accept a seek")
        publisher.command?(.play)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(engine.reloadAfterForegroundCount, 1)
        XCTAssertFalse(engine.isPaused)
        await viewModel.stop()
    }
    #endif

    func testCommittedNextEpisodeHandoffCompletesLongFinalCreditsButAnOrdinaryExitDoesNot() async throws {
        let first = MediaItem(id: "first", title: "First", kind: .episode, runtime: 900.75)
        let next = MediaItem(id: "next", title: "Next", kind: .episode)
        for advancing in [false, true] {
            let provider = RecordingPlaybackProvider(request: .init(
                item: first, streamURL: URL(string: "https://fixture.invalid/video.mp4")!
            ))
            let engine = SpyVideoEngine()
            let stopped = PlaybackStoppedRecorder()
            let model = PlayerViewModel(
                provider: provider, itemID: first.id, episodeItem: first,
                playbackSettings: .init(useCommunityMarkers: false),
                engineFactory: .init(makeNative: { _ in engine }),
                neighborResolver: { (nil, next) },
                onPlaybackStopped: { stopped.record(position: $0, percent: $1) }
            )
            await model.load()
            await waitForNextEpisode(model)
            engine.currentTime = 750
            engine.duration = 900.75
            model.controls.duration = engine.duration
            model.controls.currentSeconds = engine.currentTime
            model.controls.skipSegments.segments = [.init(kind: .credits, start: 745, end: 900)]
            XCTAssertTrue(model.controls.isInTerminalCredits)
            model.dismissActiveSkipSegment()
            XCTAssertNil(model.controls.activeSkipSegment)
            XCTAssertTrue(model.controls.upNextActive)
            if advancing {
                model.selectUpNextCard()
                XCTAssertEqual(model.pendingNextEpisode, next)
            }
            await model.stop(advancingTo: model.pendingNextEpisode)
            XCTAssertEqual(stopped.onlyCall?.percent ?? 0, advancing ? 100 : 750 / 900.75 * 100, accuracy: 0.001)
            let reports = await provider.reports
            XCTAssertEqual(reports.last?.progress.positionSeconds, 750)
        }
    }

    func testStopAfterNaturalEndStillWritesFinalFurthestPosition() async {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, runtime: 120)
        let request = PlaybackRequest(
            item: item,
            streamURL: URL(string: "https://example.test/movie.m3u8")!
        )
        let provider = RecordingPlaybackProvider(request: request)
        let engine = SpyVideoEngine()
        let stopped = PlaybackStoppedRecorder()
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: item.id,
            engineFactory: EngineFactory(makeNative: { _ in engine }),
            onPlaybackStopped: { position, percent in
                stopped.record(position: position, percent: percent)
            }
        )

        await viewModel.load()
        engine.duration = 120
        engine.furthestObservedPosition = 120
        engine.currentTime = 0
        engine.onEnded?()

        await viewModel.stop()

        let reports = await provider.reports
        XCTAssertEqual(reports.map(\.event.rawValue), ["start", "stop"])
        XCTAssertEqual(reports.last?.progress.positionSeconds, 120)
        XCTAssertEqual(reports.last?.progress.durationSeconds, 120)
        XCTAssertEqual(stopped.onlyCall?.position, 120)
        XCTAssertEqual(stopped.onlyCall?.percent, 100)
    }

    func testForcedCheckpointCapturesPausedPosition() async {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, runtime: 120)
        let request = PlaybackRequest(
            item: item,
            streamURL: URL(string: "https://example.test/movie.m3u8")!
        )
        let provider = RecordingPlaybackProvider(request: request)
        let engine = SpyVideoEngine()
        let checkpoints = PlaybackStoppedRecorder()
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: item.id,
            engineFactory: EngineFactory(makeNative: { _ in engine }),
            onPlaybackCheckpoint: { position, percent in
                checkpoints.record(position: position, percent: percent)
            }
        )
        await viewModel.load()
        engine.duration = 120
        engine.currentTime = 30
        engine.furthestObservedPosition = 30
        engine.isPaused = true

        viewModel.checkpointNow()

        XCTAssertEqual(checkpoints.onlyCall?.position, 30)
        XCTAssertEqual(checkpoints.onlyCall?.percent, 25)
    }

    func testTransientInactivityPreservesPlatformPlaybackPolicyWithoutReload() async {
        let (viewModel, engine, provider) = makeViewModel()
        await viewModel.load()

        viewModel.didBecomeInactive()
        #if os(tvOS)
        XCTAssertFalse(engine.isPaused)
        XCTAssertFalse(viewModel.controls.intendsPause)
        #else
        XCTAssertTrue(engine.isPaused)
        #endif
        await viewModel.resumeAfterBackground()

        XCTAssertEqual(engine.reloadAfterForegroundCount, 0)
        #if os(tvOS)
        XCTAssertFalse(engine.isPaused)
        for _ in 0..<10 { await Task.yield() }
        let reports = await provider.reports
        XCTAssertEqual(reports.map(\.event.rawValue), ["start"])
        #else
        XCTAssertTrue(engine.isPaused)
        #endif
        await viewModel.stop()
    }

    func testSceneInactivityHoldsOnlyOnTVOrWithAutomaticPictureInPictureArmed() {
        func action(tv: Bool, armed: Bool, mac: Bool = false) -> PlayerViewModel.SceneInactivityAction {
            PlayerViewModel.sceneInactivityAction(isTV: tv, automaticPictureInPictureArmed: armed, isiOSAppOnMac: mac)
        }
        XCTAssertEqual(action(tv: false, armed: false), .suspend)
        XCTAssertEqual(
            action(tv: false, armed: true), .hold,
            "Swiping Home with auto-PiP armed must leave the player playing for AVKit to carry"
        )
        XCTAssertEqual(
            action(tv: false, armed: true, mac: true), .suspend,
            "On a Mac an unfocused window is inactive with no background step to pause it"
        )
        XCTAssertEqual(action(tv: false, armed: false, mac: true), .suspend)
        XCTAssertEqual(action(tv: true, armed: false), .hold)
        XCTAssertEqual(action(tv: true, armed: true), .hold)
    }

    #if os(iOS)
    func testArmedAutomaticPictureInPictureKeepsPlayingIntoTheWindow() async {
        let (viewModel, engine, _) = makeViewModel()
        await viewModel.load()
        viewModel.automaticPiP.readiness = { .ready }

        viewModel.didBecomeInactive()
        XCTAssertFalse(engine.isPaused, "Pausing on inactive leaves AVKit nothing to start PiP with")
        XCTAssertFalse(viewModel.controls.intendsPause)

        // AVKit signals PiP startup before the scene enters the background.
        engine.setPictureInPictureActive(true)
        viewModel.didEnterBackground()
        XCTAssertFalse(engine.isPaused)
        XCTAssertFalse(viewModel.controls.intendsPause)

        engine.setPictureInPictureActive(false)
        await viewModel.resumeAfterBackground()
        XCTAssertFalse(engine.isPaused, "Returning from the window keeps playing")
        XCTAssertFalse(viewModel.controls.intendsPause)
        await viewModel.stop()
    }

    func testDisablingAutomaticPictureInPictureInvalidatesInactiveCandidate() async {
        let (viewModel, engine, _) = makeViewModel()
        await viewModel.load()
        viewModel.automaticPiP.readiness = { .ready }

        viewModel.didBecomeInactive()
        XCTAssertFalse(engine.isPaused)
        viewModel.automaticPiP.readiness = { .disabled }
        viewModel.didEnterBackground()
        XCTAssertTrue(engine.isPaused)
        XCTAssertTrue(viewModel.controls.intendsPause)
        await viewModel.stop()
    }

    func testArmedInactivityWithoutBackgroundKeepsPlayingAndSavesPosition() async {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, runtime: 120)
        let provider = RecordingPlaybackProvider(
            request: PlaybackRequest(item: item, streamURL: URL(string: "https://example.test/movie.m3u8")!)
        )
        let engine = SpyVideoEngine()
        let checkpoints = PlaybackStoppedRecorder()
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: item.id,
            engineFactory: EngineFactory(makeNative: { _ in engine }),
            onPlaybackCheckpoint: { position, percent in
                checkpoints.record(position: position, percent: percent)
            }
        )
        await viewModel.load()
        engine.duration = 120
        engine.currentTime = 30
        engine.furthestObservedPosition = 30
        viewModel.automaticPiP.readiness = { .ready }

        viewModel.didBecomeInactive()
        XCTAssertFalse(engine.isPaused)
        XCTAssertEqual(checkpoints.onlyCall?.position, 30, "The position is saved even though playback holds")

        await viewModel.resumeAfterBackground()
        XCTAssertFalse(engine.isPaused)
        XCTAssertFalse(viewModel.controls.intendsPause)
        XCTAssertEqual(engine.reloadAfterForegroundCount, 0)
        for _ in 0..<10 { await Task.yield() }
        let reports = await provider.reports
        XCTAssertEqual(reports.map(\.event.rawValue), ["start"])
        await viewModel.stop()
    }

    func testArmedInactivityRoundTripIsNotTreatedAsAClockReset() async {
        // A Control Center rewind is an inactive-only round trip. Do not pause or reload
        // the old position on return.
        let (viewModel, engine, _) = makeViewModel()
        await viewModel.load()
        engine.duration = 120
        engine.currentTime = 30
        viewModel.automaticPiP.readiness = { .ready }

        viewModel.didBecomeInactive()
        engine.currentTime = 0
        await viewModel.resumeAfterBackground()

        XCTAssertFalse(engine.isPaused)
        XCTAssertFalse(viewModel.controls.intendsPause)
        XCTAssertEqual(engine.reloadAfterForegroundCount, 0)
        await viewModel.stop()
    }

    func testPictureInPictureEndingInTheBackgroundPausesWithoutBackgroundAudio() async {
        let (viewModel, engine, _) = makeViewModel()
        await viewModel.load()
        viewModel.automaticPiP.readiness = { .ready }
        viewModel.didBecomeInactive()
        engine.setPictureInPictureActive(true)
        viewModel.didEnterBackground()
        XCTAssertFalse(engine.isPaused)

        engine.setPictureInPictureActive(false)
        viewModel.externalPlaybackChanged(continuing: false, whileAppInBackground: true)
        XCTAssertTrue(engine.isPaused)
        XCTAssertTrue(viewModel.controls.intendsPause)
        await viewModel.stop()
    }

    func testPictureInPictureEndingOnReturnOrWithBackgroundAudioKeepsPlaying() async {
        let (returning, returningEngine, _) = makeViewModel()
        await returning.load()
        returningEngine.setPictureInPictureActive(true)
        returning.didEnterBackground()
        returningEngine.setPictureInPictureActive(false)
        returning.externalPlaybackChanged(continuing: false, whileAppInBackground: false)
        XCTAssertFalse(returningEngine.isPaused, "Restoring from the window brings the app back first")
        await returning.stop()

        let (audio, audioEngine, _) = makeViewModel(playbackSettings: .init(backgroundAudio: true))
        await audio.load()
        audioEngine.setPictureInPictureActive(true)
        audio.didEnterBackground()
        audioEngine.setPictureInPictureActive(false)
        audio.externalPlaybackChanged(continuing: false, whileAppInBackground: true)
        XCTAssertFalse(audioEngine.isPaused, "Background audio on keeps the sound going")
        await audio.stop()
    }

    func testUserPauseIsKeptWhenAutomaticPictureInPictureFlagIsStale() async {
        let (viewModel, engine, _) = makeViewModel()
        await viewModel.load()
        viewModel.setPaused(true)
        viewModel.automaticPiP.readiness = { .ready }

        viewModel.didBecomeInactive()
        viewModel.didEnterBackground()
        await viewModel.resumeAfterBackground()

        XCTAssertTrue(engine.isPaused)
        XCTAssertTrue(viewModel.controls.intendsPause)
        await viewModel.stop()
    }
    #endif

    #if os(tvOS)
    func testCoalescedBackgroundAfterInactivityRestoresPositionAndStaysPaused() async {
        let (viewModel, engine, _) = makeViewModel()
        await viewModel.load()
        engine.currentTime = 30
        viewModel.didBecomeInactive()
        engine.currentTime = 0
        engine.status = .idle

        await viewModel.resumeAfterBackground()

        XCTAssertEqual(engine.reloadAfterForegroundCount, 1)
        XCTAssertEqual(engine.currentTime, 30)
        XCTAssertTrue(engine.isPaused)
        await viewModel.stop()
    }

    func testBackgroundAfterOverlayUsesObservedPositionIfEngineAlreadyToreDown() async {
        let (viewModel, engine, _) = makeViewModel()
        await viewModel.load()
        engine.currentTime = 30
        viewModel.didBecomeInactive()
        viewModel.controls.currentSeconds = 45
        engine.currentTime = 0
        engine.status = .idle

        viewModel.didEnterBackground()
        await viewModel.resumeAfterBackground()

        XCTAssertEqual(engine.currentTime, 45)
        XCTAssertTrue(engine.isPaused)
        await viewModel.stop()
    }
    #endif

    func testTransientInactivityDoesNotResumeAnExplicitPause() async {
        let (viewModel, engine, _) = makeViewModel()
        await viewModel.load()
        viewModel.setPaused(true)

        viewModel.didBecomeInactive()
        await viewModel.resumeAfterBackground()

        XCTAssertTrue(engine.isPaused)
        XCTAssertTrue(viewModel.controls.intendsPause)
        XCTAssertEqual(engine.reloadAfterForegroundCount, 0)
        await viewModel.stop()
    }

    func testBackgroundAfterSystemOverlayPreservesLatestPlaybackPosition() async {
        let (viewModel, engine, _) = makeViewModel()
        await viewModel.load()
        engine.currentTime = 30
        viewModel.didBecomeInactive()
        #if os(tvOS)
        engine.currentTime = 45
        #endif

        viewModel.didEnterBackground()
        XCTAssertTrue(engine.isPaused)
        engine.currentTime = 0
        await viewModel.resumeAfterBackground()

        XCTAssertEqual(engine.reloadAfterForegroundCount, 1)
        #if os(tvOS)
        XCTAssertEqual(engine.currentTime, 45, "Keep progress made while the system overlay was open")
        #else
        XCTAssertEqual(engine.currentTime, 30)
        #endif
        XCTAssertTrue(engine.isPaused)
        await viewModel.stop()
    }

    func testForegroundReturnReloadsOnceAndRemainsPaused() async {
        let (viewModel, engine, provider) = makeViewModel()
        await viewModel.load()
        engine.currentTime = 30

        viewModel.didEnterBackground()
        await viewModel.resumeAfterBackground()
        await viewModel.resumeAfterBackground()
        for _ in 0..<10 { await Task.yield() }

        XCTAssertEqual(engine.reloadAfterForegroundCount, 1)
        XCTAssertEqual(engine.currentTime, 30)
        XCTAssertTrue(engine.isPaused)
        XCTAssertTrue(viewModel.controls.isPaused)
        let reports = await provider.reports
        XCTAssertEqual(reports.map(\.event.rawValue), ["start", "pause"])
    }

    func testExpiredStreamAfterSleepReopensANewSessionAtTheSavedPositionStillPaused() async {
        let (viewModel, engine, provider) = makeViewModel()
        await viewModel.load()
        engine.currentTime = 30
        viewModel.didEnterBackground()
        engine.currentTime = 0
        engine.reloadError = .unauthorized

        await viewModel.resumeAfterBackground()
        for _ in 0..<500 where engine.loadCount < 2 || viewModel.phase != .ready {
            try? await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(viewModel.phase, .ready)
        XCTAssertEqual(engine.loadCount, 2)
        XCTAssertEqual(engine.reloadAfterForegroundCount, 1)
        XCTAssertEqual(engine.currentTime, 30)
        XCTAssertTrue(engine.isPaused)
        XCTAssertTrue(viewModel.controls.isPaused)
        let sessions = await provider.playbackInfoCallCount
        XCTAssertEqual(sessions, 2)
        await viewModel.stop()
    }

    func testExpiredStreamAfterSleepKeepsTheVersionThatWasPlaying() async throws {
        let (viewModel, engine, provider) = makeViewModel()
        await provider.setRequest(try versionedRequest(source: "recovered"))
        await viewModel.load()
        viewModel.didEnterBackground()
        engine.reloadError = .unauthorized

        await viewModel.resumeAfterBackground()
        await waitForReload(viewModel, engine, loads: 2)

        let last = await provider.negotiations.last
        XCTAssertEqual(last?.source, "recovered")
        XCTAssertEqual(last?.forced, false)
        await viewModel.stop()
    }

    func testExpiredStreamAfterSleepKeepsTheServerTranscodeThatReplacedAFailedOriginal() async throws {
        let (viewModel, engine, provider) = makeViewModel()
        await viewModel.load()
        await provider.setRequest(try versionedRequest(source: "movie", transcoding: true))
        engine.onFailure?(.unknown("codec"))
        await waitForReload(viewModel, engine, loads: 2)
        let fallback = await provider.negotiations.last
        XCTAssertEqual(fallback?.forced, true)

        viewModel.didEnterBackground()
        engine.reloadError = .unauthorized
        await viewModel.resumeAfterBackground()
        await waitForReload(viewModel, engine, loads: 3)

        let last = await provider.negotiations.last
        XCTAssertEqual(last?.forced, true)
        await viewModel.stop()
    }

    func testFailedReloadWithoutACheckpointUsesTheLastShownPosition() async {
        let (viewModel, engine, _) = makeViewModel()
        await viewModel.load()
        viewModel.controls.currentSeconds = 45
        engine.status = .loading
        engine.currentTime = 0

        viewModel.reloadFail(.unauthorized)
        await waitForReload(viewModel, engine, loads: 2)

        XCTAssertEqual(engine.currentTime, 45)
        await viewModel.stop()
    }

    private func versionedRequest(source: String, transcoding: Bool = false) throws -> PlaybackRequest {
        PlaybackRequest(
            item: MediaItem(id: "movie", title: "Movie", kind: .movie, runtime: 120),
            playbackSource: .authenticatedHTTP(try AuthenticatedHTTPPlaybackLocator(
                provider: .jellyfin, accountID: "server:user", credentialRevision: CredentialRevision(),
                itemID: "movie", mediaSourceID: source, deliveryMode: transcoding ? .hls : .directFile,
                resource: AuthenticatedHTTPResource(pathBase: .configuredBaseURL, path: "Videos/movie/stream")
            )),
            isTranscoding: transcoding
        )
    }

    private func waitForReload(_ viewModel: PlayerViewModel, _ engine: SpyVideoEngine, loads: Int) async {
        for _ in 0..<500 where engine.loadCount < loads || viewModel.phase != .ready {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(viewModel.phase, .ready)
        XCTAssertEqual(engine.loadCount, loads)
    }

    func testExpiredStreamAfterSleepShowsTheErrorWhenANewSessionFailsToo() async {
        let (viewModel, engine, provider) = makeViewModel()
        await viewModel.load()
        engine.currentTime = 30
        viewModel.didEnterBackground()
        engine.reloadError = .unauthorized
        await provider.setPlaybackInfoError(.serverUnreachable)

        await viewModel.resumeAfterBackground()
        for _ in 0..<500 {
            if case .failed = viewModel.phase { break }
            try? await Task.sleep(for: .milliseconds(5))
        }

        guard case .failed = viewModel.phase else { return XCTFail("Expected the error screen") }
        XCTAssertEqual(engine.reloadAfterForegroundCount, 1)
        await viewModel.stop()
    }

    func testBackgroundDuringBringUpReportsPausedStartBeforeRecovery() async {
        let (viewModel, engine, provider) = makeViewModel()

        XCTAssertTrue(viewModel.wantsForegroundDisplayAwake)
        viewModel.didEnterBackground()
        XCTAssertFalse(viewModel.wantsForegroundDisplayAwake)
        await viewModel.load()
        await viewModel.resumeAfterBackground()
        for _ in 0..<10 { await Task.yield() }

        XCTAssertEqual(engine.reloadAfterForegroundCount, 1)
        XCTAssertTrue(engine.isPaused)
        let reports = await provider.reports
        XCTAssertEqual(reports.map(\.event.rawValue), ["start"])
        XCTAssertEqual(reports.first?.progress.isPaused, true)
        XCTAssertFalse(viewModel.wantsForegroundDisplayAwake,
                       "Foreground recovery must not invent an explicit resume")
        viewModel.setPaused(false)
        XCTAssertFalse(engine.isPaused)
        XCTAssertTrue(viewModel.wantsForegroundDisplayAwake)
        await viewModel.stop()
    }

    func testStopAfterRewindUsesCurrentPositionInsteadOfFurthest() async {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, runtime: 600)
        let request = PlaybackRequest(
            item: item,
            streamURL: URL(string: "https://example.test/movie.m3u8")!
        )
        let provider = RecordingPlaybackProvider(request: request)
        let engine = SpyVideoEngine()
        let stopped = PlaybackStoppedRecorder()
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: item.id,
            engineFactory: EngineFactory(makeNative: { _ in engine }),
            onPlaybackStopped: { position, percent in
                stopped.record(position: position, percent: percent)
            }
        )
        await viewModel.load()
        engine.duration = 600
        engine.furthestObservedPosition = 427
        engine.currentTime = 120

        await viewModel.stop()

        let reports = await provider.reports
        XCTAssertEqual(stopped.onlyCall?.position, 120)
        XCTAssertEqual(stopped.onlyCall?.percent, 20)
        XCTAssertEqual(reports.last?.progress.positionSeconds, 120)
    }

    func testStopAwaitsNetworkTransportDrainBeforeFinalReport() async throws {
        let request = try makeNetworkFileRequest()
        let provider = RecordingPlaybackProvider(request: request, kind: .mediaShare)
        let engine = SpyVideoEngine()
        let drainGate = PreCommitYieldGate()
        engine.drainGate = drainGate
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: request.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() },
                makePlozzigen: { engine }
            )
        )
        await viewModel.load()

        let stopTask = Task { await viewModel.stop() }
        await waitForGate(drainGate, entries: 1)

        XCTAssertEqual(engine.stopCount, 1)
        XCTAssertEqual(engine.drainTransportCount, 1)
        let reportsWhileDraining = await provider.reports
        XCTAssertEqual(reportsWhileDraining.map(\.event.rawValue), ["start"])

        drainGate.releaseNext()
        await stopTask.value

        let completedReports = await provider.reports
        XCTAssertEqual(completedReports.map(\.event.rawValue), ["start", "stop"])
    }

    func testFirstFrameSelectsLocalSubtitleWhenDemuxFinishedBeforeReadiness() async throws {
        let file = URL.temporaryDirectory.appending(path: "\(UUID()).srt")
        try Data("1\n00:00:01,000 --> 00:00:03,000\nHello\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var request = try makeNetworkFileRequest()
        request.subtitleTracks = [.init(id: 1_000_000, kind: .subtitle, displayTitle: "OpenSubtitles", language: "nl", codec: "srt",
                                        deliverySource: .localFile(file), isExternal: true)]
        let engine = SpyVideoEngine()
        engine.statusAfterLoad = .loading
        let model = PlayerViewModel(
            provider: RecordingPlaybackProvider(request: request), itemID: request.item.id,
            behavior: .init(subtitleMode: .all, preferredSubtitleLanguage: "nl"),
            engineFactory: .init(makeNative: { _ in SpyVideoEngine() }, makePlozzigen: { engine })
        )
        await model.load()
        XCTAssertFalse(model.controls.subtitleOptions.contains { $0.isSelected && $0.isExternal })
        engine.status = .ready
        engine.hasPresentedVideoFrame = true
        model.upNextDidPresentFirstFrame()
        XCTAssertTrue(model.controls.subtitleOptions.contains { $0.isSelected && $0.isExternal })
        await model.stop()
    }

    func testNetworkFileFailureReplacesPlozzigenOnceAndIgnoresOldCallback() async throws {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, runtime: 120)
        let identity = try RemoteFileIdentity(
            kind: .strongETag,
            value: "\"movie-v1\""
        )
        let representation = try RemoteFileRepresentation(
            size: 1_024,
            identity: identity,
            consistency: .stronglyBound
        )
        let locator = try NetworkFileLocator(
            accountID: "account",
            sourceID: "source",
            credentialRevision: CredentialRevision(),
            relativePath: "Movies/Movie.mkv",
            representation: representation,
            formatHint: MediaFormatHint(
                container: "mkv",
                mimeType: "video/x-matroska"
            )
        )
        let request = PlaybackRequest(
            item: item,
            playbackSource: .networkFile(locator)
        )
        let provider = RecordingPlaybackProvider(request: request)
        let native = SpyVideoEngine()
        var plozzigenEngines: [SpyVideoEngine] = []
        let factory = EngineFactory(
            makeNative: { _ in native },
            makePlozzigen: {
                let engine = SpyVideoEngine()
                plozzigenEngines.append(engine)
                return engine
            }
        )
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: item.id,
            engineFactory: factory
        )

        await viewModel.load()
        XCTAssertEqual(plozzigenEngines.count, 1)
        let staleFailure = try XCTUnwrap(plozzigenEngines[0].onFailure)
        let staleFacts = try XCTUnwrap(plozzigenEngines[0].onProbedSourceFactsChanged)
        staleFacts(EngineProbedSourceFacts(range: .dolbyVision))
        let firstTransitionToken = viewModel.dynamicRangeTransitionToken

        plozzigenEngines[0].networkFilePlaybackEvidence = .init(stage: .resolve)
        staleFailure(.invalidResponse)
        for _ in 0..<50
        where plozzigenEngines.count < 2 || plozzigenEngines[1].loadCount < 1 {
            await Task.yield()
        }

        XCTAssertEqual(plozzigenEngines.count, 2)
        XCTAssertEqual(plozzigenEngines[0].stopCount, 1)
        XCTAssertEqual(plozzigenEngines[1].loadCount, 1)
        XCTAssertNotEqual(viewModel.dynamicRangeTransitionToken, firstTransitionToken)
        XCTAssertEqual(viewModel.inheritedPreservedDynamicRange, .dolbyVision)

        staleFacts(EngineProbedSourceFacts(range: .dolbyVision))
        XCTAssertEqual(
            viewModel.effectiveDynamicRange,
            .awaitingEngineProbe(hint: nil)
        )
        plozzigenEngines[1].onProbedSourceFactsChanged?(
            EngineProbedSourceFacts(range: .hlg)
        )
        XCTAssertEqual(
            viewModel.effectiveDynamicRange,
            .resolved(.hlg, authority: .engineProbe)
        )

        staleFailure(.unknown("late old-engine failure"))
        await Task.yield()
        XCTAssertEqual(plozzigenEngines.count, 2)

        var readFailure = NetworkFilePlaybackEvidence(stage: .read)
        readFailure.offset = 4096
        plozzigenEngines[1].networkFilePlaybackEvidence = readFailure
        plozzigenEngines[1].onFailure?(.invalidResponse)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(plozzigenEngines.count, 2)
        let report = try XCTUnwrap(viewModel.playbackFailureReport).supportText
        XCTAssertTrue(report.contains("file_read_offset=4096"))
        XCTAssertFalse(report.contains("file_stage=resolve"))

        await viewModel.stop()
    }

    func testDirectFileWaitsForProbeAndAcceptsEveryHDRRange() async throws {
        for range in [
            SourceDynamicRange.dolbyVision,
            .hdr10,
            .hdr10Plus,
            .hlg,
        ] {
            let request = try makeNetworkFileRequest()
            let provider = RecordingPlaybackProvider(request: request)
            let plozzigen = SpyVideoEngine()
            let viewModel = PlayerViewModel(
                provider: provider,
                itemID: request.item.id,
                engineFactory: EngineFactory(
                    makeNative: { _ in SpyVideoEngine() },
                    makePlozzigen: { plozzigen }
                )
            )

            await viewModel.load()
            XCTAssertEqual(
                viewModel.effectiveDynamicRange,
                .awaitingEngineProbe(hint: nil)
            )
            XCTAssertEqual(viewModel.exitVeilKind, .dynamicRange)

            plozzigen.onProbedSourceFactsChanged?(
                EngineProbedSourceFacts(range: range)
            )

            XCTAssertEqual(
                viewModel.effectiveDynamicRange,
                .resolved(range, authority: .engineProbe)
            )
            XCTAssertEqual(viewModel.exitVeilKind, .dynamicRange)
            XCTAssertTrue(viewModel.controls.subtitlesRenderHDR)
            let playbackInfoCalls = await provider.playbackInfoCallCount
            let itemCalls = await provider.itemCallCount
            XCTAssertEqual(playbackInfoCalls, 1)
            XCTAssertEqual(itemCalls, 0)
            await viewModel.stop()
        }
    }

    /// A provider that keeps played facts (IPTV) receives the file's real size, range and audio languages once the
    /// engine knows the picture size, once per file.
    func testPlayedFileFactsGoToAProviderThatKeepsThem() async throws {
        let request = try makeNetworkFileRequest()
        let provider = RecordingPlaybackProvider(request: request)
        let plozzigen = SpyVideoEngine()
        plozzigen.audioTracks = [
            MediaTrack(id: 1, kind: .audio, displayTitle: "Deutsch", language: "deu", isDefault: true),
            MediaTrack(id: 2, kind: .audio, displayTitle: "English", language: "eng"),
        ]
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: request.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() },
                makePlozzigen: { plozzigen }
            )
        )
        await viewModel.load()
        plozzigen.onProbedSourceFactsChanged?(EngineProbedSourceFacts(range: .dolbyVision))
        let facts = EngineProbedSourceFacts(
            range: .dolbyVision, videoWidth: 3840, videoHeight: 2160, audioCodec: "eac3", audioChannels: 6
        )
        plozzigen.onProbedSourceFactsChanged?(facts)
        plozzigen.onProbedSourceFactsChanged?(facts)
        for _ in 0..<200 {
            if !(await provider.playedStreamFacts.isEmpty) { break }
            await Task.yield()
        }
        for _ in 0..<20 { await Task.yield() }
        let recorded = await provider.playedStreamFacts
        XCTAssertEqual(recorded.map(\.itemID), [request.item.id], "Nothing before the picture size, and no repeat.")
        XCTAssertEqual(recorded.first?.facts.probe.videoHeight, 2160)
        XCTAssertEqual(recorded.first?.facts.probe.videoRangeType, "DOVI")
        XCTAssertEqual(recorded.first?.facts.probe.audioCodec, "eac3")
        XCTAssertEqual(recorded.first?.facts.audioLanguages, ["deu", "eng"])
        await viewModel.stop()
    }

    func testTrailersExtrasAndSuppressedWatchReportingDoNotRecordPlayedStreamFacts() async throws {
        let baseRequest = try makeNetworkFileRequest()
        var trailerRequest = baseRequest
        trailerRequest.item.isTrailer = true
        var extraRequest = baseRequest
        extraRequest.item.isExtra = true
        var suppressedRequest = baseRequest
        suppressedRequest.suppressOrdinaryWatchReporting = true

        for request in [trailerRequest, extraRequest, suppressedRequest] {
            let provider = RecordingPlaybackProvider(request: request)
            let plozzigen = SpyVideoEngine()
            let viewModel = PlayerViewModel(
                provider: provider,
                itemID: request.item.id,
                engineFactory: EngineFactory(
                    makeNative: { _ in SpyVideoEngine() },
                    makePlozzigen: { plozzigen }
                )
            )
            await viewModel.load()
            plozzigen.onProbedSourceFactsChanged?(EngineProbedSourceFacts(
                range: .hdr10, videoWidth: 3840, videoHeight: 2160, audioCodec: "eac3", audioChannels: 6
            ))
            for _ in 0..<30 { await Task.yield() }
            let recorded = await provider.playedStreamFacts
            XCTAssertTrue(recorded.isEmpty)
            await viewModel.stop()
        }
    }

    func testEngineProbeCorrectsProviderHDRHintToSDR() async throws {
        let request = try makeNetworkFileRequest(
            metadata: MediaSourceMetadata(video: .init(videoRangeType: "HDR10"))
        )
        let provider = RecordingPlaybackProvider(request: request)
        let plozzigen = SpyVideoEngine()
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: request.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() },
                makePlozzigen: { plozzigen }
            )
        )

        await viewModel.load()
        XCTAssertEqual(
            viewModel.effectiveDynamicRange,
            .awaitingEngineProbe(hint: .hdr10)
        )

        plozzigen.onProbedSourceFactsChanged?(
            EngineProbedSourceFacts(range: .sdr)
        )

        XCTAssertEqual(
            viewModel.effectiveDynamicRange,
            .resolved(.sdr, authority: .engineProbe)
        )
        XCTAssertEqual(viewModel.exitVeilKind, .frameRate)
        XCTAssertFalse(viewModel.controls.subtitlesRenderHDR)
        await viewModel.stop()
    }

    func testSDRHintAndConfirmedSDRUseFrameRatePreferenceForEntryAndExit() async throws {
        for frameRate in [false, true] {
            let request = try makeNetworkFileRequest(
                metadata: MediaSourceMetadata(video: .init(videoRangeType: "SDR")))
            let engine = SpyVideoEngine()
            let model = PlayerViewModel(
                provider: RecordingPlaybackProvider(request: request), itemID: request.item.id,
                playbackSettings: .init(fadeOnFrameRateChange: frameRate),
                engineFactory: EngineFactory(
                    makeNative: { _ in SpyVideoEngine() }, makePlozzigen: { engine }))
            await model.load()
            XCTAssertEqual(model.effectiveDynamicRange, .awaitingEngineProbe(hint: .sdr))
            XCTAssertEqual(model.fadesOnFrameRateChange, frameRate)
            XCTAssertEqual(model.exitVeilKind, frameRate ? .frameRate : nil)
            engine.onProbedSourceFactsChanged?(.init(range: .sdr))
            XCTAssertEqual(model.exitVeilKind, frameRate ? .frameRate : nil)
            await model.stop()
        }
    }

    func testExitVeilKindFollowsTheProfilesFadeToggles() async throws {
        let request = try makeNetworkFileRequest(
            metadata: MediaSourceMetadata(video: .init(videoRangeType: "HDR10"))
        )
        func makeViewModel(_ settings: PlaybackSettings) -> PlayerViewModel {
            PlayerViewModel(
                provider: RecordingPlaybackProvider(request: request),
                itemID: request.item.id,
                playbackSettings: settings,
                engineFactory: EngineFactory(
                    makeNative: { _ in SpyVideoEngine() },
                    makePlozzigen: { SpyVideoEngine() }
                )
            )
        }

        let bothOff = makeViewModel(PlaybackSettings(
            fadeOnDynamicRangeChange: false,
            fadeOnFrameRateChange: false
        ))
        await bothOff.load()
        XCTAssertNil(bothOff.exitVeilKind)
        await bothOff.stop()

        // Even HDR content can need a frame-rate veil when dynamic-range fading is
        // disabled.
        let frameRateOnly = makeViewModel(PlaybackSettings(
            fadeOnDynamicRangeChange: false,
            fadeOnFrameRateChange: true
        ))
        await frameRateOnly.load()
        XCTAssertEqual(frameRateOnly.exitVeilKind, .frameRate)
        XCTAssertFalse(frameRateOnly.fadesOnDynamicRangeChange)
        await frameRateOnly.stop()
    }

    #if os(tvOS)
    func testEngineLoadWaitsForOnDemandFadeWithAndWithoutMatching() async throws {
        let request = try makeNetworkFileRequest(metadata: .init(video: .init(videoRangeType: "HDR10")))
        for match in [false, true] {
            let engine = SpyVideoEngine()
            let gate = PreCommitYieldGate()
            let model = PlayerViewModel(
                provider: RecordingPlaybackProvider(request: request), itemID: request.item.id,
                engineFactory: EngineFactory(makeNative: { _ in SpyVideoEngine() }, makePlozzigen: { engine })
            )
            let config = HDRTransitionModel.Configuration()
            let fade = match ? config.veilFade : config.fastFade
            let veil = HDRTransitionModel(configuration: config, sleep: { duration in
                if duration == fade { await gate.suspend() } else { try await Task.sleep(for: .seconds(duration)) }
            })
            veil.isDynamicRangeFadeEnabled = match
            model.onDemandVeil = veil
            let load = Task { await model.load() }
            await waitForGate(gate, entries: 1)
            XCTAssertTrue(veil.isVeiled)
            XCTAssertEqual(engine.loadCount, 0)
            gate.releaseNext()
            await load.value
            XCTAssertEqual(engine.loadCount, 1)
            XCTAssertEqual(veil.isVeiled, match, "Only a matching switch needs the separate black hold")
            veil.cancelTransition()
            await model.stop()
        }
    }

    func testDisplayWithoutContentMatchingRequestsNoHandshakeHold() async throws {
        let request = try makeNetworkFileRequest(
            metadata: MediaSourceMetadata(video: .init(videoRangeType: "HDR10"))
        )
        let model = PlayerViewModel(
            provider: RecordingPlaybackProvider(request: request),
            itemID: request.item.id,
            playbackSettings: PlaybackSettings(fadeOnDynamicRangeChange: true, fadeOnFrameRateChange: true),
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() },
                makePlozzigen: { SpyVideoEngine() }
            )
        )
        await model.load()
        XCTAssertEqual(model.exitVeilKind, .dynamicRange)

        model.displayMatchesContent = false

        XCTAssertNil(model.exitVeilKind)
        XCTAssertFalse(model.fadesOnDynamicRangeChange)
        XCTAssertFalse(model.fadesOnFrameRateChange)
        await model.stop()
    }
    #endif

    func testUnavailablePlozzigenFallsBackToNativeRangeTruth() async throws {
        let request = try makeNetworkFileRequest()
        let provider = RecordingPlaybackProvider(request: request)
        let native = SpyVideoEngine()
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: request.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in native },
                makePlozzigen: { nil }
            )
        )

        await viewModel.load()

        XCTAssertEqual(
            viewModel.effectiveDynamicRange,
            .resolved(.sdr, authority: .nativeFallback)
        )
        XCTAssertFalse(viewModel.effectiveDynamicRange.isAwaitingEngineProbe)
        await viewModel.stop()
    }

    func testStopDuringPreCommitYieldDoesNotCreateReplacementEngine() async throws {
        let request = try makeNetworkFileRequest()
        let provider = RecordingPlaybackProvider(request: request)
        let native = SpyVideoEngine()
        var plozzigenEngines: [SpyVideoEngine] = []
        let gate = PreCommitYieldGate()
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: request.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in native },
                makePlozzigen: {
                    let engine = SpyVideoEngine()
                    plozzigenEngines.append(engine)
                    return engine
                }
            )
        )
        viewModel.preEngineCommitYield = { await gate.suspend() }

        let loadTask = Task { await viewModel.load() }
        await waitForGate(gate, entries: 1)
        await viewModel.stop()
        gate.releaseNext()
        await loadTask.value

        XCTAssertEqual(plozzigenEngines.count, 1, "Only the idle bootstrap engine should exist.")
        let initial = try XCTUnwrap(plozzigenEngines.first)
        XCTAssertEqual(initial.loadCount, 0)
        XCTAssertEqual(initial.stopCount, 1)
        XCTAssertNil(initial.onProbedSourceFactsChanged)
        XCTAssertEqual(native.loadCount, 0)
        XCTAssertEqual(native.stopCount, 0)
        XCTAssertEqual(native.status, .idle)
        XCTAssertNil(native.onProbedSourceFactsChanged)
    }

    func testNewGenerationSupersedesLoadDuringPreCommitYield() async throws {
        let request = try makeNetworkFileRequest()
        let provider = RecordingPlaybackProvider(request: request)
        let native = SpyVideoEngine()
        var plozzigenEngines: [SpyVideoEngine] = []
        let gate = PreCommitYieldGate()
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: request.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in native },
                makePlozzigen: {
                    let engine = SpyVideoEngine()
                    plozzigenEngines.append(engine)
                    return engine
                }
            )
        )
        viewModel.preEngineCommitYield = { await gate.suspend() }

        let staleLoad = Task { await viewModel.load() }
        await waitForGate(gate, entries: 1)
        let currentLoad = Task { await viewModel.load() }
        await waitForGate(gate, entries: 2)

        gate.releaseNext()
        await staleLoad.value
        XCTAssertEqual(plozzigenEngines.count, 1, "The stale load must not replace the bootstrap engine.")
        XCTAssertEqual(plozzigenEngines[0].loadCount, 0)
        XCTAssertEqual(native.stopCount, 0)

        gate.releaseNext()
        await currentLoad.value
        XCTAssertEqual(plozzigenEngines.count, 1)
        XCTAssertEqual(plozzigenEngines[0].loadCount, 1)
        XCTAssertNotNil(plozzigenEngines[0].onProbedSourceFactsChanged)
        XCTAssertEqual(native.stopCount, 0)
        await viewModel.stop()
    }

    func testSameRangeHandoffUsesAuthoritativePrefetchProbeAndFallsBackToKnownHint() async throws {
        let request = try makeNetworkFileRequest()
        let provider = RecordingPlaybackProvider(request: request)
        let plozzigen = SpyVideoEngine()
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: request.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() },
                makePlozzigen: { plozzigen }
            )
        )
        await viewModel.load()
        plozzigen.onProbedSourceFactsChanged?(
            EngineProbedSourceFacts(range: .dolbyVision)
        )

        let knownNext = PlayerViewModel.PrefetchedPlayback(
            itemID: "next",
            request: PlaybackRequest(
                item: MediaItem(id: "next", title: "Next", kind: .episode),
                streamURL: URL(string: "https://example.test/next.mkv")!,
                sourceMetadata: MediaSourceMetadata(
                    video: .init(videoRangeType: "DOVI")
                )
            ),
            engineKind: .plozzigen
        )
        let unknownNext = PlayerViewModel.PrefetchedPlayback(
            itemID: "unknown",
            request: PlaybackRequest(
                item: MediaItem(id: "unknown", title: "Unknown", kind: .episode),
                streamURL: URL(string: "https://example.test/unknown.mkv")!
            ),
            engineKind: .plozzigen
        )

        XCTAssertTrue(viewModel.shouldPreserveDisplayMode(forNext: knownNext))
        XCTAssertFalse(viewModel.shouldPreserveDisplayMode(forNext: unknownNext))

        let probedNext = PlayerViewModel.PrefetchedPlayback(
            itemID: "probed",
            request: unknownNext.request,
            engineKind: .plozzigen,
            prefetchedDynamicRange: .dolbyVision
        )
        let mismatchedNext = PlayerViewModel.PrefetchedPlayback(
            itemID: "mismatched",
            request: unknownNext.request,
            engineKind: .plozzigen,
            prefetchedDynamicRange: .hdr10
        )
        let authoritativeSDRNext = PlayerViewModel.PrefetchedPlayback(
            itemID: "sdr",
            request: unknownNext.request,
            engineKind: .plozzigen,
            prefetchedDynamicRange: .sdr
        )
        XCTAssertTrue(viewModel.shouldPreserveDisplayMode(forNext: probedNext))
        XCTAssertFalse(viewModel.shouldPreserveDisplayMode(forNext: mismatchedNext))
        XCTAssertFalse(viewModel.shouldPreserveDisplayMode(forNext: authoritativeSDRNext))

        for range in [
            SourceDynamicRange.hdr10,
            .hdr10Plus,
            .hlg
        ] {
            plozzigen.onProbedSourceFactsChanged?(
                EngineProbedSourceFacts(range: range)
            )
            let sameDisplayClassNext = PlayerViewModel.PrefetchedPlayback(
                itemID: "probed-\(range.rawValue)",
                request: unknownNext.request,
                engineKind: .plozzigen,
                prefetchedDynamicRange: range
            )
            XCTAssertTrue(
                viewModel.shouldPreserveDisplayMode(forNext: sameDisplayClassNext),
                "Expected \(range.rawValue) handoff to preserve display criteria"
            )
        }
        await viewModel.stop()

        let inherited = probedNext.inheritingPreservedDisplayMode(true)
        let incomingEngine = SpyVideoEngine()
        let incoming = PlayerViewModel(
            provider: RecordingPlaybackProvider(request: probedNext.request),
            itemID: probedNext.itemID,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() },
                makePlozzigen: { incomingEngine }
            ),
            adoptedResolved: inherited
        )
        await incoming.load()
        XCTAssertTrue(incoming.inheritsPreservedDisplayMode)
        XCTAssertEqual(
            incoming.effectiveDynamicRange,
            .awaitingEngineProbe(hint: nil)
        )
        XCTAssertEqual(incoming.inheritedPreservedDynamicRange, .dolbyVision)
        await incoming.stop()
    }

    func testDirectFilePrefetchHeaderProbesRangeWithoutMetadataEnrichment() async throws {
        let current = try makeNetworkFileRequest(
            itemID: "current",
            title: "Episode 1",
            kind: .episode,
            relativePath: "Shows/Show/S01E01.mkv"
        )
        let next = try makeNetworkFileRequest(
            itemID: "next",
            title: "Episode 2",
            kind: .episode,
            relativePath: "Shows/Show/S01E02.mkv"
        )
        let provider = RecordingPlaybackProvider(
            request: current,
            kind: .mediaShare,
            requestsByItemID: ["next": next]
        )
        let rangeProbe = RangeProbeRecorder(result: .dolbyVision)
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: current.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() },
                makePlozzigen: { SpyVideoEngine() },
                probeSourceDynamicRange: { request in
                    await rangeProbe.probe(request)
                }
            ),
            neighborResolver: { (nil, next.item) }
        )

        await waitForPrefetchedNext(viewModel)

        XCTAssertEqual(viewModel.prefetchedNext?.itemID, next.item.id)
        XCTAssertEqual(
            viewModel.prefetchedNext?.prefetchedDynamicRange,
            .dolbyVision
        )
        let rangeProbeCallCount = await rangeProbe.callCount()
        let rangeProbeLastItemID = await rangeProbe.lastItemID()
        let providerItemCallCount = await provider.itemCallCountValue()
        XCTAssertEqual(rangeProbeCallCount, 1)
        XCTAssertEqual(rangeProbeLastItemID, next.item.id)
        XCTAssertEqual(providerItemCallCount, 0)
        await viewModel.stop()
    }

    func testPreviousEpisodeHandoffKeepsHDRUntilSelectedEpisodeIsProbed() async throws {
        let current = try makeNetworkFileRequest(itemID: "episode-2", kind: .episode)
        let previous = try makeNetworkFileRequest(itemID: "episode-1", kind: .episode)
        let provider = RecordingPlaybackProvider(
            request: current, kind: .mediaShare, requestsByItemID: ["episode-1": previous]
        )
        let engine = SpyVideoEngine()
        let gate = RangeProbeGate(result: .dolbyVision)
        let viewModel = PlayerViewModel(
            provider: provider, itemID: current.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() },
                makePlozzigen: { engine },
                probeSourceDynamicRange: { await gate.probe($0) }
            ),
            neighborResolver: { (previous.item, nil) }
        )
        await viewModel.load()
        engine.onProbedSourceFactsChanged?(EngineProbedSourceFacts(range: .dolbyVision))
        viewModel.playEpisode(previous.item)
        XCTAssertTrue(viewModel.showBringUpSpinner)
        let handoff = Task { await viewModel.prepareEpisodeHandoff(to: previous.item) }
        await gate.waitUntilEntered()
        XCTAssertEqual(engine.stopCount, 0)
        engine.onEnded?()
        viewModel.playEpisode(MediaItem(id: "ignored", title: "Ignored", kind: .episode))
        XCTAssertEqual(viewModel.pendingNextEpisode?.id, previous.item.id,
                       "EOF and repeated input cannot replace the user's in-flight selection.")
        await gate.release()
        let resolved = await handoff.value
        let prepared = try XCTUnwrap(resolved)
        let preserve = viewModel.shouldPreserveDisplayMode(forNext: prepared)
        XCTAssertTrue(preserve)
        await viewModel.stop(preserveDisplayMode: preserve)
        XCTAssertEqual(engine.preservedDisplayStops, [true])

        let incomingEngine = SpyVideoEngine()
        let incoming = PlayerViewModel(
            provider: provider, itemID: previous.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() }, makePlozzigen: { incomingEngine }
            ),
            adoptedResolved: prepared.inheritingPreservedDisplayMode(preserve)
        )
        await incoming.load()
        let resolutions = await provider.playbackInfoCallCountValue()
        XCTAssertEqual(resolutions, 2, "Current and selected episodes each resolve only once.")
        XCTAssertEqual(incoming.inheritedPreservedDynamicRange, .dolbyVision)
        await incoming.stop()
    }

    func testDismissalWhilePreparingEpisodeReleasesSessionWithoutPublishing() async throws {
        let current = try makeNetworkFileRequest(itemID: "current", kind: .episode)
        let previous = try makeNetworkFileRequest(
            itemID: "previous", kind: .episode, playSessionID: "prepared-session"
        )
        let provider = RecordingPlaybackProvider(
            request: current, requestsByItemID: ["previous": previous]
        )
        let engine = SpyVideoEngine()
        let gate = RangeProbeGate(result: .dolbyVision)
        let viewModel = PlayerViewModel(
            provider: provider, itemID: current.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() }, makePlozzigen: { engine },
                probeSourceDynamicRange: { await gate.probe($0) }
            )
        )
        await viewModel.load()
        engine.onProbedSourceFactsChanged?(EngineProbedSourceFacts(range: .dolbyVision))
        let handoff = Task { await viewModel.prepareEpisodeHandoff(to: previous.item) }
        await gate.waitUntilEntered()
        await viewModel.stop()
        await gate.release()
        let prepared = await handoff.value
        XCTAssertNil(prepared)
        let reports = await provider.reports
        XCTAssertEqual(reports.filter { $0.progress.playSessionID == "prepared-session" && $0.event == .stop }.count, 1)
        XCTAssertEqual(engine.preservedDisplayStops, [false])
    }

    func testAbandonedPreparedHandoffClearsRetainedDisplayAndSession() async throws {
        let current = try makeNetworkFileRequest(itemID: "current", kind: .episode)
        let previous = try makeNetworkFileRequest(
            itemID: "previous", kind: .episode, playSessionID: "prepared-session"
        )
        let provider = RecordingPlaybackProvider(
            request: current, requestsByItemID: ["previous": previous]
        )
        let engine = SpyVideoEngine()
        let viewModel = PlayerViewModel(
            provider: provider, itemID: current.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() }, makePlozzigen: { engine },
                probeSourceDynamicRange: { _ in .dolbyVision }
            )
        )
        await viewModel.load()
        engine.onProbedSourceFactsChanged?(EngineProbedSourceFacts(range: .dolbyVision))
        let prepared = await viewModel.prepareEpisodeHandoff(to: previous.item)
        XCTAssertNotNil(prepared)
        await viewModel.stop(preserveDisplayMode: true)
        await viewModel.discardEpisodeHandoff(prepared)
        XCTAssertEqual(engine.preservedDisplayStops, [true, false])
        let reports = await provider.reports
        XCTAssertEqual(reports.filter { $0.progress.playSessionID == "prepared-session" && $0.event == .stop }.count, 1)
    }

    func testCancellationDuringEpisodeResolutionReleasesLegacyProviderSession() async throws {
        let current = try makeNetworkFileRequest(itemID: "current", kind: .episode)
        let previous = try makeNetworkFileRequest(
            itemID: "previous", kind: .episode, playSessionID: "prepared-session"
        )
        let provider = RecordingPlaybackProvider(
            request: current, requestsByItemID: ["previous": previous]
        )
        let engine = SpyVideoEngine()
        let viewModel = PlayerViewModel(
            provider: provider, itemID: current.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() }, makePlozzigen: { engine }
            )
        )
        await viewModel.load()
        engine.onProbedSourceFactsChanged?(EngineProbedSourceFacts(range: .dolbyVision))
        let gate = PreCommitYieldGate()
        await provider.setPlaybackInfoGate(gate)
        let handoff = Task { await viewModel.prepareEpisodeHandoff(to: previous.item) }
        await waitForGate(gate, entries: 1)
        handoff.cancel()
        gate.releaseNext()
        let prepared = await handoff.value
        XCTAssertNil(prepared)
        let reports = await provider.reports
        XCTAssertEqual(reports.filter { $0.progress.playSessionID == "prepared-session" && $0.event == .stop }.count, 1)
        XCTAssertEqual(engine.stopCount, 0)
        await viewModel.stop()
    }

    func testCancelledDirectFilePrefetchProbeCannotPublishRange() async throws {
        let current = try makeNetworkFileRequest(
            itemID: "current",
            title: "Episode 1",
            kind: .episode,
            relativePath: "Shows/Show/S01E01.mkv"
        )
        let next = try makeNetworkFileRequest(
            itemID: "next",
            title: "Episode 2",
            kind: .episode,
            relativePath: "Shows/Show/S01E02.mkv"
        )
        let provider = RecordingPlaybackProvider(
            request: current,
            kind: .mediaShare,
            requestsByItemID: ["next": next]
        )
        let gate = RangeProbeGate(result: .dolbyVision)
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: current.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() },
                makePlozzigen: { SpyVideoEngine() },
                probeSourceDynamicRange: { request in
                    await gate.probe(request)
                }
            ),
            neighborResolver: { (nil, next.item) }
        )
        await gate.waitUntilEntered()

        await viewModel.stop()
        await gate.release()
        for _ in 0..<100 {
            await Task.yield()
        }

        XCTAssertNil(viewModel.prefetchedNext)
    }

    func testCancelledPrefetchProbeReleasesResolvedNonIdempotentSession() async throws {
        let current = try makeNetworkFileRequest(
            itemID: "current",
            title: "Episode 1",
            kind: .episode,
            relativePath: "Shows/Show/S01E01.mkv",
            playSessionID: "current-session"
        )
        let next = try makeNetworkFileRequest(
            itemID: "next",
            title: "Episode 2",
            kind: .episode,
            relativePath: "Shows/Show/S01E02.mkv",
            playSessionID: "next-session"
        )
        let provider = RecordingPlaybackProvider(
            request: current,
            kind: .jellyfin,
            requestsByItemID: ["next": next]
        )
        let gate = RangeProbeGate(result: .dolbyVision)
        let engine = SpyVideoEngine()
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: current.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() },
                makePlozzigen: { engine },
                probeSourceDynamicRange: { request in
                    await gate.probe(request)
                }
            ),
            neighborResolver: { (nil, next.item) }
        )
        await viewModel.load()
        await waitForNextEpisode(viewModel)
        engine.duration = 120
        engine.currentTime = 60
        engine.onProgress?()
        await gate.waitUntilEntered()

        await viewModel.stop()
        await gate.release()
        let released = await waitForReport(
            provider,
            itemID: next.item.id,
            event: .stop
        )

        XCTAssertTrue(released)
        XCTAssertNil(viewModel.prefetchedNext)
    }

    func testLateNeighborResolutionStartsNonIdempotentPrefetchInsideWindow() async throws {
        let current = try makeNetworkFileRequest(
            itemID: "current",
            title: "Episode 1",
            kind: .episode,
            relativePath: "Shows/Show/S01E01.mkv",
            playSessionID: "current-session"
        )
        let next = try makeNetworkFileRequest(
            metadata: MediaSourceMetadata(
                video: .init(videoRangeType: "DOVIWithHDR10")
            ),
            itemID: "next",
            title: "Episode 2",
            kind: .episode,
            relativePath: "Shows/Show/S01E02.mkv",
            playSessionID: "next-session"
        )
        let provider = RecordingPlaybackProvider(
            request: current,
            kind: .emby,
            requestsByItemID: ["next": next]
        )
        let neighbors = NeighborResolverGate(next: next.item)
        let engine = SpyVideoEngine()
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: current.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() },
                makePlozzigen: { engine }
            ),
            neighborResolver: { await neighbors.resolve() }
        )
        await viewModel.load()
        await neighbors.waitUntilEntered()

        engine.duration = 120
        engine.currentTime = 60
        engine.onProgress?()
        let callsBeforeNeighbors = await provider.playbackInfoCallCountValue()
        XCTAssertEqual(callsBeforeNeighbors, 1)

        await neighbors.release()
        await waitForPrefetchedNext(viewModel)

        XCTAssertEqual(viewModel.prefetchedNext?.itemID, next.item.id)
        let callsAfterNeighbors = await provider.playbackInfoCallCountValue()
        XCTAssertEqual(callsAfterNeighbors, 2)
        await viewModel.stop()
    }

    func testNeighborResolutionAfterStopCannotStartNonIdempotentPrefetch() async throws {
        let current = try makeNetworkFileRequest(
            itemID: "current",
            title: "Episode 1",
            kind: .episode,
            relativePath: "Shows/Show/S01E01.mkv",
            playSessionID: "current-session"
        )
        let next = try makeNetworkFileRequest(
            itemID: "next",
            title: "Episode 2",
            kind: .episode,
            relativePath: "Shows/Show/S01E02.mkv",
            playSessionID: "next-session"
        )
        let provider = RecordingPlaybackProvider(
            request: current,
            kind: .jellyfin,
            requestsByItemID: ["next": next]
        )
        let neighbors = NeighborResolverGate(next: next.item)
        let engine = SpyVideoEngine()
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: current.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() },
                makePlozzigen: { engine }
            ),
            neighborResolver: { await neighbors.resolve() }
        )
        await viewModel.load()
        await neighbors.waitUntilEntered()
        engine.duration = 120
        engine.currentTime = 60

        await viewModel.stop()
        await neighbors.release()
        for _ in 0..<100 {
            await Task.yield()
        }

        let playbackInfoCalls = await provider.playbackInfoCallCountValue()
        XCTAssertEqual(playbackInfoCalls, 1)
        XCTAssertNil(viewModel.nextEpisode)
        XCTAssertNil(viewModel.prefetchedNext)
    }

    func testForegroundReloadRetainsAuthoritativeProbeTruth() async throws {
        let request = try makeNetworkFileRequest()
        let provider = RecordingPlaybackProvider(request: request)
        let plozzigen = SpyVideoEngine()
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: request.item.id,
            engineFactory: EngineFactory(
                makeNative: { _ in SpyVideoEngine() },
                makePlozzigen: { plozzigen }
            )
        )
        await viewModel.load()
        plozzigen.onProbedSourceFactsChanged?(
            EngineProbedSourceFacts(range: .hdr10)
        )

        viewModel.didEnterBackground()
        await viewModel.resumeAfterBackground()

        XCTAssertEqual(
            viewModel.effectiveDynamicRange,
            .resolved(.hdr10, authority: .engineProbe)
        )
        await viewModel.stop()
    }

    private func waitForGate(
        _ gate: PreCommitYieldGate,
        entries: Int
    ) async {
        for _ in 0..<1_000 where gate.entryCount < entries {
            await Task.yield()
        }
        XCTAssertEqual(gate.entryCount, entries)
    }

    private func makeNetworkFileRequest(
        metadata: MediaSourceMetadata? = nil,
        itemID: String = "movie",
        title: String = "Movie",
        kind: MediaItemKind = .movie,
        relativePath: String = "Movies/Movie.mkv",
        playSessionID: String? = nil
    ) throws -> PlaybackRequest {
        let identity = try RemoteFileIdentity(
            kind: .strongETag,
            value: "\"movie-v1\""
        )
        let representation = try RemoteFileRepresentation(
            size: 1_024,
            identity: identity,
            consistency: .stronglyBound
        )
        let locator = try NetworkFileLocator(
            accountID: "account",
            sourceID: "source",
            credentialRevision: CredentialRevision(),
            relativePath: relativePath,
            representation: representation,
            formatHint: MediaFormatHint(
                container: "mkv",
                mimeType: "video/x-matroska"
            )
        )
        return PlaybackRequest(
            item: MediaItem(id: itemID, title: title, kind: kind, runtime: 120),
            playbackSource: .networkFile(locator),
            playSessionID: playSessionID,
            sourceMetadata: metadata
        )
    }

    private func waitForPrefetchedNext(_ viewModel: PlayerViewModel) async {
        for _ in 0..<1_000 where viewModel.prefetchedNext == nil {
            await Task.yield()
        }
        XCTAssertNotNil(viewModel.prefetchedNext)
    }

    private func waitForNextEpisode(_ viewModel: PlayerViewModel) async {
        for _ in 0..<1_000 where viewModel.nextEpisode == nil {
            await Task.yield()
        }
        XCTAssertNotNil(viewModel.nextEpisode)
    }

    private func waitForReport(
        _ provider: RecordingPlaybackProvider,
        itemID: String,
        event: PlaybackEvent
    ) async -> Bool {
        for _ in 0..<1_000 {
            if await provider.hasReport(itemID: itemID, event: event) {
                return true
            }
            await Task.yield()
        }
        return false
    }

    private func makeViewModel(
        playbackSettings: PlaybackSettings = .default,
        nowPlayingPublisher: (any NowPlayingPublishing)? = nil
    ) -> (
        PlayerViewModel,
        SpyVideoEngine,
        RecordingPlaybackProvider
    ) {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, runtime: 120)
        let request = PlaybackRequest(
            item: item,
            streamURL: URL(string: "https://example.test/movie.m3u8")!
        )
        let provider = RecordingPlaybackProvider(request: request)
        let engine = SpyVideoEngine()
        let viewModel = PlayerViewModel(
            provider: provider,
            itemID: item.id,
            playbackSettings: playbackSettings,
            engineFactory: EngineFactory(makeNative: { _ in engine }),
            nowPlayingPublisher: nowPlayingPublisher
        )
        return (viewModel, engine, provider)
    }
}

@MainActor
private final class AudioSyncTestClock {
    private var now: Duration = .zero
    private var sleeps: [(deadline: Duration, continuation: CheckedContinuation<Void, Never>)] = []
    private var observers: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var count = 0

    func sleep(for duration: Duration) async {
        await withCheckedContinuation { continuation in
            sleeps.append((now + duration, continuation))
            count += 1
            let ready = observers.filter { $0.count <= count }
            observers.removeAll { $0.count <= count }
            ready.forEach { $0.continuation.resume() }
        }
    }

    func waitForSleeps(_ count: Int) async {
        guard self.count < count else { return }
        await withCheckedContinuation { observers.append((count, $0)) }
    }

    func advance(by duration: Duration) {
        now += duration
        let ready = sleeps.filter { $0.deadline <= now }
        sleeps.removeAll { $0.deadline <= now }
        ready.forEach { $0.continuation.resume() }
    }
}

@MainActor
private final class PreCommitYieldGate {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private(set) var entryCount = 0

    func suspend() async {
        entryCount += 1
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func releaseNext() {
        guard !continuations.isEmpty else { return }
        continuations.removeFirst().resume()
    }
}

private actor RecordingCommunityMarkers: CommunitySkipMarkerFetching {
    private(set) var queries: [CommunitySkipMarkerQuery] = []
    func segments(for query: CommunitySkipMarkerQuery, sources: CommunitySkipMarkerSources) async -> [MediaSegment] {
        queries.append(query)
        return []
    }
}

private actor RecordingPlaybackProvider: MediaProvider, PlayedStreamFactsRecording {
    struct Report: Sendable {
        let event: PlaybackEvent
        let progress: PlaybackProgress
    }

    nonisolated let kind: ProviderKind
    nonisolated let session = UserSession(
        server: MediaServer(
            id: "server",
            name: "Server",
            baseURL: URL(string: "https://example.test")!,
            provider: .jellyfin
        ),
        userID: "user",
        userName: "User",
        deviceID: "device",
        accessToken: "token"
    )

    private var request: PlaybackRequest
    private(set) var negotiations: [(source: String?, forced: Bool)] = []
    private let requestsByItemID: [String: PlaybackRequest]
    private let playlistMembers: [MediaItem]
    private let playlistPageLimit: Int?
    private let childrenByParent: [String: [MediaItem]]
    private let segments: [MediaSegment]
    private(set) var segmentCallCount = 0
    private var childErrors: [String: any Error] = [:]
    private var itemError: (any Error)?
    private var playbackInfoGate: PreCommitYieldGate?
    private var playbackInfoError: AppError?
    private var childGates: [String: PreCommitYieldGate] = [:]
    private var childIDs: [String] = []
    private var playlistMemberError: AppError?
    private(set) var playlistMemberRequests = 0
    private(set) var childRequests = 0
    private(set) var reports: [Report] = []
    private(set) var playbackInfoCallCount = 0
    private(set) var itemCallCount = 0
    private(set) var playedStreamFacts: [(itemID: String, facts: PlayedStreamFacts)] = []

    func recordPlayedStreamFacts(_ facts: PlayedStreamFacts, itemID: String) async {
        playedStreamFacts.append((itemID, facts))
    }

    init(
        request: PlaybackRequest,
        kind: ProviderKind = .jellyfin,
        requestsByItemID: [String: PlaybackRequest] = [:],
        playlistMembers: [MediaItem] = [],
        playlistPageLimit: Int? = nil,
        childrenByParent: [String: [MediaItem]] = [:],
        segments: [MediaSegment] = []
    ) {
        self.request = request
        self.kind = kind
        self.requestsByItemID = requestsByItemID
        self.playlistMembers = playlistMembers
        self.playlistPageLimit = playlistPageLimit
        self.childrenByParent = childrenByParent
        self.segments = segments
    }

    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func mediaSegments(for itemID: String) async throws -> [MediaSegment] {
        segmentCallCount += 1
        return segments
    }
    func item(id: String) async throws -> MediaItem {
        itemCallCount += 1
        if let itemError { throw itemError }
        return requestsByItemID[id]?.item ?? request.item
    }
    func setItemError(_ error: (any Error)?) { itemError = error }
    func children(of itemID: String) async throws -> [MediaItem] {
        childRequests += 1
        childIDs.append(itemID)
        if let gate = childGates[itemID] { await gate.suspend() }
        if let error = childErrors[itemID] { throw error }
        return childrenByParent[itemID] ?? []
    }
    func requestedChildIDs() -> [String] { childIDs }
    func setChildGate(_ gate: PreCommitYieldGate?, for id: String) { childGates[id] = gate }
    func setChildError(_ error: (any Error)?, for id: String) { childErrors[id] = error }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: page.startIndex, totalCount: 0)
    }
    func videoPlaylistMembers(of playlistID: String, page: PageRequest) async throws -> MediaPage {
        playlistMemberRequests += 1
        if let playlistMemberError { throw playlistMemberError }
        return MediaPage(
            items: Array(
                playlistMembers.dropFirst(page.startIndex)
                    .prefix(min(page.limit, playlistPageLimit ?? page.limit))
            ),
            startIndex: page.startIndex, totalCount: playlistMembers.count
        )
    }
    func setPlaylistMemberError(_ error: AppError?) { playlistMemberError = error }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest {
        playbackInfoCallCount += 1
        if let playbackInfoError { throw playbackInfoError }
        return requestsByItemID[itemID] ?? request
    }
    func playbackInfo(for itemID: String, mediaSourceID: String?, forceTranscode: Bool) async throws -> PlaybackRequest {
        playbackInfoCallCount += 1
        negotiations.append((mediaSourceID, forceTranscode))
        await playbackInfoGate?.suspend()
        if let playbackInfoError { throw playbackInfoError }
        return requestsByItemID[itemID] ?? request
    }

    func setRequest(_ request: PlaybackRequest) { self.request = request }
    func setPlaybackInfoGate(_ gate: PreCommitYieldGate) { playbackInfoGate = gate }
    func setPlaybackInfoError(_ error: AppError) { playbackInfoError = error }
    func itemCallCountValue() -> Int { itemCallCount }
    func playbackInfoCallCountValue() -> Int { playbackInfoCallCount }
    func hasReport(itemID: String, event: PlaybackEvent) -> Bool {
        reports.contains {
            $0.progress.itemID == itemID && $0.event == event
        }
    }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {
        reports.append(Report(event: event, progress: progress))
    }
    nonisolated func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

private actor RangeProbeRecorder {
    private let result: SourceDynamicRange?
    private var requests: [PlaybackRequest] = []

    init(result: SourceDynamicRange?) {
        self.result = result
    }

    func probe(_ request: PlaybackRequest) -> SourceDynamicRange? {
        requests.append(request)
        return result
    }

    func callCount() -> Int { requests.count }
    func lastItemID() -> String? { requests.last?.item.id }
}

private actor RangeProbeGate {
    private let result: SourceDynamicRange?
    private var didEnter = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(result: SourceDynamicRange?) {
        self.result = result
    }

    func probe(_ request: PlaybackRequest) async -> SourceDynamicRange? {
        _ = request
        didEnter = true
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
        return result
    }

    func waitUntilEntered() async {
        while !didEnter {
            await Task.yield()
        }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

private actor NeighborResolverGate {
    private let next: MediaItem
    private var didEnter = false
    private var continuation:
        CheckedContinuation<(previous: MediaItem?, next: MediaItem?), Never>?

    init(next: MediaItem) {
        self.next = next
    }

    func resolve() async -> (previous: MediaItem?, next: MediaItem?) {
        didEnter = true
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitUntilEntered() async {
        while !didEnter {
            await Task.yield()
        }
    }

    func release() {
        continuation?.resume(returning: (nil, next))
        continuation = nil
    }
}

private struct LocalPlaybackFixture: OfflinePlaybackResolving {
    let files: [String: URL]

    func localPlaybackURL(for item: MediaItem, versionID: String?) async -> URL? {
        files[item.id]
    }
}

@MainActor
private final class SpyVideoEngine: VideoEngine {
    var networkFilePlaybackEvidence: NetworkFilePlaybackEvidence?
    var isSessionReloading = false
    var capabilities: PlayerEngineCapabilities = []
    var canChangeVideoUpscaling = false
    var upscalingChanges: [PlaybackVideoUpscaling] = []
    var upscalingError: AppError?
    var upscalingGate: PreCommitYieldGate?
    var upscalingStarted: (() -> Void)?
    var audioDelaySeconds: TimeInterval = 0
    var audioDelayChanges: [TimeInterval] = []
    var acceptsLiveAudioDelay = false
    func setAudioDelay(_ seconds: TimeInterval) {
        audioDelayChanges.append(seconds)
        audioDelaySeconds = seconds
    }
    func setAudioDelayLive(_ seconds: TimeInterval) -> Bool {
        guard acceptsLiveAudioDelay else { return false }
        audioDelaySeconds = seconds
        return true
    }
    func setVideoUpscaling(_ selection: PlaybackVideoUpscaling) async throws {
        upscalingStarted?()
        await upscalingGate?.suspend()
        try Task.checkCancellation()
        if let upscalingError { throw upscalingError }
        upscalingChanges.append(selection)
    }
    var supportsActivePictureAnalysis = false
    var onLoad: (() -> Void)?
    #if canImport(UIKit)
    var discVideoCatalog: [DiscVideo] = []
    func discVideos() async throws -> [DiscVideo] { discVideoCatalog }
    #endif
    var providesSongTap = false
    var songTapActive = false
    var songTapInstalls = 0
    private var songContinuation: AsyncStream<SongTapChunk>.Continuation?
    func installSongTap() -> AsyncStream<SongTapChunk>? {
        songTapInstalls += 1
        guard providesSongTap else { return nil }
        songTapActive = true
        return AsyncStream { songContinuation = $0 }
    }
    func removeSongTap() {
        songTapActive = false
        songContinuation?.finish()
        songContinuation = nil
    }
    var maximumPlaybackSpeed = 4.0
    var backgroundAudioEnabled = false
    func setBackgroundAudioEnabled(_ enabled: Bool) { backgroundAudioEnabled = enabled }
    let displayName = "spy"
    var status: VideoEngineStatus = .idle
    var statusAfterLoad: VideoEngineStatus = .ready
    var isPaused = false
    var preventsDisplaySleep = false
    var hasPresentedVideoFrame = false
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 0
    var furthestObservedPosition: TimeInterval = 0
    var audioTracks: [MediaTrack] = []
    var subtitleTracks: [MediaTrack] = []
    var onProgress: (@MainActor () -> Void)?
    var onFailure: (@MainActor (AppError) -> Void)?
    var onEnded: (@MainActor () -> Void)?
    var onTracksChanged: (@MainActor () -> Void)?
    var onProbedSourceFactsChanged: (@MainActor (EngineProbedSourceFacts) -> Void)?
    var onSubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    var onSecondarySubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    var loadCount = 0
    var stopCount = 0
    var preservedDisplayStops: [Bool] = []
    var drainTransportCount = 0
    var reloadAfterForegroundCount = 0
    var reloadError: AppError?
    var drainGate: PreCommitYieldGate?
    var failureDuringLoad: AppError?
    var cancelDuringLoad = false
    var lastLoadedRequest: PlaybackRequest?

    func load(request: PlaybackRequest, startPosition: TimeInterval) async {
        onLoad?()
        loadCount += 1
        lastLoadedRequest = request
        if let failureDuringLoad { status = .failed(failureDuringLoad) }
        else { status = statusAfterLoad }
        currentTime = startPosition
        furthestObservedPosition = max(furthestObservedPosition, startPosition)
        if cancelDuringLoad { withUnsafeCurrentTask { $0?.cancel() } }
    }

    func play() { isPaused = false }
    func pause() { isPaused = true }
    func reloadAfterForeground() async throws {
        reloadAfterForegroundCount += 1
        if let reloadError { throw reloadError }
        status = .ready
    }
    func seek(to seconds: TimeInterval) async {
        currentTime = seconds
        furthestObservedPosition = max(furthestObservedPosition, seconds)
    }
    func stop() {
        stop(preserveDisplayMode: false)
    }
    func stop(preserveDisplayMode: Bool) {
        stopCount += 1
        preservedDisplayStops.append(preserveDisplayMode)
        status = .idle
        duration = 0
    }
    func drainTransport() async {
        drainTransportCount += 1
        await drainGate?.suspend()
    }
    func selectAudioTrack(_ track: MediaTrack?) {}
    func selectSubtitleTrack(_ track: MediaTrack?) {}

    #if canImport(UIKit)
    func makeVideoOutputView() -> UIView { UIView() }
    #endif

    #if os(iOS)
    var pictureInPictureActive = false
    var onPresentationLayerChanged: (() -> Void)?
    #endif
}

#if os(iOS)
extension SpyVideoEngine: PictureInPicturePresentingEngine {
    func pictureInPicturePlayerLayer() -> AVPlayerLayer? { nil }
    func setPictureInPictureActive(_ active: Bool) { pictureInPictureActive = active }
    var continuesPlaybackInBackground: Bool { pictureInPictureActive }
    var externalPlaybackRouteName: String? { nil }
    func setNativeSubtitlesActive(_ active: Bool) {}
}
#endif

private final class PlaybackStoppedRecorder: @unchecked Sendable {
    struct Call {
        let position: TimeInterval
        let percent: Double
    }

    private let lock = NSLock()
    private var calls: [Call] = []

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls.count
    }

    var onlyCall: Call? {
        lock.lock()
        defer { lock.unlock() }
        XCTAssertEqual(calls.count, 1)
        return calls.first
    }

    func record(position: TimeInterval, percent: Double) {
        lock.lock()
        calls.append(Call(position: position, percent: percent))
        lock.unlock()
    }
}
#endif
