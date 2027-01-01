#if canImport(AVFoundation)
import CoreModels
import TraktService
import XCTest

@testable import FeaturePlayback

@MainActor
final class WatchProgressReporterTests: XCTestCase {

    private var retainedHosts: [SpyReporterHost] = []

    override func tearDown() {
        retainedHosts.removeAll()
        super.tearDown()
    }

    private func makeSUT(
        checkpointInterval: TimeInterval = 0, // loop off by default; tests call emitCheckpoint directly
        item: MediaItem = MediaItem(id: "item-1", title: "Ep", kind: .episode, runtime: 1_000),
        scrobblesLibraryItem: Bool = true,
        now: @escaping () -> Date = Date.init
    ) -> (WatchProgressReporter, SpyReporterHost, RecordingProvider, RecordingScrobbler, CheckpointRecorder) {
        let host = SpyReporterHost()
        host.request = PlaybackRequest(
            item: item,
            streamURL: URL(string: "https://example.test/a.m3u8")!,
            playSessionID: "session-1"
        )
        host.engineDuration = 1_000
        retainedHosts.append(host)
        let provider = RecordingProvider()
        let scrobbler = RecordingScrobbler()
        let recorder = CheckpointRecorder()
        let sut = WatchProgressReporter(
            host: host,
            provider: provider,
            itemID: "item-1",
            scrobbler: scrobbler,
            checkpointInterval: checkpointInterval,
            scrobblesLibraryItem: scrobblesLibraryItem,
            onCheckpoint: { position, percent in recorder.record(position: position, percent: percent) },
            onTrackerPlayback: { recorder.record(sample: $0) },
            now: now
        )
        return (sut, host, provider, scrobbler, recorder)
    }

    // MARK: helpers

    func testLeavingAnOldPausedPlayerKeepsProgressFromAnotherDevice() async {
        let clock = TestClock()
        let (sut, host, provider, scrobbler, checkpoints) = makeSUT(now: { clock.now })
        provider.trackerWatchHistory?.setEnabled(false)
        host.engineCurrentTime = 500
        host.resumePosition = 500
        await sut.reportStart(isPaused: false, positionOverride: 0)
        await sut.report(event: .pause, isPaused: true)
        await provider.setLastPlayedAt(clock.now.addingTimeInterval(3_600))
        clock.now += 7_200

        await sut.report(event: .stop, isPaused: true)

        let events = await provider.events
        let releases = await provider.releases
        let calls = await scrobbler.calls
        XCTAssertTrue(sut.wasPlayedElsewhere)
        XCTAssertEqual(events.map(\.event), [.start, .pause])
        XCTAssertEqual(releases, ["item-1:session-1"])
        XCTAssertEqual(calls.map(\.event), [.start, .pause])
        XCTAssertTrue(checkpoints.samples.isEmpty)
    }

    func testLongPauseKeepsCheckingInAndStillSavesOnExit() async {
        let clock = TestClock()
        let (sut, host, provider, _, _) = makeSUT(now: { clock.now })
        provider.trackerWatchHistory?.setEnabled(false)
        host.engineCurrentTime = 500
        host.resumePosition = 500
        await sut.reportStart(isPaused: false, positionOverride: 0)
        host.engineIsPaused = true
        await sut.report(event: .pause, isPaused: true)
        await provider.setResumePosition(500)
        for _ in 0..<3 {
            clock.now += 60
            await sut.checkInWhilePaused()?.value
            await provider.setLastPlayedAt(clock.now)
        }
        await sut.report(event: .stop, isPaused: true)

        let events = await provider.events.map(\.event)
        XCTAssertEqual(events, [.start, .pause, .pause, .pause, .pause, .stop])
        XCTAssertFalse(sut.wasPlayedElsewhere)
    }

    func testPausedCheckInNeverOverwritesProgressFromAnotherDevice() async {
        let (sut, host, provider, _, _) = makeSUT()
        provider.trackerWatchHistory?.setEnabled(false)
        host.engineCurrentTime = 500
        host.resumePosition = 500
        await sut.reportStart(isPaused: false, positionOverride: 0)
        host.engineIsPaused = true
        await sut.report(event: .pause, isPaused: true)
        await provider.setResumePosition(530)
        await sut.checkInWhilePaused()?.value
        await sut.report(event: .stop, isPaused: true)

        let events = await provider.events.map(\.event)
        XCTAssertEqual(events, [.start, .pause])
        XCTAssertTrue(sut.wasPlayedElsewhere)
    }

