#if DEBUG && canImport(UIKit)
import CoreModels
import XCTest
@testable import FeaturePlayback

@MainActor
final class LiveChannelOutputGroupTests: XCTestCase {
    func testPreviewKeepsAudioWithoutTakingDisplayOwnership() {
        let group = LiveChannelOutputGroup()
        let preview = LiveEngineSpy()
        let id = UUID()
        group.register(preview, id: id, audible: true, allowsDisplayMatching: false)
        XCTAssertTrue(preview.outputPolicy.isAudible)
        XCTAssertTrue(preview.outputPolicy.suppressesDisplayMatching)
        group.unregister(id)
        XCTAssertTrue(preview.outputPolicy.suppressesDisplayMatching, "Never submit fullscreen criteria while retiring a preview.")
        XCTAssertFalse(preview.outputPolicy.sharesAudioSession)
    }

    func testWatchingEnablesMatchingAndReturningToGuideDisablesIt() {
        let group = LiveChannelOutputGroup()
        let preview = LiveEngineSpy()
        let second = LiveEngineSpy()
        let id = UUID()
        let secondID = UUID()
        group.register(preview, id: id, audible: true, allowsDisplayMatching: false)
        group.register(second, id: secondID, audible: false, allowsDisplayMatching: false)
        group.setDisplayMatchingAllowed(true, id: id)
        XCTAssertFalse(preview.outputPolicy.suppressesDisplayMatching)
        XCTAssertTrue(second.outputPolicy.suppressesDisplayMatching)
        group.setDisplayMatchingAllowed(false, id: id)
        XCTAssertTrue(preview.outputPolicy.suppressesDisplayMatching)
        XCTAssertTrue(second.outputPolicy.suppressesDisplayMatching)
        XCTAssertTrue(preview.outputPolicy.isAudible)
        group.unregister(secondID)
        group.unregister(id)
    }

    func testDisplayOwnershipNeverFallsBackToAnUncommittedPreview() {
        let group = LiveChannelOutputGroup()
        let watching = LiveEngineSpy()
        let preview = LiveEngineSpy()
        let watchingID = UUID()
        let previewID = UUID()
        group.register(watching, id: watchingID, audible: true)
        group.register(preview, id: previewID, audible: false, allowsDisplayMatching: false)
        group.unregister(watchingID)
        XCTAssertTrue(preview.outputPolicy.suppressesDisplayMatching)
        group.unregister(previewID)
    }

    func testStandalonePreviewPolicyIsAppliedBeforeLoadingAndIgnoresWatchHistoryIntent() async {
        let engine = LiveEngineSpy()
        let model = LiveChannelPlayerModel(
            engine: engine, streamURL: URL(string: "https://example.invalid/channel.m3u8")!,
            allowsDisplayMatching: false
        )
        XCTAssertTrue(engine.outputPolicy.suppressesDisplayMatching)
        await model.start()
        model.setWatching(true)
        XCTAssertTrue(engine.outputPolicy.suppressesDisplayMatching)
        model.setDisplayMatchingAllowed(true)
        XCTAssertFalse(engine.outputPolicy.suppressesDisplayMatching)
        model.setDisplayMatchingAllowed(false)
        XCTAssertTrue(engine.outputPolicy.suppressesDisplayMatching)
        XCTAssertEqual(engine.liveLoads, 1)
        model.stop()
    }

    func testAddingSilentPanePreservesAudioAndSingleDisplayOwner() {
        let group = LiveChannelOutputGroup()
        let first = LiveEngineSpy()
        let second = LiveEngineSpy()
        let firstID = UUID()
        let secondID = UUID()
        group.register(first, id: firstID, audible: true)
        group.register(second, id: secondID, audible: false)
        XCTAssertTrue(first.outputPolicy.isAudible)
        XCTAssertFalse(second.outputPolicy.isAudible)
        XCTAssertFalse(first.outputPolicy.suppressesDisplayMatching)
        XCTAssertTrue(second.outputPolicy.suppressesDisplayMatching)
        XCTAssertTrue(first.outputPolicy.sharesAudioSession)
        XCTAssertTrue(second.outputPolicy.sharesAudioSession)
        group.unregister(secondID)
        group.unregister(firstID)
    }

    func testRetainedGuidePaneUsesCurrentModeOnEachTune() async throws {
        let group = LiveChannelOutputGroup()
        let engine = LiveEngineSpy()
        let url = try XCTUnwrap(URL(string: "https://example.invalid/channel.ts"))
        let model = LiveChannelPlayerModel(
            engine: engine, streamURL: url, outputGroup: group, allowsDisplayMatching: false
        )
        defer { model.stop() }
        var tunes: [LiveChannelOutputPolicy] = []
        engine.onLoad = { [weak engine] in
            if let engine { tunes.append(engine.outputPolicy) }
        }
        await model.start()
        model.setFastJoinAllowed(false)
        let other = LiveEngineSpy(), otherID = UUID()
        group.register(other, id: otherID, audible: true, allowsDisplayMatching: false, allowsFastJoin: false)
        await model.changeSource(channelID: "second", streamURL: url)
        group.unregister(otherID)
        model.setAudible(true)
        model.setFastJoinAllowed(true)
        await model.changeSource(channelID: "third", streamURL: url)
        XCTAssertEqual(tunes.map(\.allowsFastJoin), [true, false, true])
        XCTAssertEqual(tunes.map(\.isAudible), [true, false, true])
        XCTAssertTrue(tunes.allSatisfy { $0.suppressesDisplayMatching && $0.sharesAudioSession })
    }

