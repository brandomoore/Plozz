import CoreModels
import XCTest
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

@testable import FeaturePlayback

@MainActor
final class RemotePlayPauseInputTests: XCTestCase {

    // MARK: Echo arbitration

    func testSystemCommandEchoingARecentPressIsNotActedOn() {
        let clock = ManualUptime()
        let input = RemotePlayPauseInput(now: { clock.now })
        XCTAssertTrue(input.admit(.press))
        clock.now += 0.1
        XCTAssertFalse(input.admit(.systemCommand),
                       "The same press arriving through Now Playing would toggle straight back")
    }

    func testPressEchoingARecentSystemCommandIsNotActedOn() {
        let clock = ManualUptime()
        let input = RemotePlayPauseInput(now: { clock.now })
        XCTAssertTrue(input.admit(.systemCommand))
        clock.now += 0.1
        XCTAssertFalse(input.admit(.press))
    }

    func testRepeatedInputOnOnePathIsNeverAnEcho() {
        let clock = ManualUptime()
        let input = RemotePlayPauseInput(now: { clock.now })
        XCTAssertTrue(input.admit(.systemCommand))
        clock.now += 0.05
        XCTAssertTrue(input.admit(.systemCommand))
        clock.now += 0.05
        XCTAssertTrue(input.admit(.systemCommand))
    }

    func testOtherPathAfterTheEchoWindowIsAFreshPress() {
        let clock = ManualUptime()
        let input = RemotePlayPauseInput(now: { clock.now })
        XCTAssertTrue(input.admit(.systemCommand))
        clock.now += 0.9
        XCTAssertTrue(input.admit(.press))
        clock.now += RemotePlayPauseInput.echoWindow + 0.01
        XCTAssertTrue(input.admit(.systemCommand))
    }

    func testOnePressDropsAtMostOneEcho() {
        let clock = ManualUptime()
        let input = RemotePlayPauseInput(now: { clock.now })
        XCTAssertTrue(input.admit(.press))
        clock.now += 0.05
        XCTAssertFalse(input.admit(.systemCommand))
        clock.now += 0.05
        XCTAssertTrue(input.admit(.press), "A second press is new input even inside the window")
    }

    // MARK: Input controller

    #if canImport(UIKit)
    #if os(tvOS)
    func testRemoteButtonResumesWithoutAUIKitPressAndDropsBothEchoes() {
        let (controller, model, toggles) = makeInput()
        defer { controller.viewDidDisappear(false) }
        model.intendsPause = true
        model.isPaused = true
        controller.handleRemoteButton()
        XCTAssertFalse(model.isPaused)
        XCTAssertTrue(model.controlsVisible)
        XCTAssertFalse(model.remotePlayPause.admit(.systemCommand))
        controller.handlePlayPause()
        XCTAssertEqual(toggles.count, 1)
    }

    func testRemoteButtonDoesNotUndoSystemPauseOrResumeDuringScrubbing() {
        let (controller, model, toggles) = makeInput()
        defer { controller.viewDidDisappear(false) }
        model.isPaused = true
        controller.handleRemoteButton()
        model.intendsPause = true
        model.isScrubbing = true
        controller.handleRemoteButton()
        model.isScrubbing = false
        XCTAssertTrue(model.remotePlayPause.admit(.systemCommand))
        controller.handleRemoteButton()
        XCTAssertEqual(toggles.count, 0)
    }

    func testPlaybackFocusSurfaceIsNotAnAncestorOfControlArtwork() throws {
        let (controller, _, _) = makeInput()
        defer { controller.viewDidDisappear(false) }
        let surface = try XCTUnwrap(controller.preferredFocusEnvironments.first as? PlayerInputView)
        XCTAssertTrue(surface.canBecomeFocused)
        XCTAssertFalse(controller.view.canBecomeFocused)
        XCTAssertTrue(surface.superview === controller.view)
        XCTAssertFalse(controller.children.isEmpty)
        for host in controller.children {
            XCTAssertTrue(host.view.superview === controller.view)
            XCTAssertFalse(host.view.isDescendant(of: surface),
                           "Returning to playback must not apply TVUIKit ancestor-focus effects to parked controls.")
        }
        XCTAssertFalse(controller.view.gestureRecognizers?.isEmpty ?? true,
                       "The common parent must still receive remote input from the focus surface.")
    }
    #endif

    func testSystemPlayPauseRevealsTheHiddenTransport() {
        let (controller, model, toggles) = makeInput()
        defer { controller.viewDidDisappear(false) }
        XCTAssertFalse(model.controlsVisible)
        model.isPaused = true
        model.remotePlayPause.onSystemCommand?()
        XCTAssertTrue(model.controlsVisible, "Pausing from the remote shows the controls")
        XCTAssertEqual(toggles.count, 0, "The view model already applied the command")
    }