    func testResumingDuringAPausedCheckInKeepsSavingProgress() async {
        let (sut, host, provider, _, _) = makeSUT()
        provider.trackerWatchHistory?.setEnabled(false)
        host.engineCurrentTime = 500
        host.resumePosition = 500
        await sut.reportStart(isPaused: false, positionOverride: 0)
        host.engineIsPaused = true
        await sut.report(event: .pause, isPaused: true)
        await provider.setResumePosition(530)
        await provider.setDuringItemLookup { @MainActor in
            host.engineIsPaused = false
            sut.reportStateChange(paused: false)
        }
        await sut.checkInWhilePaused()?.value
        host.engineCurrentTime = 510
        await sut.report(event: .stop, isPaused: true)

        XCTAssertFalse(sut.wasPlayedElsewhere)
        let events = await provider.events.map(\.event)
        XCTAssertEqual(events, [.start, .pause, .unpause, .stop])
    }

    func testPausedCheckInSkipsWhatTheServerDidNotSave() async {
        for (saved, expected) in [(nil, 0), (490.0, 0), (497.0, 1)] as [(TimeInterval?, Int)] {
            let (sut, host, provider, _, _) = makeSUT()
            provider.trackerWatchHistory?.setEnabled(false)
            host.engineCurrentTime = 500
            host.resumePosition = 500
            await sut.reportStart(isPaused: false, positionOverride: 0)
            host.engineIsPaused = true
            await sut.report(event: .pause, isPaused: true)
            await provider.setResumePosition(saved)
            await sut.checkInWhilePaused()?.value
            let events = await provider.events
            XCTAssertEqual(events.count, 2 + expected)
            XCTAssertFalse(sut.wasPlayedElsewhere)
        }
    }

    func testLeavingAPausedPlayerStillSavesWhenNothingElsePlayed() async {
        for (idle, lastPlayed) in [(7_200.0, 1.0), (7_200.0, nil), (30.0, 25.0)] {
            let clock = TestClock()
            let (sut, host, provider, _, checkpoints) = makeSUT(now: { clock.now })
            provider.trackerWatchHistory?.setEnabled(false)
            host.engineCurrentTime = 500
            await sut.reportStart(isPaused: false, positionOverride: 0)
            await sut.report(event: .pause, isPaused: true)
            await provider.setLastPlayedAt(lastPlayed.map { clock.now.addingTimeInterval($0) })
            clock.now += idle

            await sut.report(event: .stop, isPaused: true)

            let events = await provider.events
            XCTAssertEqual(events.map(\.event), [.start, .pause, .stop])
            XCTAssertFalse(sut.wasPlayedElsewhere)
            XCTAssertEqual(checkpoints.samples.map(\.isFinal), [true])
        }
    }

    func testMovingThePositionAfterReturningSavesIt() async {
        let clock = TestClock()
        let (sut, host, provider, _, _) = makeSUT(now: { clock.now })
        provider.trackerWatchHistory?.setEnabled(false)
        host.engineCurrentTime = 500
        await sut.reportStart(isPaused: false, positionOverride: 0)
        await sut.report(event: .pause, isPaused: true)
        await provider.setLastPlayedAt(clock.now.addingTimeInterval(3_600))
        clock.now += 7_200
        host.engineCurrentTime = 800

        await sut.report(event: .stop, isPaused: true)

        let events = await provider.events
        XCTAssertEqual(events.map(\.position), [0, 500, 800])
    }

    func testReopenedPausedStreamStaysSilentUntilTheViewerResumes() async {
        let clock = TestClock()
        let (sut, host, provider, _, checkpoints) = makeSUT(now: { clock.now })
        provider.trackerWatchHistory?.setEnabled(false)
        host.engineCurrentTime = 500
        host.resumePosition = 500
        await sut.reportStart(isPaused: false, positionOverride: 0)
        await sut.report(event: .pause, isPaused: true)
        await provider.setLastPlayedAt(clock.now.addingTimeInterval(3_600))
        clock.now += 7_200
        await sut.finishSession(position: 500, duration: 1_000, scrobble: false)?.value

        sut.beginSession()
        await sut.reportStart(isPaused: true, positionOverride: 500)
        sut.checkpointNow()
        var events = await provider.events
        XCTAssertEqual(events.map(\.event), [.start, .pause])
        XCTAssertTrue(checkpoints.positions.isEmpty)

        sut.reportStateChange(paused: false)
        await sut.report(event: .stop, isPaused: true)
        events = await provider.events
        XCTAssertEqual(events.map(\.event), [.start, .pause, .start, .stop])
        XCTAssertFalse(sut.wasPlayedElsewhere)
    }

    private final class TestClock { var now = Date(timeIntervalSince1970: 1_000_000) }

