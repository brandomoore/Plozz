import XCTest
import CoreModels

@testable import FeaturePlayback

final class ControlsAutoHidePolicyTests: XCTestCase {

    func testAutoHideConsumesOnlyOneBackPressWithinTheGraceWindow() {
        let hiddenAt = ContinuousClock.now
        var backGuard = ControlsAutoHidePolicy.BackGuard()
        backGuard.arm(at: hiddenAt)

        XCTAssertTrue(backGuard.consumeBack(at: hiddenAt.advanced(by: .milliseconds(499))))
        XCTAssertFalse(backGuard.consumeBack(at: hiddenAt.advanced(by: .milliseconds(499))))
    }

    func testBackExitsAtTheGraceDeadlineOrWithoutAnAutomaticHide() {
        let hiddenAt = ContinuousClock.now
        var backGuard = ControlsAutoHidePolicy.BackGuard()
        XCTAssertFalse(backGuard.consumeBack(at: hiddenAt))

        backGuard.arm(at: hiddenAt)
        XCTAssertFalse(backGuard.consumeBack(at: hiddenAt.advanced(by: .milliseconds(500))))
    }

    func testResetClearsGraceWhenControlsAreRevealedOrManuallyDismissed() {
        let hiddenAt = ContinuousClock.now
        var backGuard = ControlsAutoHidePolicy.BackGuard()
        backGuard.arm(at: hiddenAt)
        backGuard.reset()

        XCTAssertFalse(backGuard.consumeBack(at: hiddenAt))
    }

    func testPausedOptInReturnsFocusBeforeHidingButNotDuringInteraction() {
        func outcome(scrubbing: Bool = false, menu: Bool = false) -> ControlsAutoHidePolicy.Outcome {
            ControlsAutoHidePolicy.outcome(focus: .controlBar, isScrubbing: scrubbing, isPaused: true,
                                           isPanelOpen: menu, mode: .whilePlayingOrPaused)
        }
        XCTAssertEqual(outcome(), .returnFocusThenHide)
        XCTAssertEqual(outcome(scrubbing: true), .stayVisible)
        XCTAssertEqual(outcome(menu: true), .stayVisible)
        XCTAssertEqual(ControlsAutoHidePolicy.outcome(focus: .surface, isScrubbing: false, isPaused: false,
                                                      isPanelOpen: false, mode: .never), .stayVisible)
    }

    func testLegacyProfileKeepsPausedControlsAndOptInRoundTrips() throws {
        var settings = try JSONDecoder().decode(PlaybackSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(settings.controlsAutoHide.allowsHiding(paused: false))
        XCTAssertFalse(settings.controlsAutoHide.allowsHiding(paused: true))
        settings.controlsAutoHide = .whilePlayingOrPaused
        let saved = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(PlaybackSettings.self, from: saved).controlsAutoHide, .whilePlayingOrPaused)
    }

    // MARK: hideDate — playback grace and input floors

    func testLongLoadHidesOneSecondAfterLoadFinishes() {
        // Load took much longer than the 4s input floor: the input floor is
        // already in the past, so hide is gated by loadDone + 1s.
        let inputAt = Date()
        let loadDoneAt = inputAt.addingTimeInterval(10) // 10s load
        let hideAt = ControlsAutoHidePolicy.hideDate(loadDoneAt: loadDoneAt, inputAt: inputAt)
        XCTAssertEqual(hideAt.timeIntervalSince(loadDoneAt), 1.0, accuracy: 0.0001,
                       "a long load hides 1s after the picture is up")
        XCTAssertEqual(hideAt.timeIntervalSince(inputAt), 11.0, accuracy: 0.0001)
    }

    func testShortLoadHonorsFourSecondInputFloor() {
        // Load finished almost immediately: the 4s-since-input floor dominates so
        // the controls the viewer summoned stay for the full 4s.
        let inputAt = Date()
        let loadDoneAt = inputAt.addingTimeInterval(0.2) // near-instant load
        let hideAt = ControlsAutoHidePolicy.hideDate(loadDoneAt: loadDoneAt, inputAt: inputAt)
        XCTAssertEqual(hideAt.timeIntervalSince(inputAt), 4.0, accuracy: 0.0001,
                       "a short load still holds the full 4s after the last input")
    }

