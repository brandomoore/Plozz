#if canImport(AVFoundation)
import XCTest
import AVFoundation
import CoreModels
@testable import FeaturePlayback

private final class TaggedSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [(seconds: TimeInterval, continuation: CheckedContinuation<Void, Error>)] = []

    func sleep(_ seconds: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            waiters.append((seconds, continuation))
            lock.unlock()
        }
    }

    func release(matching seconds: TimeInterval) {
        lock.lock()
        let index = waiters.firstIndex { abs($0.seconds - seconds) < 1e-6 }
        let waiter = index.map { waiters.remove(at: $0) }
        lock.unlock()
        waiter?.continuation.resume()
    }

    var pendingCount: Int {
        lock.lock(); defer { lock.unlock() }
        return waiters.count
    }
}

@MainActor
final class HDRTransitionModelTests: XCTestCase {
    private func waitUntil(_ predicate: () -> Bool, tries: Int = 500) async -> Bool {
        for _ in 0..<tries {
            if predicate() { return true }
            await Task.yield()
        }
        return predicate()
    }

    private func assertEventually(
        _ predicate: () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let ok = await waitUntil(predicate)
        XCTAssertTrue(ok, file: file, line: line)
    }

    private func makeModel(_ sleeper: TaggedSleeper) -> HDRTransitionModel {
        HDRTransitionModel(
            configuration: HDRTransitionModel.Configuration(
                maxBlackout: 4.5,
                minVeil: 0.35,
                veilFade: 0.1,
                exitSettleTimeout: 5.0
            ),
            sleep: { try await sleeper.sleep($0) }
        )
    }

    // MARK: Decision logic

    func testKnownSDRProbeUsesOnlyFrameRatePreferenceAcrossEveryEntryPath() {
        for hdr in [false, true] {
            for frameRate in [false, true] {
                let model = HDRTransitionModel()
                model.isDynamicRangeFadeEnabled = hdr
                model.isFrameRateFadeEnabled = frameRate
                let pending = EffectiveDynamicRange.awaitingEngineProbe(hint: .sdr)
                model.synchronize(with: pending)
                XCTAssertEqual(model.isVeiled, frameRate)
                model.reconcile(from: .native(metadata: nil), to: pending)
                XCTAssertEqual(model.isVeiled, frameRate)
                model.restartProbeTransition(hint: .sdr)
                XCTAssertEqual(model.isVeiled, frameRate)
                model.reconcile(from: pending, to: .resolved(.sdr, authority: .engineProbe))
                XCTAssertEqual(model.isVeiled, frameRate)
                model.cancelTransition()
            }
        }
    }

    func testNativeFrameRateEntryHonorsItsOwnPreference() {
        let model = HDRTransitionModel()
        model.beginFrameRateTransition()
        XCTAssertFalse(model.isVeiled)
        model.isFrameRateFadeEnabled = true
        model.beginFrameRateTransition()
        XCTAssertTrue(model.isVeiled)
        model.isDynamicRangeFadeEnabled = false
        XCTAssertTrue(model.isVeiled, "Turning off HDR fades must not cancel a frame-rate fade.")
        model.isFrameRateFadeEnabled = false
        XCTAssertFalse(model.isVeiled)
    }

    func testIncorrectSDRHintStillAllowsAuthoritativeHDRFade() {
        let model = HDRTransitionModel()
        let pending = EffectiveDynamicRange.awaitingEngineProbe(hint: .sdr)
        model.reconcile(from: .native(metadata: nil), to: pending)
        XCTAssertFalse(model.isVeiled)
        model.reconcile(from: pending, to: .resolved(.dolbyVision, authority: .engineProbe))
        XCTAssertTrue(model.isVeiled)
        model.cancelTransition()
    }

    func testSDRReplacingHDRStillCoversTheDynamicRangeSwitch() {
        let model = HDRTransitionModel()
        model.restartProbeTransition(hint: .sdr)
        XCTAssertFalse(model.isVeiled)
        model.reconcile(
            from: .resolved(.hdr10, authority: .engineProbe),
            to: .awaitingEngineProbe(hint: .sdr))
        XCTAssertTrue(model.isVeiled)
        model.cancelTransition()
    }