    func testTrackerOnlyVideoScrobblesAndReleasesWithoutAnySourceTimeline() async {
        let (sut, host, provider, scrobbler, checkpoints) = makeSUT()
        provider.trackerWatchHistory?.setEnabled(true)
        host.engineCurrentTime = 500
        host.resumePosition = 500
        await sut.reportStart(isPaused: false, positionOverride: 0)
        await sut.report(event: .pause, isPaused: true)
        await sut.report(event: .unpause, isPaused: false)
        await sut.report(event: .progress, isPaused: false)
        sut.emitCheckpoint()
        await sut.report(event: .stop, isPaused: true)
        let events = await provider.events
        let releases = await provider.releases
        let calls = await scrobbler.calls
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(releases, ["item-1:session-1"])
        XCTAssertEqual(calls.map(\.event), [.start, .pause, .unpause, .progress, .stop])
        XCTAssertEqual(checkpoints.samples.map(\.isFinal), [false, true])
    }

    func testQueuedSourceEventsRespectBothCaptureAndDispatchPolicy() async {
        let (sut, _, provider, scrobbler, _) = makeSUT()
        await provider.hold(.start)
        let start = Task { await sut.reportStart(isPaused: false, positionOverride: 0) }
        await provider.waitUntilHeld()
        sut.reportStateChange(paused: true)
        provider.trackerWatchHistory?.setEnabled(true)
        sut.reportStateChange(paused: false)
        await provider.release()
        await start.value
        await sut.report(event: .stop, isPaused: true)
        let events = await provider.events
        let calls = await scrobbler.calls
        XCTAssertEqual(events.map(\.event), [.start])
        XCTAssertEqual(calls.map(\.event), [.start, .pause, .unpause, .stop])
    }

    func testTrackerSamplesRequireActualEngineDurationNotMetadata() async {
        let (sut, host, _, _, recorder) = makeSUT()
        host.engineDuration = 0
        host.resumePosition = 950
        await sut.reportStart(isPaused: false, positionOverride: 0)
        sut.emitCheckpoint()
        await sut.report(event: .stop, isPaused: true, positionOverride: 950, durationOverride: 1_000)
        XCTAssertTrue(recorder.samples.isEmpty)
        XCTAssertEqual(recorder.positions, [950])
    }

    func testOnlyEngineDurationIsBoundToCurrentNetworkFile() async throws {
        let (sut, host, provider, _, _) = makeSUT(item: .init(id: "item-1", title: "Movie", kind: .movie, runtime: 600))
        host.request?.playbackSource = .networkFile(try NetworkFileLocator(
            accountID: "share", sourceID: "share", credentialRevision: .init(), relativePath: "movie.mkv",
            representation: .init(size: 100, identity: .init(kind: .strongETag, value: "\"cut\""), consistency: .changeDetecting)
        ))
        host.request?.sourceMetadata = .init(sourceRevision: "original")
        host.engineDuration = 0
        await sut.report(event: .pause, isPaused: true)
        host.engineDuration = 596.48
        await sut.report(event: .pause, isPaused: true)
        host.engineDuration = 0
        await sut.report(event: .pause, isPaused: true, durationOverride: 600)
        host.request?.sourceMetadata?.sourceRevision = "replacement"
        await sut.report(event: .stop, isPaused: true, durationOverride: 600)
        let events = await provider.events
        XCTAssertEqual(events.map(\.duration), [600, 596.48, 596.48, 600])
        XCTAssertEqual(events.map(\.measuredFileRevision), [nil, "original", "original", nil])
    }

    func testTrackerViewingIdentitySurvivesEngineHandoffAndFinalClockTeardown() async throws {
        let (sut, host, _, _, recorder) = makeSUT()
        await sut.reportStart(isPaused: false, positionOverride: 0)
        host.resumePosition = 800
        sut.emitCheckpoint()
        await sut.finishSession(position: 800, duration: 1_000, scrobble: false)?.value
        XCTAssertEqual(recorder.samples.count, 1)
        sut.beginSession()
        host.request?.playSessionID = "replacement"
        await sut.reportStart(isPaused: false, positionOverride: 800)
        host.engineDuration = 0
        await sut.report(event: .stop, isPaused: true, positionOverride: 900, durationOverride: 2_000)
        await sut.report(event: .stop, isPaused: true, positionOverride: 900)
        let samples = recorder.samples
        XCTAssertEqual(samples.count, 2)
        XCTAssertEqual(Set(samples.map(\.sessionID)).count, 1)
        XCTAssertEqual(Set(samples.map(\.startedAt)).count, 1)
        XCTAssertEqual(samples.map(\.duration), [1_000, 1_000])
        XCTAssertEqual(samples.map(\.isFinal), [false, true])
        XCTAssertEqual(samples.map(\.isComplete), [false, true])
    }

