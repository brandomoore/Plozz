#if canImport(AVFoundation)
import CoreModels
import Foundation
import SwiftUI
import XCTest

@testable import FeaturePlayback

@MainActor
final class NextEpisodeCoordinatorTests: XCTestCase {

    private var retainedHosts: [SpyNextEpisodeHost] = []

    override func tearDown() {
        retainedHosts.removeAll()
        super.tearDown()
    }

    private func makeSUT(
        providerKind: ProviderKind = .plex,
        next: MediaItem? = MediaItem(id: "next-1", title: "Next", kind: .episode, runtime: 1_400),
        showUpNextCard: Bool = true,
        probe: (@Sendable (PlaybackRequest) async -> SourceDynamicRange?)? = nil
    ) -> (NextEpisodeCoordinator, SpyNextEpisodeHost, UpNextSpyEngine, UpNextRecordingProvider) {
        let engine = UpNextSpyEngine()
        let provider = UpNextRecordingProvider(kind: providerKind)
        let host = SpyNextEpisodeHost(engine: engine, provider: provider)
        host.nextEpisodeCandidate = next
        retainedHosts.append(host)
        var settings = PlaybackSettings.default
        settings.showUpNextCard = showUpNextCard
        let controls = PlayerControlsModel()
        let sut = NextEpisodeCoordinator(
            host: host,
            controls: controls,
            playbackSettings: settings,
            spoilerSettings: .default,
            engineFactory: EngineFactory(probeSourceDynamicRange: probe)
        )
        return (sut, host, engine, provider)
    }