    func testFrameRateEntryUsesShortBoundedTimeout() async {
        let sleeper = TaggedSleeper()
        let model = makeModel(sleeper)
        model.isFrameRateFadeEnabled = true
        model.beginFrameRateTransition()
        await assertEventually { sleeper.pendingCount == 1 }
        sleeper.release(matching: 2)
        await assertEventually { !model.isVeiled }
    }

    func testDynamicRangeWillSwitch() {
        XCTAssertTrue(HDRTransitionModel.dynamicRangeWillSwitch(from: .sdr, to: .dolbyVision))
        XCTAssertTrue(HDRTransitionModel.dynamicRangeWillSwitch(from: .sdr, to: .hdr10))
        XCTAssertTrue(HDRTransitionModel.dynamicRangeWillSwitch(from: .dolbyVision, to: .sdr))
        XCTAssertFalse(HDRTransitionModel.dynamicRangeWillSwitch(from: .sdr, to: .sdr))
        XCTAssertFalse(HDRTransitionModel.dynamicRangeWillSwitch(from: .hdr10, to: .hdr10))
    }

    func testBeginTransitionRaisesVeilOnlyWhenRangeSwitches() {
        let model = HDRTransitionModel()
        XCTAssertFalse(model.beginTransition(from: .sdr, to: .sdr))
        XCTAssertEqual(model.veilOpacity, 0)
        XCTAssertFalse(model.isVeiled)

        XCTAssertTrue(model.beginTransition(from: .sdr, to: .dolbyVision))
        XCTAssertEqual(model.veilOpacity, 1)
        XCTAssertTrue(model.isVeiled)
    }

    func testHDRToSDRLeaveAlsoVeils() {
        let model = HDRTransitionModel()
        XCTAssertTrue(model.beginTransition(from: .dolbyVision, to: .sdr))
        XCTAssertEqual(model.veilOpacity, 1)
    }

    func testHDR10ToDolbyVisionAlsoVeils() {
        let model = HDRTransitionModel()
        XCTAssertTrue(model.beginTransition(from: .hdr10, to: .dolbyVision))
        XCTAssertEqual(model.veilOpacity, 1)
    }

    func testDisplayModeRecognizesCanonicalDolbyVisionToken() {
        let metadata = MediaSourceMetadata(
            video: .init(videoRangeType: "DOVIWithHDR10")
        )
        XCTAssertEqual(HDRDisplayMode(metadata), .dolbyVision)
    }

    func testDisplayModeRecognizesHDR10PlusAsHDR() {
        let metadata = MediaSourceMetadata(
            video: .init(videoRangeType: "HDR10Plus")
        )
        XCTAssertEqual(HDRDisplayMode(metadata), .hdr10)
    }

    func testNativePlayerKeepsPerFrameMetadataWhenProviderHintsAreMissingOrWrong() async throws {
        let engine = NativeVideoEngine()
        defer { engine.stop() }
        let hints: [MediaSourceMetadata?] = [
            nil, .init(video: .init(videoRangeType: "SDR")),
            .init(video: .init(videoRangeType: "HDR10")),
            .init(video: .init(videoRangeType: "HDR10Plus")),
            .init(video: .init(videoRangeType: "DOVIWithHDR10"))
        ]
        for metadata in hints {
            await engine.load(request: PlaybackRequest(
                item: MediaItem(id: "hdr-metadata", title: "HDR metadata", kind: .movie),
                streamURL: URL(fileURLWithPath: "/nonexistent/hdr-metadata.mp4"),
                sourceMetadata: metadata
            ), startPosition: 0)
            let item = try XCTUnwrap(engine.underlyingPlayer?.currentItem)
            XCTAssertTrue(item.appliesPerFrameHDRDisplayMetadata)
        }
    }