    func testNewPlayerCreatesDistinctViewingIdentity() async throws {
        var samples: [TrackerPlaybackSample] = []
        for _ in 0..<2 {
            let (sut, _, _, _, recorder) = makeSUT()
            await sut.reportStart(isPaused: false, positionOverride: 0)
            await sut.report(event: .stop, isPaused: true, positionOverride: 900)
            samples += recorder.samples
        }
        XCTAssertEqual(samples.count, 2)
        XCTAssertEqual(Set(samples.map(\.sessionID)).count, 2)
    }

    private func waitForEvents(
        _ provider: RecordingProvider,
        count: Int,
        timeout: TimeInterval = 2.0
    ) async -> [RecordingProvider.Reported] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let events = await provider.events
            if events.count >= count { return events }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return await provider.events
    }

    // MARK: report + scrobble fan-out

    func testOriginalTrailerClassificationSurvivesUnmarkedPlaybackMetadata() async {
        let (sut, host, provider, scrobbler, recorder) = makeSUT(scrobblesLibraryItem: false)
        await sut.reportStart(isPaused: false, positionOverride: 0)
        host.resumePosition = 120
        sut.checkpointNow()
        await sut.finishSession(position: 120, duration: 1_000)?.value
        let events = await provider.events
        let calls = await scrobbler.calls
        XCTAssertEqual(events.map(\.event), [.start, .stop])
        XCTAssertEqual(events.last?.position, 120)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(recorder.positions, [120])
        XCTAssertTrue(recorder.samples.isEmpty)
    }

    func testBriefPlaybackStillSavesProgressIndependentlyOfHomeEligibility() async {
        let (sut, host, provider, scrobbler, recorder) = makeSUT()
        await sut.reportStart(isPaused: false, positionOverride: 0)
        for position in [2.0, 10, 30, 59.999] {
            host.engineCurrentTime = position
            host.resumePosition = position
            await sut.report(event: .progress, isPaused: false)
            await sut.report(event: .pause, isPaused: true)
            await sut.report(event: .unpause, isPaused: false)
            sut.checkpointNow()
        }
        await sut.finishSession(position: 59.999, duration: 1_000)?.value
        let events = await provider.events
        XCTAssertEqual(events.first?.event, .start)
        XCTAssertEqual(events.last?.event, .stop, "Server cleanup must still run.")
        XCTAssertEqual(events.last?.position, 59.999)
        let scrobbles = await scrobbler.calls
        XCTAssertFalse(scrobbles.isEmpty)
        XCTAssertEqual(recorder.positions, [2, 10, 30, 59.999])
    }

    func testReportingContinuesAcrossHomeAdmissionThreshold() async {
        let (sut, host, provider, scrobbler, recorder) = makeSUT()
        await sut.reportStart(isPaused: false, positionOverride: 0)
        host.engineCurrentTime = 60
        host.resumePosition = 60
        await sut.report(event: .progress, isPaused: false)
        sut.checkpointNow()
        host.engineCurrentTime = 61
        await sut.report(event: .progress, isPaused: false)
        await sut.finishSession(position: 61, duration: 1_000)?.value
        let events = await provider.events
        let scrobbles = await scrobbler.calls
        XCTAssertEqual(events.map(\.position), [0, 60, 61, 61])
        XCTAssertEqual(scrobbles.map(\.event), [.start, .progress, .progress, .stop])
        XCTAssertEqual(recorder.positions, [60])
    }

    func testExistingShortResumeIsNotClearedByThreshold() async {
        let (sut, host, provider, _, recorder) = makeSUT(
            item: MediaItem(id: "item-1", title: "Movie", kind: .movie, resumePosition: 15)
        )
        await sut.reportStart(isPaused: false, positionOverride: 15)
        host.engineCurrentTime = 20
        host.resumePosition = 20
        sut.checkpointNow()
        await sut.finishSession(position: 20, duration: 1_000)?.value
        let events = await provider.events
        XCTAssertEqual(events.map(\.position), [15, 20])
        XCTAssertEqual(recorder.positions, [20])
    }

    func testExtrasRetainOwnProgressButNeverReportParentIdentity() async {
        let items = [
            MediaItem(id: "item-1", title: "Movie", kind: .movie, isTrailer: true, resumePosition: 90),
            MediaItem(id: "item-1", title: "Featurette", kind: .movie, isExtra: true, resumePosition: 90),
            MediaItem.youTubeTrailer(videoID: "abcdefghijk", title: "Movie")
        ]
        for item in items {
            let (sut, host, provider, scrobbler, recorder) = makeSUT(item: item)
            host.engineCurrentTime = 1_000
            host.resumePosition = 1_000
            await sut.reportStart(isPaused: false, positionOverride: 0)
            await sut.report(event: .progress, isPaused: false)
            await sut.report(event: .pause, isPaused: true)
            sut.checkpointNow()
            await sut.finishSession(position: 1_000, duration: 1_000)?.value
            let events = await provider.events
            let scrobbles = await scrobbler.calls
            XCTAssertEqual(events.map(\.event), [.start, .progress, .pause, .stop])
            XCTAssertEqual(events.last?.position, 1_000)
            XCTAssertTrue(scrobbles.isEmpty)
            XCTAssertEqual(recorder.positions, [1_000])
            XCTAssertTrue(recorder.samples.isEmpty)
        }
    }

    func testPausedOrSuspendedHeartbeatCannotOverwriteResumeWithZero() async {
        let (sut, host, provider, scrobbler, _) = makeSUT()
        host.engineCurrentTime = 4780.41
        await sut.report(event: .pause, isPaused: true)
        host.engineCurrentTime = 0.07
        host.engineIsPaused = true
        sut.reportProgress()
        await Task.yield()
        let events = await provider.events
        XCTAssertEqual(events.map(\.event), [.pause])
        XCTAssertEqual(events.first?.position, 4780.41)
        let scrobbles = await scrobbler.calls
        XCTAssertEqual(scrobbles.map(\.event), [.pause])
    }


    func testLibraryChannelRequestSuppressesEveryOrdinaryMutationIncludingStop() async {
        let (sut, host, provider, scrobbler, recorder) = makeSUT()
        host.request?.suppressOrdinaryWatchReporting = true
        host.engineCurrentTime = 950
        host.resumePosition = 950
        await sut.reportStart(isPaused: false, positionOverride: 950)
        await sut.report(event: .progress, isPaused: false)
        await sut.report(event: .pause, isPaused: true)
        await sut.report(event: .stop, isPaused: true, positionOverride: 950)
        sut.checkpointNow()
        let events = await provider.events
        let scrobbles = await scrobbler.calls
        XCTAssertTrue(events.isEmpty)
        XCTAssertTrue(scrobbles.isEmpty)
        XCTAssertTrue(recorder.positions.isEmpty)
        XCTAssertTrue(recorder.samples.isEmpty)
    }

    func testReportSendsToProviderAndScrobbler() async {
        let (sut, host, provider, scrobbler, _) = makeSUT()
        host.engineCurrentTime = 500
        await sut.report(event: .progress, isPaused: false)
        let events = await provider.events
        XCTAssertEqual(events.map(\.event), [.progress])
        XCTAssertEqual(events.first?.position, 500)
        let scrobbles = await scrobbler.calls
        XCTAssertEqual(scrobbles.map(\.event), [.progress])
        XCTAssertEqual(scrobbles.first?.progress ?? -1, 50, accuracy: 0.001) // 500/1000
    }

    func testReportHonorsPositionOverrideForScrobblePercent() async {
        let (sut, _, _, scrobbler, _) = makeSUT()
        await sut.report(event: .stop, isPaused: true, positionOverride: 900)
        let scrobbles = await scrobbler.calls
        XCTAssertEqual(scrobbles.first?.progress ?? -1, 90, accuracy: 0.001)
    }

    func testStopUsesCapturedDurationAfterEngineTeardown() async {
        for runtime: TimeInterval? in [nil, 2_000] {
            let (sut, host, provider, scrobbler, _) = makeSUT(
                item: MediaItem(id: "item-1", title: "Ep", kind: .episode, runtime: runtime)
            )
            host.engineDuration = 0
            await sut.report(event: .stop, isPaused: true, positionOverride: 950, durationOverride: 1_000)
            let events = await provider.events
            let calls = await scrobbler.calls
            XCTAssertEqual(events.last?.duration, 1_000)
            XCTAssertEqual(calls.last?.progress, 95)
        }
    }

    func testReportCapturesPercentBeforeProviderSuspends() async {
        let (sut, host, provider, scrobbler, _) = makeSUT()
        host.engineCurrentTime = 950
        await provider.hold(.progress)
        let report = Task { await sut.report(event: .progress, isPaused: false) }
        await provider.waitUntilHeld()
        host.engineCurrentTime = 0
        host.engineDuration = 0
        host.request = nil
        await provider.release()
        await report.value
        let calls = await scrobbler.calls
        XCTAssertEqual(calls.last?.progress, 95)
    }

    func testStopDrainsEarlierProgressAndRejectsLateEvents() async {
        let (sut, host, provider, _, _) = makeSUT()
        await sut.reportStart(isPaused: false, positionOverride: 0)
        host.engineCurrentTime = 950
        await provider.hold(.progress)
        sut.reportProgress()
        await provider.waitUntilHeld()
        sut.cancel()
        let stop = Task {
            await sut.report(event: .stop, isPaused: true, positionOverride: 950, durationOverride: 1_000)
        }
        await Task.yield()
        sut.reportStateChange(paused: false)
        sut.reportProgress()
        await provider.release()
        await stop.value
        await sut.report(event: .progress, isPaused: false)
        await sut.report(event: .stop, isPaused: true)
        let events = await provider.events
        XCTAssertEqual(events.map(\.event), [.start, .progress, .stop])
        XCTAssertEqual(events.last?.position, 950)
    }

    func testStopWhileStartIsSuspendedCannotBeFollowedByDeferredPause() async {
        let (sut, _, provider, _, _) = makeSUT()
        await provider.hold(.start)
        let start = Task { await sut.reportStart(isPaused: false, positionOverride: 0) }
        await provider.waitUntilHeld()
        sut.reportStateChange(paused: true)
        sut.cancel()
        let stop = Task { await sut.report(event: .stop, isPaused: true, positionOverride: 950) }
        await Task.yield()
        await provider.release()
        await start.value
        await stop.value
        let events = await provider.events
        XCTAssertEqual(events.first?.event, .start)
        XCTAssertEqual(events.last?.event, .stop)
        XCTAssertEqual(events.filter { $0.event == .stop }.count, 1)
    }

    func testReplacementDefersStateUntilItsOwnStartAndKeepsQueuedIdentity() async {
        let (sut, host, provider, _, _) = makeSUT()
        await sut.reportStart(isPaused: false, positionOverride: 0)
        host.engineCurrentTime = 300
        await provider.hold(.progress)
        sut.reportProgress()
        await provider.waitUntilHeld()
        let outgoing = sut.finishSession(position: 300, duration: 1_000, scrobble: false)
        host.request?.playSessionID = "session-2"
        sut.beginSession()
        host.engineCurrentTime = 400
        sut.reportStateChange(paused: true)
        let replacement = Task { await sut.reportStart(isPaused: false, positionOverride: 400) }
        await Task.yield()
        await provider.release()
        await outgoing?.value
        await replacement.value
        let events = await provider.events
        XCTAssertEqual(events.map(\.event), [.start, .progress, .stop, .start, .pause])
        XCTAssertEqual(events.map(\.sessionID), ["session-1", "session-1", "session-1", "session-2", "session-2"])
        XCTAssertEqual(events[1].position, 300)
    }

    func testCancelledCallerCannotCancelFinalReport() async {
        let (sut, _, provider, _, _) = makeSUT()
        await sut.reportStart(isPaused: false, positionOverride: 0)
        await provider.hold(.stop)
        let stop = Task {
            await sut.report(event: .stop, isPaused: true, positionOverride: 950, durationOverride: 1_000)
        }
        await provider.waitUntilHeld()
        stop.cancel()
        await provider.release()
        await stop.value
        let events = await provider.events
        XCTAssertEqual(events.map(\.event), [.start, .stop])
        XCTAssertEqual(events.last?.duration, 1_000)
    }

    func testSlowStartKeepsOnlyTheLatestPendingHeartbeat() async {
        let (sut, host, provider, scrobbler, _) = makeSUT()
        await provider.hold(.start)
        let start = Task { await sut.reportStart(isPaused: false, positionOverride: 0) }
        await provider.waitUntilHeld()
        for position in 1...1_000 {
            host.engineCurrentTime = Double(position)
            sut.reportProgress()
        }
        await provider.release()
        await start.value
        _ = await waitForEvents(provider, count: 2)
        await sut.report(event: .pause, isPaused: true)
        let events = await provider.events
        let calls = await scrobbler.calls
        XCTAssertEqual(events.map(\.event), [.start, .progress, .pause])
        XCTAssertEqual(events.filter { $0.event == .progress }.map(\.position), [1_000])
        XCTAssertEqual(calls.filter { $0.event == .progress }.map(\.progress), [100])
    }

    func testStopDropsUnsentHeartbeatsButDrainsTheInFlightReport() async {
        let (sut, host, provider, scrobbler, _) = makeSUT()
        await sut.reportStart(isPaused: false, positionOverride: 0)
        host.engineCurrentTime = 10
        await provider.hold(.progress)
        sut.reportProgress()
        await provider.waitUntilHeld()
        for position in 11...1_000 {
            host.engineCurrentTime = Double(position)
            sut.reportProgress()
        }
        let stop = sut.finishSession(position: 1_000, duration: 1_000)
        await provider.release()
        await stop?.value
        let events = await provider.events
        let calls = await scrobbler.calls
        XCTAssertEqual(events.map(\.event), [.start, .progress, .stop])
        XCTAssertEqual(events.map(\.position), [0, 10, 1_000])
        XCTAssertEqual(calls.map(\.event), [.start, .progress, .stop])
        XCTAssertEqual(calls.last?.progress, 100)
    }

    func testStateChangesSupersedeQueuedHeartbeatsWithoutReorderingLifecycle() async {
        let (sut, host, provider, _, _) = makeSUT()
        await provider.hold(.start)
        let start = Task { await sut.reportStart(isPaused: false, positionOverride: 0) }
        await provider.waitUntilHeld()
        host.engineCurrentTime = 10
        sut.reportProgress()
        sut.reportStateChange(paused: true)
        sut.reportStateChange(paused: false)
        host.engineCurrentTime = 20
        sut.reportProgress()
        let stop = sut.finishSession(position: 20, duration: 1_000)
        await provider.release()
        await start.value
        await stop?.value
        let events = await provider.events
        XCTAssertEqual(events.map(\.event), [.start, .pause, .unpause, .stop])
        XCTAssertEqual(events.map(\.position), [0, 10, 10, 20])
    }

    // MARK: defer-until-started

    func testStateChangeBeforeStartIsDeferredThenFlushedWhenDifferent() async {
        let (sut, _, provider, _, _) = makeSUT()
        sut.reportStateChange(paused: true)
        await Task.yield()
        var events = await provider.events
        XCTAssertTrue(events.isEmpty, "a state change before start must be deferred")

        await sut.reportStart(isPaused: false, positionOverride: 0)
        events = await provider.events
        XCTAssertEqual(events.map(\.event), [.start, .pause])
    }

    func testDeferredStateMatchingStartIsNotReplayed() async {
        let (sut, _, provider, _, _) = makeSUT()
        sut.reportStateChange(paused: true)
        await sut.reportStart(isPaused: true, positionOverride: 0)
        let events = await provider.events
        XCTAssertEqual(events.map(\.event), [.start], "a deferred state equal to the start state isn't replayed")
    }

    func testStateChangeAfterStartReportsImmediately() async {
        let (sut, _, provider, _, _) = makeSUT()
        await sut.reportStart(isPaused: false, positionOverride: 0)
        sut.reportStateChange(paused: true)
        let events = await waitForEvents(provider, count: 2)
        XCTAssertEqual(events.map(\.event), [.start, .pause])
    }

    // MARK: checkpoint dedup + guards

    func testCheckpointFiresOnForwardProgressAndDedupes() async {
        let (sut, host, _, _, recorder) = makeSUT()
        sut.startCheckpointLoop(seedPosition: 100) // seed, loop off (interval 0)
        host.resumePosition = 100
        sut.emitCheckpoint()
        XCTAssertEqual(recorder.positions, [], "no forward progress past the seed → no checkpoint")

        host.resumePosition = 250
        sut.emitCheckpoint()
        XCTAssertEqual(recorder.positions, [250], "forward progress fires one checkpoint")

        sut.emitCheckpoint() // same position again
        XCTAssertEqual(recorder.positions, [250], "same position must not re-enqueue (dedup)")

        host.resumePosition = 250.5 // sub-1s advance
        sut.emitCheckpoint()
        XCTAssertEqual(recorder.positions, [250], "a sub-1s advance is below the dedup threshold")
    }

    func testCheckpointSuppressedWhilePausedUnlessForced() async {
        let (sut, host, _, _, recorder) = makeSUT()
        sut.startCheckpointLoop(seedPosition: 0)
        host.resumePosition = 300
        host.engineIsPaused = true
        sut.emitCheckpoint() // includingPaused defaults false
        XCTAssertEqual(recorder.positions, [], "a paused player must not checkpoint on the timer path")

        sut.checkpointNow() // includingPaused = true
        XCTAssertEqual(recorder.positions, [300], "an explicit checkpoint (background) fires even while paused")
    }

    func testCheckpointNoOpWithoutRequest() async {
        let (sut, host, _, _, recorder) = makeSUT()
        host.request = nil
        host.resumePosition = 400
        sut.checkpointNow()
        XCTAssertEqual(recorder.positions, [], "no active request → no checkpoint")
    }
}