    private func waitUntil(
        _ predicate: @escaping () -> Bool,
        timeout: TimeInterval = 2.0
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    private func prefetched(itemID: String, engineKind: PlaybackEngineKind = .native,
                            metadata: MediaSourceMetadata? = nil) -> PlayerViewModel.PrefetchedPlayback {
        let item = MediaItem(id: itemID, title: "N", kind: .episode)
        let request = PlaybackRequest(
            item: item,
            streamURL: URL(string: "https://example.test/\(itemID).m3u8")!,
            playSessionID: "session-\(itemID)",
            sourceMetadata: metadata
        )
        return PlayerViewModel.PrefetchedPlayback(itemID: itemID, request: request, engineKind: engineKind)
    }

    // MARK: - prefetch (one-shot, eager vs windowed)

    func testEagerPrefetchFiresOnceAndCaches() async {
        let (sut, host, _, _) = makeSUT(providerKind: .plex)
        host.resolveResult = prefetched(itemID: "next-1")
        sut.startNextEpisodePrefetch(trigger: "eager")
        await waitUntil { sut.prefetchedNext != nil }
        XCTAssertEqual(sut.prefetchedNext?.itemID, "next-1")
        XCTAssertEqual(host.resolveCallCount, 1)

        // One-shot: a second call must NOT re-resolve.
        sut.startNextEpisodePrefetch(trigger: "eager")
        await Task.yield()
        XCTAssertEqual(host.resolveCallCount, 1, "prefetch is one-shot per player")
    }

    func testFailedPrefetchDoesNotReArm() async {
        let (sut, host, _, _) = makeSUT(providerKind: .jellyfin)
        host.resolveError = TestError.boom
        sut.startNextEpisodePrefetch(trigger: "eager")
        await waitUntil { host.resolveCallCount == 1 }
        XCTAssertNil(sut.prefetchedNext)
        // A failed prefetch must not re-arm (would re-POST + orphan a Jellyfin session).
        sut.startNextEpisodePrefetch(trigger: "eager")
        await Task.yield()
        XCTAssertEqual(host.resolveCallCount, 1, "a failed prefetch must not re-arm")
    }

    func testWindowedPrefetchNoOpForIdempotentProvider() async {
        let (sut, host, engine, _) = makeSUT(providerKind: .plex)
        engine.duration = 100
        engine._currentTime = 50 // near end
        sut.maybeStartWindowedNextPrefetch()
        await Task.yield()
        XCTAssertEqual(host.resolveCallCount, 0, "idempotent providers use the eager path, never windowed")
    }

    func testWindowedPrefetchFiresWhenNearEndForJellyfin() async {
        let (sut, host, engine, _) = makeSUT(providerKind: .jellyfin)
        engine.duration = 100
        engine._currentTime = 50 // remaining 50 <= 90 lead
        host.resolveResult = prefetched(itemID: "next-1")
        sut.maybeStartWindowedNextPrefetch()
        await waitUntil { host.resolveCallCount == 1 }
        XCTAssertEqual(host.resolveCallCount, 1)
    }

    func testWindowedPrefetchNoOpWhenNotNearEnd() async {
        let (sut, host, engine, _) = makeSUT(providerKind: .jellyfin)
        engine.duration = 1_000
        engine._currentTime = 0 // remaining 1000 > 90, window closed
        sut.maybeStartWindowedNextPrefetch()
        await Task.yield()
        XCTAssertEqual(host.resolveCallCount, 0, "window closed → no prefetch")
    }

    func testSiloNeverOpensAnIdleSessionBeforeHandoff() async {
        let (sut, host, engine, provider) = makeSUT(providerKind: .silo)
        host.currentEngineKind = .plozzigen
        host.authoritativeRange = .dolbyVision
        host.resolveResult = prefetched(itemID: "next-1", engineKind: .plozzigen)
        engine.duration = 1_000
        for position in [900.0, 910, 955, 966, 999] {
            engine._currentTime = position
            sut.startNextEpisodePrefetch(trigger: "eager")
            sut.maybeStartWindowedNextPrefetch()
            await Task.yield()
        }
        let prepared = await sut.prepareHandoff(to: host.nextEpisodeCandidate!)
        XCTAssertNil(prepared, "Even HDR must resolve in the incoming player, not retain an idle Silo grant.")
        XCTAssertNil(sut.consumePrefetchedNext(matching: "next-1"))
        XCTAssertEqual(host.resolveCallCount, 0)
        XCTAssertEqual(engine.stopCount, 0)
        await sut.releaseOrphanedPrefetchIfNeeded()
        let stops = await provider.stopReports
        XCTAssertTrue(stops.isEmpty, "No speculative session was opened or orphaned.")
    }

    // MARK: - consume / release

    func testConsumePrefetchHitClearsAndReturns() async {
        let (sut, host, _, _) = makeSUT(providerKind: .plex)
        host.resolveResult = prefetched(itemID: "next-1")
        sut.startNextEpisodePrefetch(trigger: "eager")
        await waitUntil { sut.prefetchedNext != nil }

        let consumed = sut.consumePrefetchedNext(matching: "next-1")
        XCTAssertEqual(consumed?.itemID, "next-1")
        XCTAssertNil(sut.prefetchedNext, "a consumed prefetch is cleared so teardown can't release it")
        XCTAssertNil(sut.consumePrefetchedNext(matching: "next-1"), "second consume is a miss")
    }

    func testConsumePrefetchMissKeeps() async {
        let (sut, host, _, _) = makeSUT(providerKind: .plex)
        host.resolveResult = prefetched(itemID: "next-1")
        sut.startNextEpisodePrefetch(trigger: "eager")
        await waitUntil { sut.prefetchedNext != nil }

        XCTAssertNil(sut.consumePrefetchedNext(matching: "other"), "mismatched id → miss")
        XCTAssertNotNil(sut.prefetchedNext, "a miss must not clear the cached prefetch")
    }

    func testReleaseOrphanedPrefetchReportsStopForJellyfin() async {
        let (sut, host, _, provider) = makeSUT(providerKind: .jellyfin)
        host.resolveResult = prefetched(itemID: "next-1")
        sut.startNextEpisodePrefetch(trigger: "eager")
        await waitUntil { sut.prefetchedNext != nil }

        await sut.releaseOrphanedPrefetchIfNeeded()
        let reports = await provider.stopReports
        XCTAssertEqual(reports.count, 1, "a non-idempotent orphan is released with a .stop")
        XCTAssertNil(sut.prefetchedNext)
    }

    func testReleaseOrphanedPrefetchNoOpForIdempotentProvider() async {
        let (sut, host, _, provider) = makeSUT(providerKind: .plex)
        host.resolveResult = prefetched(itemID: "next-1")
        sut.startNextEpisodePrefetch(trigger: "eager")
        await waitUntil { sut.prefetchedNext != nil }

        await sut.releaseOrphanedPrefetchIfNeeded()
        let reports = await provider.stopReports
        XCTAssertEqual(reports.count, 0, "idempotent providers create no server session to release")
    }

    // MARK: - display-mode preservation

    func testPreviousAndArbitraryEpisodesPrepareTheSelectedRangeBeforeTeardown() async throws {
        for id in ["previous", "another-season"] {
            for range in [SourceDynamicRange.dolbyVision, .hdr10, .sdr, nil] {
                let (sut, host, engine, _) = makeSUT(
                    providerKind: .mediaShare, probe: { _ in range }
                )
                host.currentEngineKind = .plozzigen
                host.authoritativeRange = .dolbyVision
                host.resolveResult = prefetched(itemID: id, engineKind: .plozzigen)
                let selected = MediaItem(id: id, title: "Selected", kind: .episode)
                let prepared = await sut.prepareHandoff(to: selected)
                XCTAssertEqual(prepared?.itemID, id)
                XCTAssertEqual(prepared?.prefetchedDynamicRange, range)
                XCTAssertEqual(host.resolvedItemIDs, [id])
                XCTAssertEqual(engine.stopCount, 0, "Preparation must leave current display criteria intact.")
                XCTAssertEqual(sut.shouldPreserveDisplayMode(forNext: prepared), range == .dolbyVision)
            }
        }
    }

    func testPreparedNextIsReusedWithoutASecondResolveOrProbe() async {
        let (sut, host, _, _) = makeSUT(providerKind: .mediaShare, probe: { _ in .dolbyVision })
        host.currentEngineKind = .plozzigen
        host.authoritativeRange = .dolbyVision
        host.resolveResult = prefetched(itemID: "next-1", engineKind: .plozzigen)
        sut.startNextEpisodePrefetch(trigger: "test")
        await waitUntil { sut.prefetchedNext != nil }
        let prepared = await sut.prepareHandoff(to: host.nextEpisodeCandidate!)
        XCTAssertEqual(host.resolveCallCount, 1)
        XCTAssertEqual(prepared?.prefetchedDynamicRange, .dolbyVision)
        XCTAssertNil(sut.prefetchedNext)
        XCTAssertTrue(sut.shouldPreserveDisplayMode(forNext: prepared))
    }

    func testInFlightNextIsJoinedInsteadOfOpeningAnotherSession() async throws {
        let gate = HandoffProbeGate()
        let (sut, host, _, _) = makeSUT(providerKind: .jellyfin, probe: { _ in await gate.wait() })
        host.currentEngineKind = .plozzigen
        host.authoritativeRange = .dolbyVision
        host.resolveResult = prefetched(itemID: "next-1", engineKind: .plozzigen)
        sut.startNextEpisodePrefetch(trigger: "test")
        try await gate.waitUntilEntered()
        let selection = Task { await sut.prepareHandoff(to: host.nextEpisodeCandidate!) }
        await Task.yield()
        await gate.release()
        let prepared = await selection.value
        XCTAssertEqual(host.resolveCallCount, 1)
        XCTAssertEqual(prepared?.prefetchedDynamicRange, .dolbyVision)
        XCTAssertNil(sut.prefetchedNext)
    }

    func testChangedVersionDoesNotConsumeThePreviousVersionPrefetch() async {
        let (sut, host, _, provider) = makeSUT(providerKind: .jellyfin, probe: { _ in .dolbyVision })
        host.currentEngineKind = .plozzigen
        host.authoritativeRange = .dolbyVision
        host.resolveResult = prefetched(itemID: "next-1", engineKind: .plozzigen)
        sut.startNextEpisodePrefetch(trigger: "test")
        await waitUntil { sut.prefetchedNext != nil }
        var selected = host.nextEpisodeCandidate!
        selected.selectedVersionID = "alternate-file"
        let prepared = await sut.prepareHandoff(to: selected)
        XCTAssertNotNil(prepared)
        XCTAssertEqual(host.resolveCallCount, 2)
        XCTAssertEqual(host.resolvedVersionIDs, [nil, "alternate-file"])
        XCTAssertNotNil(sut.prefetchedNext, "The unadopted version remains owned until stop.")
        await sut.releaseOrphanedPrefetchIfNeeded()
        let stops = await provider.stopReports
        XCTAssertEqual(stops.count, 1)
    }

    func testManualFileChoiceDoesNotAdoptAnAutomaticDownloadForTheSameVersionID() async {
        let next = MediaItem(id: "next-1", title: "Next", kind: .episode, selectedVersionID: "uhd")
        let (sut, host, _, _) = makeSUT(next: next)
        host.resolveResult = prefetched(itemID: next.id, engineKind: .native)
        sut.startNextEpisodePrefetch(trigger: "test")
        await waitUntil { sut.prefetchedNext != nil }
        var manual = next
        manual.explicitVersionSelection = true
        let prepared = await sut.prepareHandoff(to: manual)
        XCTAssertNil(prepared, "A new player must resolve the explicit file, not adopt the automatic request.")
        await sut.releaseOrphanedPrefetchIfNeeded()
    }

    func testCancelledJoinReleasesTheInFlightNextSessionOnce() async throws {
        let gate = HandoffProbeGate()
        let (sut, host, _, provider) = makeSUT(providerKind: .jellyfin, probe: { _ in await gate.wait() })
        host.currentEngineKind = .plozzigen
        host.authoritativeRange = .dolbyVision
        host.resolveResult = prefetched(itemID: "next-1", engineKind: .plozzigen)
        sut.startNextEpisodePrefetch(trigger: "test")
        try await gate.waitUntilEntered()
        let selection = Task { await sut.prepareHandoff(to: host.nextEpisodeCandidate!) }
        await Task.yield()
        selection.cancel()
        await gate.release()
        let prepared = await selection.value
        XCTAssertNil(prepared)
        await sut.releaseOrphanedPrefetchIfNeeded()
        let stops = await provider.stopReports
        XCTAssertEqual(stops.map(\.playSessionID), ["session-next-1"])
    }

    func testNativeTargetSkipsProbeAndKeepsTheNormalDisplayReset() async {
        let (sut, host, _, _) = makeSUT(probe: { _ in
            XCTFail("Native target must not use the network-file engine probe.")
            return .dolbyVision
        })
        host.currentEngineKind = .plozzigen
        host.authoritativeRange = .dolbyVision
        host.resolveResult = prefetched(itemID: "previous", engineKind: .native)
        let prepared = await sut.prepareHandoff(to: MediaItem(id: "previous", title: "Previous", kind: .episode))
        XCTAssertEqual(prepared?.engineKind, .native)
        XCTAssertFalse(sut.shouldPreserveDisplayMode(forNext: prepared))
    }

    func testCancelledOnDemandProbeReleasesTheUnadoptedSession() async throws {
        let gate = HandoffProbeGate()
        let (sut, host, engine, provider) = makeSUT(providerKind: .jellyfin, probe: { _ in await gate.wait() })
        host.currentEngineKind = .plozzigen
        host.authoritativeRange = .dolbyVision
        host.resolveResult = prefetched(itemID: "previous", engineKind: .plozzigen)
        let selection = Task {
            await sut.prepareHandoff(to: MediaItem(id: "previous", title: "Previous", kind: .episode))
        }
        try await gate.waitUntilEntered()
        selection.cancel()
        await gate.release()
        let prepared = await selection.value
        XCTAssertNil(prepared)
        XCTAssertEqual(engine.stopCount, 0)
        let stops = await provider.stopReports
        XCTAssertEqual(stops.map(\.playSessionID), ["session-previous"])
        await sut.releaseOrphanedPrefetchIfNeeded()
        let finalStops = await provider.stopReports
        XCTAssertEqual(finalStops.count, 1)
    }

    func testSDROrNativePlaybackDoesNotAddAnOnDemandProbe() async {
        for kind in [PlaybackEngineKind.native, .plozzigen] {
            let (sut, host, _, _) = makeSUT()
            host.currentEngineKind = kind
            host.authoritativeRange = kind == .native ? .dolbyVision : .sdr
            let prepared = await sut.prepareHandoff(to: MediaItem(id: "previous", title: "Previous", kind: .episode))
            XCTAssertNil(prepared)
            XCTAssertEqual(host.resolveCallCount, 0)
        }
    }

    func testFailedPreparationRetainsNormalIncomingResolution() async {
        let (sut, host, engine, _) = makeSUT()
        host.currentEngineKind = .plozzigen
        host.authoritativeRange = .dolbyVision
        host.resolveError = TestError.boom
        let prepared = await sut.prepareHandoff(to: MediaItem(id: "previous", title: "Previous", kind: .episode))
        XCTAssertNil(prepared)
        XCTAssertFalse(sut.shouldPreserveDisplayMode(forNext: prepared))
        XCTAssertEqual(engine.stopCount, 0)
    }

    func testPreserveDisplayModeBothPlozzigenSameHDR() {
        let (sut, host, _, _) = makeSUT()
        host.authoritativeRange = .dolbyVision
        host.currentEngineKind = .plozzigen
        let next = prefetched(itemID: "n", engineKind: .plozzigen,
                              metadata: MediaSourceMetadata(video: .init(videoRangeType: "DOVI")))
        XCTAssertTrue(sut.shouldPreserveDisplayMode(forNext: next))
    }

    func testPreserveDisplayModeFalseOnNativeSide() {
        let (sut, host, _, _) = makeSUT()
        host.authoritativeRange = .dolbyVision
        host.currentEngineKind = .native // outgoing native → always full reset
        let next = prefetched(itemID: "n", engineKind: .plozzigen,
                              metadata: MediaSourceMetadata(video: .init(videoRangeType: "DOVI")))
        XCTAssertFalse(sut.shouldPreserveDisplayMode(forNext: next))
    }

    func testPreserveDisplayModeFalseOnModeMismatch() {
        let (sut, host, _, _) = makeSUT()
        host.authoritativeRange = .hdr10
        host.currentEngineKind = .plozzigen
        let next = prefetched(itemID: "n", engineKind: .plozzigen,
                              metadata: MediaSourceMetadata(video: .init(videoRangeType: "DOVI")))
        XCTAssertFalse(sut.shouldPreserveDisplayMode(forNext: next), "a genuine mode change keeps the full reset")
    }

    func testPreserveDisplayModeBothPlozzigenSameSDR() {
        let (sut, host, _, _) = makeSUT()
        host.authoritativeRange = .sdr
        host.currentEngineKind = .plozzigen
        let next = prefetched(itemID: "n", engineKind: .plozzigen,
                              metadata: MediaSourceMetadata(video: .init(videoRange: "SDR")))
        XCTAssertTrue(
            sut.shouldPreserveDisplayMode(forNext: next),
            "Match Frame Rate pins SDR episodes too; a reset drops the panel to the UI rate and back"
        )
        XCTAssertFalse(sut.expectsUnchangedDisplayMode(forNext: next), "neither frame rate is known")
    }

    func testPreserveDisplayModeFalseFromSDRToHDR() {
        let (sut, host, _, _) = makeSUT()
        host.authoritativeRange = .sdr
        host.currentEngineKind = .plozzigen
        let next = prefetched(itemID: "n", engineKind: .plozzigen,
                              metadata: MediaSourceMetadata(video: .init(videoRangeType: "DOVI")))
        XCTAssertFalse(sut.shouldPreserveDisplayMode(forNext: next))
        XCTAssertFalse(sut.expectsUnchangedDisplayMode(forNext: next))
    }

    func testPreserveDisplayModeFalseForSDRWithUnknownNextRange() {
        let (sut, host, _, _) = makeSUT()
        host.authoritativeRange = .sdr
        host.currentEngineKind = .plozzigen
        let next = prefetched(itemID: "n", engineKind: .plozzigen)
        XCTAssertFalse(sut.shouldPreserveDisplayMode(forNext: next))
    }

    func testKnownFrameRateChangeKeepsTheModeButExpectsADisplaySwitch() {
        for range in [SourceDynamicRange.sdr, .dolbyVision] {
            let (sut, host, _, _) = makeSUT()
            host.authoritativeRange = range
            host.currentEngineKind = .plozzigen
            host.sourceFrameRate = 23.976
            let metadata = range == .sdr
                ? MediaSourceMetadata(video: .init(frameRate: 25, videoRange: "SDR"))
                : MediaSourceMetadata(video: .init(frameRate: 25, videoRangeType: "DOVI"))
            let next = prefetched(itemID: "n", engineKind: .plozzigen, metadata: metadata)
            XCTAssertTrue(sut.shouldPreserveDisplayMode(forNext: next), "one rate switch beats a reset and a re-apply")
            XCTAssertFalse(
                sut.expectsUnchangedDisplayMode(forNext: next),
                "the incoming player must keep its veil up for the rate switch"
            )
        }
    }

    func testOnlyKnownMatchingFrameRatesPermitEarlyReveal() {
        let cases: [(current: Double?, next: Double?, unchanged: Bool)] = [
            (23.976, 23.976025, true), (23.976, 24, false), (nil, 25, false),
            (23.976, nil, false), (0, 25, false)
        ]
        for rates in cases {
            let (sut, host, _, _) = makeSUT()
            host.authoritativeRange = .sdr
            host.currentEngineKind = .plozzigen
            host.sourceFrameRate = rates.current
            let next = prefetched(itemID: "n", engineKind: .plozzigen,
                                  metadata: MediaSourceMetadata(video: .init(frameRate: rates.next, videoRange: "SDR")))
            XCTAssertTrue(sut.shouldPreserveDisplayMode(forNext: next))
            XCTAssertEqual(sut.expectsUnchangedDisplayMode(forNext: next), rates.unchanged, "\(rates)")
        }
    }

    // MARK: - first-frame gate

    func testFirstFrameClearsWhenClockAdvancesWhilePlaying() async {
        let (sut, _, engine, _) = makeSUT()
        engine.preventsDisplaySleep = true
        engine._currentTime = 100
        sut.beginAwaitingFirstFrame(resumeClock: 100)
        XCTAssertTrue(sut.awaitingFirstFrame, "holds until the rendered clock advances past the buffering baseline")
        engine._currentTime = 100.5 // frames genuinely presenting → clock advances
        await waitUntil { sut.awaitingFirstFrame == false }
        XCTAssertFalse(sut.awaitingFirstFrame)
    }

    func testPausedVersionResumeWaitsForAnActualFrameAtTheRequestedPosition() async {
        let (sut, _, engine, _) = makeSUT()
        engine.isPaused = true
        engine.preventsDisplaySleep = false
        engine._currentTime = 92
        sut.beginAwaitingFirstFrame(resumeClock: 92)
        await Task.yield()
        XCTAssertTrue(sut.awaitingFirstFrame)
        engine.hasPresentedVideoFrame = true
        await waitUntil { !sut.awaitingFirstFrame }
        XCTAssertFalse(sut.awaitingFirstFrame)
        XCTAssertTrue(engine.isPaused)
    }

    func testDisplayedPausedPictureDoesNotShowTheCenterSpinnerDuringAResumeSeek() async {
        let (sut, _, engine, _) = makeSUT()
        engine.isPaused = true
        engine.preventsDisplaySleep = false
        engine.hasPresentedVideoFrame = true
        engine._currentTime = 0
        sut.beginAwaitingFirstFrame(resumeClock: 425.7)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(sut.awaitingFirstFrame, "The center indicator is only for an absent picture, not seek completion")
        sut.clearFirstFrameWait()
    }

    func testRewindBeforeInitialResumeFinishesClearsCenterSpinnerWhenPictureArrives() async {
        let (sut, _, engine, _) = makeSUT()
        engine.preventsDisplaySleep = true
        engine._currentTime = 134
        sut.beginAwaitingFirstFrame(resumeClock: 134)
        engine._currentTime = 0
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(sut.awaitingFirstFrame, "An optimistic seek clock alone is not a picture")
        engine.hasPresentedVideoFrame = true
        engine._currentTime = 0.5
        await waitUntil { !sut.awaitingFirstFrame }
        XCTAssertFalse(sut.awaitingFirstFrame, "Do not wait another 134 seconds to cross the old resume position")
        engine.hasPresentedVideoFrame = false
        engine.preventsDisplaySleep = false
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(sut.awaitingFirstFrame, "Later seek/buffer delays must not rearm the startup overlay")
    }

    /// Regression: on the Plozzigen/custom-source path the engine reports
    /// `state == .playing` (preventsDisplaySleep) the instant the play command is
    /// issued, ~20s before a cold SMB/WebDAV source renders its first frame. The
    /// rendered clock stays PINNED at the resume position while AVPlayer buffers,
    /// so the spinner MUST stay up (not drop to a black screen) until the clock
    /// actually advances.
    func testFirstFrameHoldsWhilePlayingButClockPinned() async {
        let (sut, _, engine, _) = makeSUT()
        engine.preventsDisplaySleep = true    // engine claims "playing" immediately
        engine._currentTime = 2117.70         // clock pinned at resume during cold buffering
        sut.beginAwaitingFirstFrame(resumeClock: 2117.70)
        XCTAssertTrue(sut.awaitingFirstFrame, "a playing-but-pinned clock keeps the spinner up rather than a black screen")
        try? await Task.sleep(nanoseconds: 250_000_000) // simulate ongoing buffering
        XCTAssertTrue(sut.awaitingFirstFrame, "still held while the clock stays pinned")
        engine._currentTime = 2118.20         // first frame presents → clock advances
        await waitUntil { sut.awaitingFirstFrame == false }
        XCTAssertFalse(sut.awaitingFirstFrame)
    }

    func testFirstFrameHoldsThenClearsWhenPictureArrives() async {
        let (sut, _, engine, _) = makeSUT()
        engine.preventsDisplaySleep = false
        engine._currentTime = 50
        sut.beginAwaitingFirstFrame(resumeClock: 50)
        XCTAssertTrue(sut.awaitingFirstFrame, "the spinner holds until the picture is up")
        engine.preventsDisplaySleep = true // picture arrives
        engine._currentTime = 51           // and the clock advances
        await waitUntil { sut.awaitingFirstFrame == false }
        XCTAssertFalse(sut.awaitingFirstFrame)
    }

    func testClearFirstFrameWaitStopsHolding() {
        let (sut, _, engine, _) = makeSUT()
        engine.preventsDisplaySleep = false
        sut.beginAwaitingFirstFrame(resumeClock: 0)
        XCTAssertTrue(sut.awaitingFirstFrame)
        sut.clearFirstFrameWait()
        XCTAssertFalse(sut.awaitingFirstFrame)
    }

    // MARK: - Up Next card

    func testUpdateUpNextCardBuildsWhenEnabled() {
        let controls = PlayerControlsModel()
        let engine = UpNextSpyEngine()
        let provider = UpNextRecordingProvider(kind: .plex)
        let host = SpyNextEpisodeHost(engine: engine, provider: provider)
        host.nextEpisodeCandidate = MediaItem(id: "n", title: "Next", kind: .episode,
                                              parentTitle: "Show", seasonNumber: 1, episodeNumber: 2)
        retainedHosts.append(host)
        var settings = PlaybackSettings.default
        settings.showUpNextCard = true
        let coord = NextEpisodeCoordinator(
            host: host, controls: controls, playbackSettings: settings, spoilerSettings: .default,
            engineFactory: .native)
        coord.updateUpNextCard(for: host.nextEpisodeCandidate)
        XCTAssertNotNil(controls.upNextCard.info, "an enabled card with a next episode publishes an UpNextInfo")
    }

    func testUpdateUpNextCardClearsWhenDisabled() {
        let controls = PlayerControlsModel()
        let engine = UpNextSpyEngine()
        let provider = UpNextRecordingProvider(kind: .plex)
        let host = SpyNextEpisodeHost(engine: engine, provider: provider)
        host.nextEpisodeCandidate = MediaItem(id: "n", title: "N", kind: .episode)
        retainedHosts.append(host)
        var settings = PlaybackSettings.default
        settings.showUpNextCard = false
        let coord = NextEpisodeCoordinator(
            host: host, controls: controls, playbackSettings: settings, spoilerSettings: .default,
            engineFactory: .native)
        controls.upNextCard.info = UpNextInfo(item: host.nextEpisodeCandidate!, showName: Text(verbatim: "x"),
                                     metaLine: nil, thumbnailURLs: [], blurThumbnail: false)
        coord.updateUpNextCard(for: host.nextEpisodeCandidate)
        XCTAssertNil(controls.upNextCard.info, "a disabled card is cleared")
    }

    // MARK: - pure meta formatting

    func testUpNextMetaSeasonEpisodeAndRuntime() {
        let usEnglish = Locale(identifier: "en_US")
        let item = MediaItem(id: "e", title: "E", kind: .episode,
                             seasonNumber: 2, episodeNumber: 3, runtime: 48 * 60)
        XCTAssertEqual(NextEpisodeCoordinator.upNextMeta(for: item, locale: usEnglish), "S2 · E3 · 48m")
        XCTAssertEqual(
            NextEpisodeCoordinator.upNextMeta(for: item),
            NextEpisodeCoordinator.upNextMeta(for: item, locale: .current)
        )
    }

    func testUpNextRuntimeLabelHoursAndMinutes() {
        let usEnglish = Locale(identifier: "en_US")
        let canadianEnglish = Locale(identifier: "en_CA")
        XCTAssertEqual(NextEpisodeCoordinator.upNextRuntimeLabel(48 * 60, locale: usEnglish), "48m")
        XCTAssertEqual(NextEpisodeCoordinator.upNextRuntimeLabel(62 * 60, locale: usEnglish), "1h 2m")
        XCTAssertEqual(NextEpisodeCoordinator.upNextRuntimeLabel(60 * 60, locale: usEnglish), "1h")
        XCTAssertEqual(NextEpisodeCoordinator.upNextRuntimeLabel(48 * 60, locale: canadianEnglish), "48min")
        XCTAssertEqual(NextEpisodeCoordinator.upNextRuntimeLabel(62 * 60, locale: canadianEnglish), "1h 2min")
        XCTAssertEqual(
            NextEpisodeCoordinator.upNextRuntimeLabel(48 * 60),
            NextEpisodeCoordinator.upNextRuntimeLabel(48 * 60, locale: .current)
        )
    }
}

private enum TestError: Error { case boom }

@MainActor
private final class SpyNextEpisodeHost: NextEpisodeCoordinatorHost {
    var nextEpisodeCandidate: MediaItem?
    let engine: UpNextSpyEngine
    let provider: UpNextRecordingProvider
    var authoritativeRange: SourceDynamicRange?
    var currentEngineKind: PlaybackEngineKind = .native
    var sourceFrameRate: Double?
    var bringUpStartedAt: Date?