    func testProbePendingPreemptivelyRaisesVeil() {
        let model = HDRTransitionModel()

        model.reconcile(
            from: .native(metadata: nil),
            to: .awaitingEngineProbe(hint: nil)
        )

        XCTAssertEqual(model.veilOpacity, 1)
        XCTAssertTrue(model.isVeiled)
    }

    func testSettleBeforeProbeResultWaitsForAuthoritativeHDR() async {
        let sleeper = TaggedSleeper()
        let model = makeModel(sleeper)
        let pending = EffectiveDynamicRange.awaitingEngineProbe(hint: nil)

        model.reconcile(from: .native(metadata: nil), to: pending)
        await assertEventually { sleeper.pendingCount == 1 }
        model.displayDidSettle()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(
            sleeper.pendingCount,
            1,
            "settle must wait until the pending probe identifies the source"
        )

        model.reconcile(
            from: pending,
            to: .resolved(.dolbyVision, authority: .engineProbe)
        )
        await assertEventually { sleeper.pendingCount == 2 }
        sleeper.release(matching: 0.35)
        await assertEventually { model.veilOpacity == 0 }
    }

    func testAuthoritativeSDRProbeLowersPreemptiveVeil() {
        let model = HDRTransitionModel()
        let pending = EffectiveDynamicRange.awaitingEngineProbe(hint: .hdr10)

        model.reconcile(from: .native(metadata: nil), to: pending)
        XCTAssertEqual(model.veilOpacity, 1)

        model.reconcile(
            from: pending,
            to: .resolved(.sdr, authority: .engineProbe)
        )
        XCTAssertEqual(model.veilOpacity, 0)
    }

    func testSDRProbeWaitsWhenPendingLoadReplacedNativeHDR() {
        let model = HDRTransitionModel()
        let previous = EffectiveDynamicRange.resolved(
            .hdr10,
            authority: .providerMetadata
        )
        let pending = EffectiveDynamicRange.awaitingEngineProbe(hint: nil)

        model.reconcile(from: previous, to: pending)
        model.reconcile(
            from: pending,
            to: .resolved(.sdr, authority: .engineProbe)
        )

        XCTAssertEqual(model.veilOpacity, 1)
    }

    func testProbeConfirmationDoesNotRaiseSecondVeilAfterSafetyTimeout() async {
        let sleeper = TaggedSleeper()
        let model = makeModel(sleeper)
        let pending = EffectiveDynamicRange.awaitingEngineProbe(hint: .dolbyVision)

        model.reconcile(from: .native(metadata: nil), to: pending)
        await assertEventually { sleeper.pendingCount == 1 }
        sleeper.release(matching: 4.5)
        await assertEventually { model.veilOpacity == 0 }

        model.reconcile(
            from: pending,
            to: .resolved(.dolbyVision, authority: .engineProbe)
        )
        XCTAssertEqual(model.veilOpacity, 0)
    }

    func testPreservedSameRangeHandoffRevealsWhenProbeConfirmsHint() {
        let model = HDRTransitionModel()
        let pending = EffectiveDynamicRange.awaitingEngineProbe(hint: .dolbyVision)
        model.reconcile(from: .native(metadata: nil), to: pending)
        XCTAssertEqual(model.veilOpacity, 1)

        model.reconcile(
            from: pending,
            to: .resolved(.dolbyVision, authority: .engineProbe),
            inheritedPreservedRange: .dolbyVision
        )

        XCTAssertEqual(model.veilOpacity, 0)
    }

    func testPreservedHandoffCorrectionWaitsForRealDisplaySettle() {
        let model = HDRTransitionModel()
        let pending = EffectiveDynamicRange.awaitingEngineProbe(hint: .dolbyVision)
        model.reconcile(from: .native(metadata: nil), to: pending)

        model.reconcile(
            from: pending,
            to: .resolved(.hdr10, authority: .engineProbe),
            inheritedPreservedRange: .dolbyVision
        )

        XCTAssertEqual(model.veilOpacity, 1)
    }

