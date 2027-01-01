import CoreModels
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVGuideIdleFadeTests: XCTestCase {
    private let delay: TimeInterval = 15
    private let start: TimeInterval = 1_000

    private func playingUnderGuide() -> LiveTVGuideIdleFade.Conditions {
        .init(isActive: true, hasPictureUnderGuide: true, guideHasFocus: true, isFullScreen: false, isMultiview: false,
              isSearching: false, hasPresentation: false, usesAssistiveTechnology: false, autoHide: .whilePlaying)
    }

    func testFadesOnlyOverAPlayingChannelWithNothingElseOpen() {
        XCTAssertTrue(playingUnderGuide().allowsFading)
        XCTAssertTrue(LiveTVGuideIdleFade.Conditions.blocking.allSatisfy { keyPath, value in
            var conditions = playingUnderGuide()
            conditions[keyPath: keyPath] = value
            return !conditions.allowsFading
        })
        var never = playingUnderGuide()
        never.autoHide = .never
        XCTAssertFalse(never.allowsFading)
        var pausedToo = playingUnderGuide()
        pausedToo.autoHide = .whilePlayingOrPaused
        XCTAssertTrue(pausedToo.allowsFading)
    }

    func testFadesAfterTheDelayWithoutInput() {
        var fade = LiveTVGuideIdleFade()
        fade.update(canFade: true, at: start)
        XCTAssertEqual(fade.fadeDeadline(delay: delay), start + delay)
        XCTAssertFalse(fade.fadeIfIdle(at: start + delay - 0.1, delay: delay))
        XCTAssertFalse(fade.isFaded)
        XCTAssertTrue(fade.fadeIfIdle(at: start + delay, delay: delay))
        XCTAssertTrue(fade.isFaded)
        XCTAssertNil(fade.fadeDeadline(delay: delay))
    }

    func testInputRestartsTheWait() {
        var fade = LiveTVGuideIdleFade()
        fade.update(canFade: true, at: start)
        XCTAssertFalse(fade.input(at: start + 10))
        XCTAssertFalse(fade.fadeIfIdle(at: start + delay, delay: delay))
        XCTAssertEqual(fade.fadeDeadline(delay: delay), start + 10 + delay)
        XCTAssertTrue(fade.fadeIfIdle(at: start + 10 + delay, delay: delay))
    }

    func testFirstInputWhileFadedOnlyBringsTheGuideBack() {
        var fade = LiveTVGuideIdleFade()
        fade.update(canFade: true, at: start)
        XCTAssertTrue(fade.fadeIfIdle(at: start + delay, delay: delay))

        XCTAssertTrue(fade.input(at: start + 20), "the waking press is swallowed")
        XCTAssertFalse(fade.isFaded)
        XCTAssertFalse(fade.input(at: start + 21), "the next press acts")
        XCTAssertEqual(fade.fadeDeadline(delay: delay), start + 21 + delay)
    }

    func testLosingTheConditionsShowsTheGuideWithoutSwallowingTheNextPress() {
        var fade = LiveTVGuideIdleFade()
        fade.update(canFade: true, at: start)
        XCTAssertTrue(fade.fadeIfIdle(at: start + delay, delay: delay))

        fade.update(canFade: false, at: start + 30)
        XCTAssertFalse(fade.isFaded)
        XCTAssertNil(fade.fadeDeadline(delay: delay))
        XCTAssertFalse(fade.fadeIfIdle(at: start + 100, delay: delay))
        XCTAssertFalse(fade.input(at: start + 31))
    }

    func testAFadedGuideStaysFadedWhenUIKitTakesItsFocus() {
        var unfocused = playingUnderGuide()
        unfocused.guideHasFocus = false
        XCTAssertFalse(unfocused.allowsFading(isFaded: false), "a guide without focus does not start to fade")
        XCTAssertTrue(unfocused.allowsFading(isFaded: true), "the transparent guide loses focus as it fades out")
        XCTAssertTrue(LiveTVGuideIdleFade.Conditions.blocking.filter { $0.0 != \.guideHasFocus }.allSatisfy { keyPath, value in
            var conditions = unfocused
            conditions[keyPath: keyPath] = value
            return !conditions.allowsFading(isFaded: true)
        }, "every other condition still brings it back")
    }

    func testRegainingTheConditionsWaitsAFullDelayFromThen() {
        var fade = LiveTVGuideIdleFade()
        fade.update(canFade: true, at: start)
        fade.update(canFade: false, at: start + 5)
        fade.update(canFade: true, at: start + 40)
        XCTAssertEqual(fade.fadeDeadline(delay: delay), start + 40 + delay)
        fade.update(canFade: true, at: start + 50)
        XCTAssertEqual(fade.fadeDeadline(delay: delay), start + 40 + delay, "repeating the same conditions keeps the wait")
    }
}

private extension LiveTVGuideIdleFade.Conditions {
    /// Each value that alone keeps the guide up over a playing channel.
    static var blocking: [(WritableKeyPath<Self, Bool>, Bool)] {[
        (\.isActive, false), (\.hasPictureUnderGuide, false), (\.guideHasFocus, false), (\.isFullScreen, true),
        (\.isMultiview, true), (\.isSearching, true), (\.hasPresentation, true), (\.usesAssistiveTechnology, true)
    ]}
}