    var resolveResult: PlayerViewModel.PrefetchedPlayback?
    var resolveError: Error?
    private(set) var resolveCallCount = 0
    private(set) var resolvedItemIDs: [String] = []
    private(set) var resolvedVersionIDs: [String?] = []

    init(engine: UpNextSpyEngine, provider: UpNextRecordingProvider) {
        self.engine = engine
        self.provider = provider
    }

    var upNextEngine: any VideoEngine { engine }
    var upNextProvider: any MediaProvider { provider }
    var upNextAuthoritativeRange: SourceDynamicRange? { authoritativeRange }
    var upNextCurrentEngineKind: PlaybackEngineKind { currentEngineKind }
    var upNextSourceFrameRate: Double? { sourceFrameRate }
    var upNextBringUpStartedAt: Date? { bringUpStartedAt }

    func upNextResolveAndRoute(
        item: MediaItem, forceTranscode: Bool
    ) async throws -> PlayerViewModel.PrefetchedPlayback {
        resolveCallCount += 1
        resolvedItemIDs.append(item.id)
        resolvedVersionIDs.append(item.selectedVersionID)
        if let resolveError { throw resolveError }
        guard let resolveResult else { throw TestError.boom }
        return resolveResult
    }
}

private actor UpNextRecordingProvider: MediaProvider {
    nonisolated let kind: ProviderKind
    nonisolated let session = UserSession(
        server: MediaServer(
            id: "server", name: "Server",
            baseURL: URL(string: "https://example.test")!, provider: .jellyfin),
        userID: "user", userName: "User", deviceID: "device", accessToken: "token")

    private(set) var stopReports: [PlaybackProgress] = []

    init(kind: ProviderKind) { self.kind = kind }

    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { MediaItem(id: id, title: "x", kind: .episode) }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: page.startIndex, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest {
        PlaybackRequest(item: MediaItem(id: itemID, title: "x", kind: .episode),
                        streamURL: URL(string: "https://example.test/a.m3u8")!)
    }
    func playbackInfo(for itemID: String, mediaSourceID: String?, forceTranscode: Bool) async throws -> PlaybackRequest {
        try await playbackInfo(for: itemID)
    }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {
        if event == .stop { stopReports.append(progress) }
    }
    nonisolated func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

@MainActor
private final class UpNextSpyEngine: VideoEngine {
    var hasPresentedVideoFrame = false
    let displayName = "upnext-spy"
    var status: VideoEngineStatus = .idle
    var isPaused = false
    var preventsDisplaySleep = false
    var duration: TimeInterval = 1_000
    var _currentTime: TimeInterval = 0
    var currentTime: TimeInterval { _currentTime }
    var furthestObservedPosition: TimeInterval = 0
    var audioTracks: [MediaTrack] = []
    var subtitleTracks: [MediaTrack] = []
    var onProgress: (@MainActor () -> Void)?
    var onFailure: (@MainActor (AppError) -> Void)?
    var onEnded: (@MainActor () -> Void)?
    var onTracksChanged: (@MainActor () -> Void)?
    var onSubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    var onSecondarySubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    var onProbedSourceFactsChanged: (@MainActor (EngineProbedSourceFacts) -> Void)?
    var stopCount = 0
    func load(request: PlaybackRequest, startPosition: TimeInterval) async { status = .ready }
    func play() { isPaused = false }
    func pause() { isPaused = true }
    func reloadAfterForeground() async throws {}
    func seek(to seconds: TimeInterval) async { _currentTime = seconds }
    func seek(to seconds: TimeInterval, kind: VideoSeekKind) async { _currentTime = seconds }
    func stop() { stopCount += 1; status = .idle }
    func selectAudioTrack(_ track: MediaTrack?) {}
    func selectSubtitleTrack(_ track: MediaTrack?) {}

    #if canImport(UIKit)
    func makeVideoOutputView() -> UIView { UIView() }
    #endif
}

private actor HandoffProbeGate {
    private enum WaitError: Error { case probeDidNotStart }
    private let entered = XCTestExpectation(description: "handoff probe entered")
    private var released = false
    private var continuation: CheckedContinuation<SourceDynamicRange?, Never>?

    func wait() async -> SourceDynamicRange? {
        if released {
            entered.fulfill()
            return .dolbyVision
        }
        return await withCheckedContinuation {
            continuation = $0
            entered.fulfill()
        }
    }

    func waitUntilEntered() async throws {
        let result = await XCTWaiter.fulfillment(of: [entered], timeout: 2)
        guard result == .completed else {
            release()
            throw WaitError.probeDidNotStart
        }
    }

    func release() {
        released = true
        continuation?.resume(returning: .dolbyVision)
        continuation = nil
    }
}
#endif