    func testPreservedHDRHandoffCorrectedToSDRWaitsForSettle() {
        let model = HDRTransitionModel()
        let pending = EffectiveDynamicRange.awaitingEngineProbe(hint: .dolbyVision)
        model.reconcile(from: .native(metadata: nil), to: pending)

        model.reconcile(
            from: pending,
            to: .resolved(.sdr, authority: .engineProbe),
            inheritedPreservedRange: .dolbyVision
        )

        XCTAssertEqual(model.veilOpacity, 1)
    }

    func testPreservedSDRHandoffRevealsWhenProbeConfirmsSDR() {
        let model = HDRTransitionModel()
        model.isFrameRateFadeEnabled = true
        let pending = EffectiveDynamicRange.awaitingEngineProbe(hint: .sdr)
        model.synchronize(with: pending, inheritedPreservedRange: .sdr)
        XCTAssertEqual(model.veilOpacity, 1)

        model.reconcile(
            from: pending,
            to: .resolved(.sdr, authority: .engineProbe),
            inheritedPreservedRange: .sdr
        )

        XCTAssertEqual(model.veilOpacity, 0)
    }

    func testKeptSDRModeWithoutInheritanceWaitsForTheFrameRateSwitch() {
        let model = HDRTransitionModel()
        model.isFrameRateFadeEnabled = true
        let pending = EffectiveDynamicRange.awaitingEngineProbe(hint: .sdr)
        model.synchronize(with: pending)

        model.reconcile(from: pending, to: .resolved(.sdr, authority: .engineProbe))

        XCTAssertEqual(model.veilOpacity, 1)
    }

    func testRestartProbeTransitionRearmsAfterPriorVeilLowered() {
        let model = HDRTransitionModel()
        model.beginProbeTransition()
        model.lowerVeil()

        model.restartProbeTransition()

        XCTAssertEqual(model.veilOpacity, 1)
    }

    func testPlozzigenToNativeEqualHDRFallbackRaisesVeil() {
        let model = HDRTransitionModel()

        model.reconcile(
            from: .resolved(.hdr10, authority: .engineProbe),
            to: .resolved(.hdr10, authority: .providerMetadata)
        )

        XCTAssertEqual(model.veilOpacity, 1)
    }

    // MARK: Reveal on settle

    func testSettleLowersVeilAfterMinHold() async {
        let sleeper = TaggedSleeper()
        let model = makeModel(sleeper)

        model.raiseVeil()
        XCTAssertEqual(model.veilOpacity, 1)
        await assertEventually { sleeper.pendingCount == 1 } // safety timeout armed

        model.displayDidSettle()
        await assertEventually { sleeper.pendingCount == 2 } // settle min-hold armed
        sleeper.release(matching: 0.35)

        await assertEventually { model.veilOpacity == 0 }
        XCTAssertFalse(model.isVeiled)
    }

    // MARK: Safety timeout — never strand on black

    func testTimeoutLowersVeilWithoutSettle() async {
        let sleeper = TaggedSleeper()
        let model = makeModel(sleeper)

        model.raiseVeil()
        XCTAssertEqual(model.veilOpacity, 1)
        await assertEventually { sleeper.pendingCount == 1 }

        sleeper.release(matching: 4.5)
        await assertEventually { model.veilOpacity == 0 }
    }

    func testSettleIsNoOpWhenNotVeiled() {
        let model = HDRTransitionModel()
        model.displayDidSettle()
        XCTAssertEqual(model.veilOpacity, 0)
    }

    func testLowerVeilClearsImmediately() {
        let model = HDRTransitionModel()
        model.raiseVeil()
        XCTAssertEqual(model.veilOpacity, 1)
        model.lowerVeil()
        XCTAssertEqual(model.veilOpacity, 0)
    }

    func testDuplicateSettleArmsHoldOnlyOnce() async {
        let sleeper = TaggedSleeper()
        let model = makeModel(sleeper)

        model.raiseVeil()
        await assertEventually { sleeper.pendingCount == 1 }

        model.displayDidSettle()
        await assertEventually { sleeper.pendingCount == 2 }
        model.displayDidSettle()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(sleeper.pendingCount, 2)
    }

    // MARK: Exit (HDR/DV → SDR on leaving playback)