    func testUpNextNeverAdvancesAndOnlyActualCreditsCanAutoSkip() {
        for mode in [SkipIntrosMode.off, .on, .autoInstant, .autoDelay] {
            let model = PlayerControlsModel()
            model.duration = 300
            model.upNextCard.info = .init(item: .init(id: "next", title: "Next", kind: .episode),
                                          showName: Text(verbatim: "Show"), metaLine: nil,
                                          thumbnailURLs: [], blurThumbnail: false)
            model.skipSegments.segments = [.init(id: "credits", kind: .credits, start: 280, end: 290)]
            model.skipModes = .init(base: mode, automaticDelay: 3)
            var skippedTo: [TimeInterval] = []
            func skip() {
                if let segment = model.activeSkipSegment {
                    skippedTo.append(segment.end)
                    model.skipSegments.dismissedSegmentID = segment.id
                }
            }
            var actions = PlayerActions()
            actions.skipSegment = skip
            actions.autoSkipSegment = skip
            actions.playUpNext = { XCTFail("An offer or a skip must not start another episode") }
            let controller = PlayerInputViewController(engine: RemoteInputSpyEngine(), model: model, actions: actions)
            controller.loadViewIfNeeded()
            defer { controller.viewDidDisappear(false) }
            model.currentSeconds = 270
            controller.evaluateSkipPresentation()
            XCTAssertTrue(model.upNextCard.isPresenting)
            XCTAssertTrue(skippedTo.isEmpty)
            for time in [280.0, 283, 295] {
                model.currentSeconds = time
                controller.evaluateSkipPresentation()
                XCTAssertTrue(model.upNextCard.isPresenting)
                XCTAssertFalse(model.skipSegments.isPresentingButton)
                XCTAssertFalse(model.skipButtonVisible)
            }
            XCTAssertEqual(skippedTo, mode == .autoInstant || mode == .autoDelay ? [290] : [])
            XCTAssertTrue(model.upNextCard.isPresenting, "The preview still offers Play Next")
        }
    }

    func testPendingUpNextKeepsSkipHiddenWithoutRestartingTheAutomaticSkipDelay() {
        let (controller, model, _) = makeInput()
        defer { controller.viewDidDisappear(false) }
        model.currentSeconds = 7180
        model.skipSegments.segments = [.init(id: "credits", kind: .credits, start: 7180, end: 7195)]
        model.skipModes = .init(base: .autoDelay, automaticDelay: 5)
        model.upNextCard.lookup = .pending
        controller.evaluateSkipPresentation()
        XCTAssertFalse(model.skipButtonVisible)
        XCTAssertFalse(model.skipSegments.isPresentingButton)
        XCTAssertFalse(model.upNextCard.isPresenting)
        XCTAssertEqual(model.autoSkipAtSeconds, 7185)
        model.currentSeconds += 2
        controller.evaluateSkipPresentation()
        XCTAssertFalse(model.skipSegments.isPresentingButton)
        model.upNextCard.info = .init(item: .init(id: "next", title: "Next", kind: .episode),
                                      showName: Text(verbatim: "Show"), metaLine: nil,
                                      thumbnailURLs: [], blurThumbnail: false)
        controller.evaluateSkipPresentation()
        XCTAssertEqual(model.upNextCard.presentation, .focused)
        XCTAssertEqual(model.skipSegments.presentation, .hidden)
        XCTAssertFalse(model.skipButtonVisible)
        XCTAssertEqual(model.autoSkipAtSeconds, 7185)
        model.upNextCard.dismissed = true
        controller.evaluateSkipPresentation()
        XCTAssertFalse(model.upNextCard.isPresenting)
        XCTAssertEqual(model.skipSegments.presentation, .focused)
        XCTAssertEqual(model.autoSkipAtSeconds, 7185)
    }

    func testSeekingToCreditsOffersOnlyPassiveUpNext() {
        let (controller, model, _) = makeInput()
        defer { controller.viewDidDisappear(false) }
        model.currentSeconds = 7180
        model.skipSegments.segments = [.init(id: "credits", kind: .credits, start: 7180, end: 7200)]
        model.skipModes = .init(base: .autoDelay)
        model.skipSegments.seekLanding = .init(segmentID: "credits", isWithinGrace: true)
        model.upNextCard.lookup = .pending
        controller.evaluateSkipPresentation()
        XCTAssertFalse(model.skipSegments.isPresentingButton)
        XCTAssertFalse(model.skipButtonVisible)
        model.upNextCard.info = .init(item: .init(id: "next", title: "Next", kind: .episode),
                                      showName: Text(verbatim: "Show"), metaLine: nil,
                                      thumbnailURLs: [], blurThumbnail: false)
        controller.evaluateSkipPresentation()
        XCTAssertEqual(model.upNextCard.presentation, .passive)
        XCTAssertEqual(model.skipSegments.presentation, .hidden)
        XCTAssertFalse(model.skipButtonVisible)
        XCTAssertNil(model.autoSkipAtSeconds)
    }