// MARK: - Spies

@MainActor
private final class SpyReporterHost: WatchProgressReporterHost {
    var engineCurrentTime: TimeInterval = 0
    var engineDuration: TimeInterval = 0
    var engineIsPaused = false
    var controlsDuration: TimeInterval = 0
    var request: PlaybackRequest?
    var resumePosition: TimeInterval = 0

    var reporterEngineCurrentTime: TimeInterval { engineCurrentTime }
    var reporterEngineDuration: TimeInterval { engineDuration }
    var reporterEngineIsPaused: Bool { engineIsPaused }
    var reporterControlsDuration: TimeInterval { controlsDuration }
    var reporterRequest: PlaybackRequest? { request }
    var reporterResumePosition: TimeInterval { resumePosition }
}

private actor RecordingProvider: VideoPlaybackSessionReleasing, RemotePlaybackControlling {
    func receiveRemoteCommands(for playback: RemotePlayback) async throws {}
    struct Reported {
        let event: PlaybackEvent
        let position: TimeInterval
        let isPaused: Bool
        let duration: TimeInterval?
        let measuredFileRevision: String?
        let sessionID: String?
    }
    private(set) var events: [Reported] = []
    nonisolated let trackerWatchHistory: TrackerWatchHistory? = TrackerWatchHistory()
    private(set) var releases: [String] = []
    func releaseVideoPlaybackSession(itemID: String, sessionID: String) {
        releases.append("\(itemID):\(sessionID)")
    }
    private var heldEvent: PlaybackEvent?
    private var continuation: CheckedContinuation<Void, Never>?

    func hold(_ event: PlaybackEvent) { heldEvent = event }
    func waitUntilHeld() async {
        let deadline = ContinuousClock.now + .seconds(2)
        while continuation == nil, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertNotNil(continuation)
    }
    func release() { continuation?.resume(); continuation = nil }

    nonisolated let kind: ProviderKind = .jellyfin
    nonisolated let session = UserSession(
        server: MediaServer(
            id: "s", name: "S",
            baseURL: URL(string: "https://example.test")!, provider: .jellyfin
        ),
        userID: "u", userName: "U", deviceID: "d", accessToken: "t"
    )

    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {
        if heldEvent == event {
            heldEvent = nil
            await withCheckedContinuation { continuation = $0 }
        }
        try Task.checkCancellation()
        events.append(Reported(
            event: event, position: progress.positionSeconds,
            isPaused: progress.isPaused, duration: progress.durationSeconds,
            measuredFileRevision: progress.measuredFileRevision, sessionID: progress.playSessionID
        ))
    }

    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    private var lastPlayedAt: Date?
    private var resumePosition: TimeInterval?
    func setResumePosition(_ position: TimeInterval?) { resumePosition = position }
    func setLastPlayedAt(_ date: Date?) { lastPlayedAt = date }
    private var duringItemLookup: (@MainActor @Sendable () -> Void)?
    func setDuringItemLookup(_ action: @escaping @MainActor @Sendable () -> Void) { duringItemLookup = action }
    func item(id: String) async throws -> MediaItem {
        await duringItemLookup?()
        return MediaItem(id: id, title: "", kind: .movie, resumePosition: resumePosition, lastPlayedAt: lastPlayedAt)
    }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: page.startIndex, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest {
        PlaybackRequest(item: MediaItem(id: itemID, title: "", kind: .movie), streamURL: URL(string: "https://example.test/a.m3u8")!)
    }
    func playbackInfo(for itemID: String, mediaSourceID: String?, forceTranscode: Bool) async throws -> PlaybackRequest {
        try await playbackInfo(for: itemID)
    }
    nonisolated func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

private actor RecordingScrobbler: TraktScrobbling {
    struct Call {
        let event: PlaybackEvent
        let progress: Double
    }
    private(set) var calls: [Call] = []

    func scrobble(item: MediaItem, progress: Double, event: PlaybackEvent) async {
        calls.append(Call(event: event, progress: progress))
    }
}

private final class CheckpointRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _positions: [TimeInterval] = []
    private var _samples: [TrackerPlaybackSample] = []
    var samples: [TrackerPlaybackSample] { lock.withLock { _samples } }
    func record(sample: TrackerPlaybackSample) { lock.withLock { _samples.append(sample) } }

    var positions: [TimeInterval] {
        lock.lock(); defer { lock.unlock() }
        return _positions
    }

    func record(position: TimeInterval, percent: Double) {
        lock.lock(); _positions.append(position); lock.unlock()
    }
}
#endif