    func testNilKindExitRaisesNoVeil() {
        let model = HDRTransitionModel()
        XCTAssertFalse(model.beginExit(kind: nil))
        XCTAssertEqual(model.veilOpacity, 0)
        XCTAssertFalse(model.isVeiled)
        XCTAssertFalse(model.isExiting)
    }

    func testExitRaisesVeilAndArmsSafetyTimeout() async {
        let sleeper = TaggedSleeper()
        let model = makeModel(sleeper)

        XCTAssertTrue(model.beginExit(kind: .dynamicRange))
        XCTAssertEqual(model.veilOpacity, 1)
        XCTAssertTrue(model.isExiting)
        await assertEventually { sleeper.pendingCount == 1 }
    }

    func testExitWaitsForSettleNotAFixedDelay() async {
        let sleeper = TaggedSleeper()
        let model = makeModel(sleeper)

        XCTAssertTrue(model.beginExit(kind: .dynamicRange))
        await assertEventually { sleeper.pendingCount == 1 } // exit safety timeout

        var exited = false
        let waiter = Task { @MainActor in
            await model.waitForExit()
            exited = true
        }

        for _ in 0..<50 { await Task.yield() }
        XCTAssertFalse(exited)
        XCTAssertEqual(model.veilOpacity, 1, "veil must stay raised across the exit window")

        model.displayDidSettle()
        await assertEventually { sleeper.pendingCount == 2 } // minVeil hold armed
        XCTAssertFalse(exited)
        XCTAssertEqual(model.veilOpacity, 1, "veil stays black until the hold elapses")

        sleeper.release(matching: 0.35)
        _ = await waiter.value
        XCTAssertTrue(exited)
        XCTAssertEqual(model.veilOpacity, 1)
    }

    func testExitSafetyTimeoutResolvesWithoutSettle() async {
        let sleeper = TaggedSleeper()
        let model = makeModel(sleeper)

        XCTAssertTrue(model.beginExit(kind: .dynamicRange))
        await assertEventually { sleeper.pendingCount == 1 }

        var exited = false
        let waiter = Task { @MainActor in
            await model.waitForExit()
            exited = true
        }

        for _ in 0..<50 { await Task.yield() }
        XCTAssertFalse(exited)
        XCTAssertEqual(model.veilOpacity, 1)

        sleeper.release(matching: 5.0)
        _ = await waiter.value
        XCTAssertTrue(exited)
    }

    func testWaitForExitReturnsImmediatelyWhenSettledBeforeWaiting() async {
        let sleeper = TaggedSleeper()
        let model = makeModel(sleeper)

        XCTAssertTrue(model.beginExit(kind: .dynamicRange))
        await assertEventually { sleeper.pendingCount == 1 }

        model.displayDidSettle()
        await assertEventually { sleeper.pendingCount == 2 }
        sleeper.release(matching: 0.35)
        for _ in 0..<20 { await Task.yield() }

        var exited = false
        let waiter = Task { @MainActor in
            await model.waitForExit()
            exited = true
        }
        _ = await waiter.value
        XCTAssertTrue(exited)
    }

    func testAwaitVeilOpaqueWaitsForVeilFade() async {
        let sleeper = TaggedSleeper()
        let model = makeModel(sleeper)

        XCTAssertTrue(model.beginExit(kind: .dynamicRange))

        var faded = false
        let waiter = Task { @MainActor in
            await model.awaitVeilOpaque()
            faded = true
        }
        await assertEventually { sleeper.pendingCount == 2 } // safety timeout + veil fade
        XCTAssertFalse(faded)
        sleeper.release(matching: 0.1)
        _ = await waiter.value
        XCTAssertTrue(faded)
    }