    func testTransportAndResumeUseDeviceDelayWithoutShorteningReadingTime() {
        let press = Date(timeIntervalSince1970: 100)
        func delay(_ seconds: TimeInterval, load: TimeInterval? = nil, info: Bool = false, episodes: Bool = false) -> TimeInterval {
            ControlsAutoHidePolicy.hideDate(
                loadDoneAt: load.map { press.addingTimeInterval($0) }, inputAt: press, delay: seconds,
                infoCardOpen: info, episodeBrowserOpen: episodes
            ).timeIntervalSince(press)
        }
        for tick in 0...40 {
            let seconds = Double(tick) / 4
            XCTAssertEqual(delay(seconds), seconds)
        }
        XCTAssertEqual(delay(0, load: 5), 0)
        XCTAssertEqual(delay(0.25, load: 5), 5.25)
        XCTAssertEqual(delay(4, load: 5), 6)
        XCTAssertEqual(delay(0, info: true), 9)
        XCTAssertEqual(delay(10, info: true), 10)
        XCTAssertEqual(delay(0, episodes: true), 15)
    }

    func testFloorsExactlyAtCrossover() {
        // load+1 == input+4 when the load took exactly 3s.
        let inputAt = Date()
        let loadDoneAt = inputAt.addingTimeInterval(3.0)
        let hideAt = ControlsAutoHidePolicy.hideDate(loadDoneAt: loadDoneAt, inputAt: inputAt)
        XCTAssertEqual(hideAt.timeIntervalSince(inputAt), 4.0, accuracy: 0.0001)
    }

    func testInfoCardHoldsALongerInputFloor() {
        // The Info card is read, not operated, so the floor is longer than the 4s
        // that suits a row of buttons.
        let inputAt = Date()
        let loadDoneAt = inputAt.addingTimeInterval(0.2) // near-instant load
        let hideAt = ControlsAutoHidePolicy.hideDate(
            loadDoneAt: loadDoneAt, inputAt: inputAt, infoCardOpen: true
        )
        XCTAssertEqual(hideAt.timeIntervalSince(inputAt),
                       ControlsAutoHidePolicy.minSinceInputWithInfoCard, accuracy: 0.0001,
                       "the card gets its own, longer floor")
        XCTAssertGreaterThan(ControlsAutoHidePolicy.minSinceInputWithInfoCard,
                             ControlsAutoHidePolicy.minSinceInput)
    }

    func testInfoCardFloorStillLosesToASlowLoad() {
        // The card extends the INPUT floor only; a load that finishes even later
        // still governs, exactly as for the transport.
        let inputAt = Date()
        let loadDoneAt = inputAt.addingTimeInterval(20)
        let hideAt = ControlsAutoHidePolicy.hideDate(
            loadDoneAt: loadDoneAt, inputAt: inputAt, infoCardOpen: true
        )
        XCTAssertEqual(hideAt.timeIntervalSince(loadDoneAt),
                       ControlsAutoHidePolicy.postLoadGrace, accuracy: 0.0001)
    }

    func testDefaultFloorIsUnchangedWithoutTheInfoCard() {
        // Regression guard: adding the card's floor must not move the normal one.
        let inputAt = Date()
        let loadDoneAt = inputAt.addingTimeInterval(0.2)
        XCTAssertEqual(
            ControlsAutoHidePolicy.hideDate(loadDoneAt: loadDoneAt, inputAt: inputAt),
            ControlsAutoHidePolicy.hideDate(loadDoneAt: loadDoneAt, inputAt: inputAt, infoCardOpen: false)
        )
    }