    func testAudioHandoffNeverMakesBothEnginesAudible() {
        let group = LiveChannelOutputGroup()
        let first = LiveEngineSpy()
        let second = LiveEngineSpy()
        let firstID = UUID()
        let secondID = UUID()
        group.register(first, id: firstID, audible: true)
        group.register(second, id: secondID, audible: false)
        var overlappingAudio = false
        first.onOutputPolicy = { _ in
            overlappingAudio = overlappingAudio || (first.outputPolicy.isAudible && second.outputPolicy.isAudible)
        }
        second.onOutputPolicy = { _ in
            overlappingAudio = overlappingAudio || (first.outputPolicy.isAudible && second.outputPolicy.isAudible)
        }
        group.setAudible(true, id: secondID)
        XCTAssertFalse(overlappingAudio)
        XCTAssertFalse(first.outputPolicy.isAudible)
        XCTAssertTrue(second.outputPolicy.isAudible)
        // A delayed old-view update must not mute the newly selected pane.
        group.setAudible(false, id: firstID)
        XCTAssertTrue(second.outputPolicy.isAudible)
        first.onOutputPolicy = nil
        second.onOutputPolicy = nil
        group.unregister(firstID)
        group.unregister(secondID)
    }

    func testOnlyLastDepartingEngineMayResetSharedAudioAndDisplay() {
        let group = LiveChannelOutputGroup()
        let first = LiveEngineSpy()
        let second = LiveEngineSpy()
        let firstID = UUID()
        let secondID = UUID()
        group.register(first, id: firstID, audible: true)
        group.register(second, id: secondID, audible: false)
        group.unregister(firstID)
        XCTAssertTrue(first.outputPolicy.sharesAudioSession)
        XCTAssertTrue(first.outputPolicy.suppressesDisplayMatching)
        group.unregister(secondID)
        XCTAssertFalse(second.outputPolicy.sharesAudioSession)
        XCTAssertFalse(second.outputPolicy.suppressesDisplayMatching)
    }

    func testLateDepartingRendererCannotMuteOrUnregisterItsReplacement() {
        let group = LiveChannelOutputGroup()
        let old = LiveEngineSpy()
        let replacement = LiveEngineSpy()
        let id = UUID()
        group.register(old, id: id, audible: true)
        group.register(replacement, id: id, audible: true)
        XCTAssertFalse(old.outputPolicy.isAudible)
        group.setAudible(false, id: id, engine: old)
        group.unregister(id, engine: old)
        XCTAssertTrue(replacement.outputPolicy.isAudible)
        group.unregister(id, engine: replacement)
        XCTAssertFalse(replacement.outputPolicy.sharesAudioSession)
    }

    func testStoppingOnePlayerDoesNotStopOrReloadItsSibling() async {
        let group = LiveChannelOutputGroup()
        let first = LiveEngineSpy()
        let second = LiveEngineSpy()
        let firstModel = LiveChannelPlayerModel(
            engine: first, streamURL: URL(string: "https://example.invalid/1.m3u8")!,
            outputGroup: group, isAudible: true
        )
        let secondModel = LiveChannelPlayerModel(
            engine: second, streamURL: URL(string: "https://example.invalid/2.m3u8")!,
            outputGroup: group, isAudible: false
        )
        await firstModel.start()
        await secondModel.start()
        secondModel.stop()
        XCTAssertEqual(second.stopCount, 1)
        XCTAssertEqual(first.stopCount, 0)
        XCTAssertEqual(first.liveLoads, 1)
        XCTAssertTrue(first.outputPolicy.isAudible)
        firstModel.stop()
    }

    func testReadinessCallbackPresentsFirstFrameImmediatelyWithoutMonitorPoll() async {
        let engine = LiveEngineSpy()
        engine.liveSnapshot = .init(phase: .loading, firstFrameReady: false)
        let model = LiveChannelPlayerModel(
            engine: engine, streamURL: URL(string: "https://example.invalid/live.ts")!
        )
        await model.start()
        XCTAssertFalse(model.hasPresentedFrame)
        engine.liveSnapshot = .init(phase: .playing, firstFrameReady: true)
        engine.onLiveOutputReadinessChanged?()
        XCTAssertTrue(model.hasPresentedFrame)
        XCTAssertEqual(model.phase, .playing)
        model.stop()
    }

    func testDisplayTransitionUnveiledFastPathAndVeiledGuard() async {
        let transition = LiveChannelDisplayTransition()
        var unveiledSettings = PlaybackSettings.default
        unveiledSettings.fadeOnDynamicRangeChange = false
        unveiledSettings.fadeOnFrameRateChange = false
        let inlineToken = transition.beginPlayback(
            isFullscreen: false, changesSource: false, range: nil, settings: unveiledSettings
        )
        XCTAssertFalse(transition.preparePlaybackImmediatelyIfUnveiled(UUID()))
        XCTAssertTrue(transition.preparePlaybackImmediatelyIfUnveiled(inlineToken))

        var veiledSettings = PlaybackSettings.default
        veiledSettings.fadeOnDynamicRangeChange = true
        veiledSettings.fadeOnFrameRateChange = true
        let veiledToken = transition.beginPlayback(
            isFullscreen: true, changesSource: true, range: .hdr10, settings: veiledSettings
        )
        if transition.veil.isVeiled {
            XCTAssertFalse(
                transition.preparePlaybackImmediatelyIfUnveiled(veiledToken),
                "Active transition veil must wait for opacity instead of taking the unveiled fast path."
            )
        } else {
            XCTAssertTrue(transition.preparePlaybackImmediatelyIfUnveiled(veiledToken))
        }
        transition.reset()
    }
}
#endif