    func testContainerWithoutSharedTransportLeavesSystemPlayPauseToItsOverlay() {
        // iOS uses its own overlay, which reads pause intent directly rather than mounting
        // the shared transport.
        let model = PlayerControlsModel()
        let controller = PlayerInputViewController(
            engine: RemoteInputSpyEngine(), model: model, actions: PlayerActions()
        )
        controller.loadViewIfNeeded()
        XCTAssertNil(model.remotePlayPause.onSystemCommand)
    }

    func testRemotePressTogglesAndRevealsTheTransport() {
        let (controller, model, toggles) = makeInput()
        defer { controller.viewDidDisappear(false) }
        controller.handlePlayPause()
        XCTAssertEqual(toggles.count, 1)
        XCTAssertTrue(model.controlsVisible)
    }

    func testRemotePressEchoingASystemCommandRevealsWithoutTogglingAgain() {
        let (controller, model, toggles) = makeInput()
        defer { controller.viewDidDisappear(false) }
        XCTAssertTrue(model.remotePlayPause.admit(.systemCommand))
        controller.handlePlayPause()
        XCTAssertEqual(toggles.count, 0, "One press must not pause and then resume")
        XCTAssertTrue(model.controlsVisible)
    }

    func testSystemPlayCommitsScanAndItsPressEchoDoesNotPause() {
        let (controller, model, toggles) = makeInput()
        defer { controller.viewDidDisappear(false) }
        controller.advanceRemoteScan(forward: true)
        XCTAssertTrue(model.isScrubbing)
        XCTAssertEqual(toggles.count, 1, "Entering preview pauses playback")
        XCTAssertTrue(model.remotePlayPause.admit(.systemCommand))
        model.isPaused = false
        model.remotePlayPause.onSystemCommand?()
        XCTAssertFalse(model.isScrubbing)
        XCTAssertEqual(model.skipGesture.scanLevel, 0)
        controller.handlePlayPause()
        XCTAssertFalse(model.isPaused)
        XCTAssertEqual(toggles.count, 1)
    }

    func testScanPlayPausePressSuppressesItsSystemEcho() {
        let (controller, model, toggles) = makeInput()
        defer { controller.viewDidDisappear(false) }
        controller.advanceRemoteScan(forward: true)
        controller.handlePlayPause()
        XCTAssertFalse(model.isPaused)
        XCTAssertFalse(model.isScrubbing)
        XCTAssertEqual(toggles.count, 2, "Pause for preview, then resume at the target")
        XCTAssertFalse(model.remotePlayPause.admit(.systemCommand))
    }

    private func makeInput() -> (PlayerInputViewController, PlayerControlsModel, ToggleCounter) {
        let model = PlayerControlsModel()
        model.duration = 7200
        let toggles = ToggleCounter()
        let controller = PlayerInputViewController(
            engine: RemoteInputSpyEngine(), model: model,
            actions: PlayerActions(togglePlayPause: {
                toggles.count += 1
                model.isPaused.toggle()
            })
        )
        controller.loadViewIfNeeded()
        controller.attachControls(themePalette: ThemePaletteBox(
            makeControls: { _, _, _ in AnyView(EmptyView()) },
            makeSkipButton: { _, _, _, _ in AnyView(EmptyView()) },
            makeUpNextCard: { _, _, _, _ in AnyView(EmptyView()) }
        ))
        return (controller, model, toggles)
    }
    #endif
}

private final class ManualUptime {
    var now: TimeInterval = 1_000
}

#if canImport(UIKit)
@MainActor
private final class ToggleCounter {
    var count = 0
}

@MainActor
private final class RemoteInputSpyEngine: VideoEngine {
    var status: VideoEngineStatus = .ready
    var isPaused = false
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 7200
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

    func load(request: PlaybackRequest, startPosition: TimeInterval) async {}
    func play() { isPaused = false }
    func pause() { isPaused = true }
    func seek(to seconds: TimeInterval) async { currentTime = seconds }
    func stop() { status = .idle }
    func selectAudioTrack(_ track: MediaTrack?) {}
    func selectSubtitleTrack(_ track: MediaTrack?) {}
    func makeVideoOutputView() -> UIView { UIView() }
}
#endif