    func testEpisodeBrowserHoldsFifteenSecondsFromTheLastInput() {
        let inputAt = Date()
        let loadDoneAt = inputAt.addingTimeInterval(0.2)
        let hideAt = ControlsAutoHidePolicy.hideDate(
            loadDoneAt: loadDoneAt, inputAt: inputAt, infoCardOpen: true, episodeBrowserOpen: true
        )
        XCTAssertEqual(hideAt.timeIntervalSince(inputAt), 15, accuracy: 0.0001)
        let nextInputAt = inputAt.addingTimeInterval(8)
        XCTAssertEqual(ControlsAutoHidePolicy.hideDate(
            loadDoneAt: loadDoneAt, inputAt: nextInputAt, infoCardOpen: true, episodeBrowserOpen: true
        ).timeIntervalSince(inputAt), 23, accuracy: 0.0001)
    }

    func testLeavingEpisodesRestoresOtherCardAndTransportTimeouts() {
        let inputAt = Date()
        let loadDoneAt = inputAt.addingTimeInterval(0.2)
        XCTAssertEqual(ControlsAutoHidePolicy.hideDate(
            loadDoneAt: loadDoneAt, inputAt: inputAt, infoCardOpen: true, episodeBrowserOpen: false
        ).timeIntervalSince(inputAt), 9, accuracy: 0.0001)
        XCTAssertEqual(ControlsAutoHidePolicy.hideDate(
            loadDoneAt: loadDoneAt, inputAt: inputAt, episodeBrowserOpen: false
        ).timeIntervalSince(inputAt), 4, accuracy: 0.0001)
        XCTAssertEqual(ControlsAutoHidePolicy.hideDate(
            loadDoneAt: inputAt.addingTimeInterval(20), inputAt: inputAt, episodeBrowserOpen: true
        ).timeIntervalSince(inputAt), 21, accuracy: 0.0001)
    }

    // MARK: outcome — interaction pins beat focus routing

    func testScrubbingStaysVisibleRegardlessOfFocus() {
        XCTAssertEqual(
            ControlsAutoHidePolicy.outcome(focus: .surface, isScrubbing: true, isPaused: false, isPanelOpen: false),
            .stayVisible)
    }

    func testPausedStaysVisible() {
        XCTAssertEqual(
            ControlsAutoHidePolicy.outcome(focus: .surface, isScrubbing: false, isPaused: true, isPanelOpen: false),
            .stayVisible)
    }

    func testOpenPanelStaysVisibleEvenInControlBar() {
        XCTAssertEqual(
            ControlsAutoHidePolicy.outcome(focus: .controlBar, isScrubbing: false, isPaused: false, isPanelOpen: true),
            .stayVisible)
    }

    func testIdleOnSurfaceHides() {
        XCTAssertEqual(
            ControlsAutoHidePolicy.outcome(focus: .surface, isScrubbing: false, isPaused: false, isPanelOpen: false),
            .hide)
    }

    func testIdleInControlBarReturnsFocusThenHides() {
        XCTAssertEqual(
            ControlsAutoHidePolicy.outcome(focus: .controlBar, isScrubbing: false, isPaused: false, isPanelOpen: false),
            .returnFocusThenHide)
    }

    func testFocusedSkipButtonKeepsTransport() {
        XCTAssertEqual(
            ControlsAutoHidePolicy.outcome(focus: .skipButton, isScrubbing: false, isPaused: false, isPanelOpen: false),
            .keepForAffordance)
    }

    func testFocusedUpNextKeepsTransport() {
        XCTAssertEqual(
            ControlsAutoHidePolicy.outcome(focus: .upNext, isScrubbing: false, isPaused: false, isPanelOpen: false),
            .keepForAffordance)
    }

    // MARK: Play/Pause — viewer input, whichever path delivered it

    func testPlayPauseRevealsTransportFromSurfaceAndControlBar() {
        XCTAssertTrue(ControlsAutoHidePolicy.playPauseRevealsTransport(focus: .surface))
        XCTAssertTrue(ControlsAutoHidePolicy.playPauseRevealsTransport(focus: .controlBar),
                      "a resume in the bar must restart the countdown so the bar can time out")
    }

    func testPlayPauseLeavesFocusedSkipAndUpNextOwningTheScreen() {
        XCTAssertFalse(ControlsAutoHidePolicy.playPauseRevealsTransport(focus: .skipButton))
        XCTAssertFalse(ControlsAutoHidePolicy.playPauseRevealsTransport(focus: .upNext))
    }
}