    func testFastExitReachesBlackWithoutArmingASettleWait() async {
        let sleeper = TaggedSleeper()
        let model = makeModel(sleeper)
        model.beginOnDemandExit(kind: nil)
        XCTAssertTrue(model.isVeiled)
        model.displayDidSettle()
        var faded = false
        let waiter = Task { @MainActor in
            await model.awaitVeilOpaque()
            await model.waitForExit()
            faded = true
        }
        await assertEventually { sleeper.pendingCount == 1 }
        XCTAssertFalse(faded)
        sleeper.release(matching: model.configuration.fastFade)
        _ = await waiter.value
        XCTAssertTrue(faded)
    }

    func testOnDemandRateOnlyHandoffWithRateMatchingOffUsesFastFadeEvenInHDR() async {
        let sleeper = TaggedSleeper()
        let model = makeModel(sleeper)
        let pending = EffectiveDynamicRange.awaitingEngineProbe(hint: .hdr10)
        let entry = Task { await model.prepareOnDemandEntry(from: .hdr10, to: pending, keptRange: .hdr10, unchanged: false) }
        await assertEventually { sleeper.pendingCount == 1 }
        XCTAssertTrue(model.isVeiled)
        XCTAssertEqual(model.fadeDuration, model.configuration.fastFade)
        sleeper.release(matching: model.configuration.fastFade)
        await entry.value
        model.didPrepareOnDemandEntry()
        XCTAssertFalse(model.isVeiled)
        model.reconcile(from: pending, to: .resolved(.dolbyVision, authority: .engineProbe))
        XCTAssertTrue(model.isVeiled, "A corrected dynamic range still requires protection")
        model.cancelTransition()
    }

    func testEnterRevealUnaffectedByExitPath() async {
        let sleeper = TaggedSleeper()
        let model = makeModel(sleeper)

        XCTAssertTrue(model.beginTransition(from: .sdr, to: .dolbyVision))
        XCTAssertEqual(model.veilOpacity, 1)
        XCTAssertFalse(model.isExiting)
        await assertEventually { sleeper.pendingCount == 1 } // enter safety timeout

        model.displayDidSettle()
        await assertEventually { sleeper.pendingCount == 2 } // min-hold
        sleeper.release(matching: 0.35)
        await assertEventually { model.veilOpacity == 0 }
        XCTAssertFalse(model.isVeiled)
    }
    // MARK: Dynamic-range fade toggle (Settings)

    func testDisabledDynamicRangeFadeRaisesNoEnterVeil() {
        let model = HDRTransitionModel()
        model.isDynamicRangeFadeEnabled = false

        XCTAssertTrue(model.beginTransition(from: .sdr, to: .dolbyVision))
        XCTAssertEqual(model.veilOpacity, 0)
        XCTAssertFalse(model.isVeiled)

        model.raiseVeil()
        XCTAssertEqual(model.veilOpacity, 0)

        model.beginProbeTransition(replacing: .sdr)
        XCTAssertEqual(model.veilOpacity, 0)
    }

    func testDisablingDynamicRangeFadeDropsAVeilAlreadyUp() {
        let model = HDRTransitionModel()
        model.raiseVeil()
        XCTAssertEqual(model.veilOpacity, 1)

        model.isDynamicRangeFadeEnabled = false
        XCTAssertEqual(model.veilOpacity, 0)
    }

    func testDisablingDynamicRangeFadeLeavesAnExitVeilAlone() {
        let model = HDRTransitionModel()
        XCTAssertTrue(model.beginExit(kind: .frameRate))
        model.isDynamicRangeFadeEnabled = false
        XCTAssertEqual(model.veilOpacity, 1)
        XCTAssertTrue(model.isExiting)
    }

    func testFrameRateExitUsesTighterSafetyTimeout() async {
        let sleeper = TaggedSleeper()
        let model = HDRTransitionModel(
            configuration: HDRTransitionModel.Configuration(
                exitSettleTimeout: 5.0,
                frameRateExitSettleTimeout: 2.0
            ),
            sleep: { try await sleeper.sleep($0) }
        )

        XCTAssertTrue(model.beginExit(kind: .frameRate))
        XCTAssertEqual(model.veilOpacity, 1)
        await assertEventually { sleeper.pendingCount == 1 }
        sleeper.release(matching: 2.0)
        await model.waitForExit()
    }
}
#endif
