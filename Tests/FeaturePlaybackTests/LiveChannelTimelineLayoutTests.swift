#if DEBUG
import CoreModels
import XCTest
#if os(tvOS)
import UIKit
#endif

@testable import FeaturePlayback

final class LiveChannelTimelineLayoutTests: XCTestCase {
    private let ten = Date(timeIntervalSince1970: 36_000)

    func testRemoteTimelinePansBeyondItsOriginalWindowAndReversesWithoutZooming() throws {
        let initial = LiveChannelTimelineLayout(now: ten, program: nil, seekWindowSeconds: 60, behindLiveSeconds: 0)
        let now = ten.addingTimeInterval(30)
        let oldest = LiveChannelTimelineLayout(now: now, program: nil, seekWindowSeconds: 90,
                                               behindLiveSeconds: 90, preserving: initial.viewport)
        XCTAssertEqual(oldest.end.timeIntervalSince(oldest.start), 60)
        XCTAssertEqual(oldest.start, now.addingTimeInterval(-90))
        XCTAssertEqual(oldest.playing, 0)
        XCTAssertTrue(oldest.showsOldestPoint)
        let forward = LiveChannelTimelineLayout(now: now, program: nil, seekWindowSeconds: 75,
                                                behindLiveSeconds: 70, preserving: oldest.viewport)
        XCTAssertEqual(forward.start, oldest.start)
        XCTAssertEqual(forward.playing, 20.0 / 60, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(forward.seekableStart), 15.0 / 60, accuracy: 0.0001)
        let live = LiveChannelTimelineLayout(now: now, program: nil, seekWindowSeconds: 75,
                                             behindLiveSeconds: 0, preserving: forward.viewport)
        XCTAssertEqual(live.end, now)
        XCTAssertEqual(live.end.timeIntervalSince(live.start), 60)
        XCTAssertEqual(live.playing, 1)
        XCTAssertFalse(live.showsOldestPoint, "The oldest footage is offscreen, not at the left edge.")
    }

    func testNewProgrammeDoesNotReframeRemoteTimelineWhileControlsAreVisible() {
        let initial = LiveChannelTimelineLayout(
            now: ten.addingTimeInterval(-2), program: program(9, 10), seekWindowSeconds: 600, behindLiveSeconds: 0
        )
        let now = ten.addingTimeInterval(8)
        let rolled = LiveChannelTimelineLayout(
            now: now, program: program(10, 12), earlierPrograms: [program(9, 10)],
            seekWindowSeconds: 606, behindLiveSeconds: 10, preserving: initial.viewport
        )
        XCTAssertEqual(rolled.end.timeIntervalSince(rolled.start), 3_600)
        XCTAssertEqual(rolled.playing, 1 - 10.0 / 3_600, accuracy: 0.0001)
        XCTAssertEqual(rolled.boundaries.count, 1)
    }

    func testShortRemoteWindowShowsOnlyReachableHistoryWithoutZoomingIn() throws {
        let initial = LiveChannelTimelineLayout(now: ten, program: nil, seekWindowSeconds: 9,
                                                behindLiveSeconds: 0, minimumViewportDuration: 60)
        XCTAssertEqual(try XCTUnwrap(initial.seekableStart), 51.0 / 60, accuracy: 0.0001)
        let next = LiveChannelTimelineLayout(now: ten.addingTimeInterval(10), program: nil,
                                             seekWindowSeconds: 19, behindLiveSeconds: 5, preserving: initial.viewport)
        XCTAssertEqual(next.end.timeIntervalSince(next.start), 60)
        XCTAssertEqual(next.playing, 55.0 / 60, accuracy: 0.0001)
    }

    private func program(_ startHour: Double, _ endHour: Double) -> LiveChannelProgramInfo {
        LiveChannelProgramInfo(
            title: "P", start: Date(timeIntervalSince1970: startHour * 3_600),
            end: Date(timeIntervalSince1970: endHour * 3_600)
        )
    }

    func testWithoutAWindowTheBarMeasuresTheProgramme() {
        let layout = LiveChannelTimelineLayout(
            now: ten.addingTimeInterval(1_800), program: program(10, 11),
            seekWindowSeconds: nil, behindLiveSeconds: 0
        )
        XCTAssertEqual(layout.start, ten)
        XCTAssertEqual(layout.boundaries, [])
        XCTAssertNil(layout.seekableStart)
        XCTAssertEqual(layout.aired, 0.5, accuracy: 0.0001)
        XCTAssertEqual(layout.playing, 0.5, accuracy: 0.0001)
    }

    func testWindowReachesBackIntoEarlierProgrammes() {
        let layout = LiveChannelTimelineLayout(
            now: ten.addingTimeInterval(1_800), program: program(10, 11),
            earlierPrograms: [program(8, 9), program(9, 10)],
            seekWindowSeconds: 7_200, behindLiveSeconds: 1_800
        )
        // 08:00–11:00, split at 09:00 and 10:00, seekable from 08:30.
        XCTAssertEqual(layout.start, Date(timeIntervalSince1970: 8 * 3_600))
        XCTAssertEqual(layout.boundaries.count, 2)
        XCTAssertEqual(layout.boundaries[0], 1.0 / 3, accuracy: 0.0001)
        XCTAssertEqual(layout.boundaries[1], 2.0 / 3, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(layout.seekableStart), 1.0 / 6, accuracy: 0.0001)
        XCTAssertEqual(layout.aired, 2.5 / 3, accuracy: 0.0001)
        XCTAssertEqual(layout.playing, 2.0 / 3, accuracy: 0.0001)
        XCTAssertEqual(layout.maskRanges.count, 1)
    }

    func testWindowPastTheGuideRunsOnToTheWindowStart() {
        let layout = LiveChannelTimelineLayout(
            now: ten.addingTimeInterval(1_800), program: program(10, 11),
            seekWindowSeconds: 7_200, behindLiveSeconds: 0
        )
        XCTAssertEqual(layout.start, ten.addingTimeInterval(-5_400))
        XCTAssertEqual(layout.boundaries.count, 1)
        XCTAssertEqual(try XCTUnwrap(layout.seekableStart), 0, accuracy: 0.0001)
    }

    func testVeryDeepWindowIsCappedToTheLookback() {
        let now = ten.addingTimeInterval(1_800)
        let layout = LiveChannelTimelineLayout(
            now: now, program: program(10, 11),
            seekWindowSeconds: 24 * 3_600, behindLiveSeconds: 0
        )
        XCTAssertEqual(layout.start, now.addingTimeInterval(-LiveChannelTimelineLayout.maximumLookback))
    }

    func testWindowWithoutGuideFillsToTheEdge() {
        let layout = LiveChannelTimelineLayout(
            now: ten, program: nil, seekWindowSeconds: 600, behindLiveSeconds: 150
        )
        XCTAssertEqual(layout.start, ten.addingTimeInterval(-600))
        XCTAssertEqual(layout.aired, 1)
        XCTAssertEqual(layout.playing, 0.75, accuracy: 0.0001)
    }
}
#endif

#if DEBUG
final class LiveChannelTimelineScrubTests: XCTestCase {
    #if os(tvOS)
    @MainActor
    func testRemotePanCannotBeginWhenTheTimelineIsInactive() {
        let view = LiveChannelTimelineScrubPan.ObserverView()
        let pan = UIPanGestureRecognizer()
        XCTAssertFalse(view.gestureRecognizerShouldBegin(pan))
        view.isEnabled = true
        XCTAssertTrue(view.gestureRecognizerShouldBegin(pan))
        view.isEnabled = false
        XCTAssertFalse(view.gestureRecognizerShouldBegin(pan))
    }
    #endif
    func testShortBrushConsumesMoveCommandWithoutSeekingUnlessPaused() {
        var scrub = LiveChannelTimelineScrub()
        scrub.begin(behindLive: 0)
        scrub.change(translationX: -40, translationY: 2, speed: 2_000, windowSeconds: 3_600, contactDuration: 0.060)
        XCTAssertTrue(scrub.handledHorizontalPan)
        XCTAssertEqual(scrub.end(gestureEnded: true), .none)

        scrub.begin(behindLive: 0)
        scrub.change(translationX: -333, translationY: 2, speed: 2_000, windowSeconds: 3_600, contactDuration: 0.030)
        scrub.change(translationX: -544, translationY: 2, speed: 2_000, windowSeconds: 3_600, contactDuration: 0.045)
        XCTAssertTrue(scrub.handledHorizontalPan)
        XCTAssertEqual(scrub.end(gestureEnded: true), .none)

        scrub.begin(behindLive: 0)
        scrub.change(translationX: -40, translationY: 2, speed: 100, windowSeconds: 3_600, isPaused: true, contactDuration: 0.015)
        XCTAssertEqual(scrub.end(gestureEnded: true), .commit)
    }

    func testReturnToOriginDiscardsPlayingPreviewButPreservesPreciseScrubs() {
        var scrub = LiveChannelTimelineScrub()
        for paused in [false, true] {
            scrub.begin(behindLive: 30)
            scrub.change(translationX: -150, translationY: 0, speed: 2000, windowSeconds: 3600,
                         isPaused: paused, contactDuration: 0.060)
            XCTAssertNotNil(scrub.behindLive)
            scrub.change(translationX: -10, translationY: 0, speed: 0, windowSeconds: 3600,
                         isPaused: paused, contactDuration: 0.090)
            XCTAssertEqual(scrub.end(gestureEnded: true), paused ? .commit : .cancel)
            XCTAssertNil(scrub.behindLive)
        }
    }

    func testHorizontalSwipePreviewsAndCommitsOnLift() throws {
        var scrub = LiveChannelTimelineScrub()
        scrub.begin(behindLive: 0)
        // Below the axis lock: nothing previews yet.
        scrub.change(translationX: -10, translationY: 0, speed: 100, windowSeconds: 3_600, contactDuration: 0.015)
        XCTAssertNil(scrub.behindLive)
        // Left swipe: back into the window.
        scrub.change(translationX: -40, translationY: 2, speed: 100, windowSeconds: 3_600, contactDuration: 0.030)
        scrub.change(translationX: -240, translationY: 4, speed: 100, windowSeconds: 3_600, contactDuration: 0.060)
        let preview = try XCTUnwrap(scrub.behindLive)
        XCTAssertGreaterThan(preview, 0)
        XCTAssertEqual(scrub.end(gestureEnded: true), .commit)
        XCTAssertNil(scrub.behindLive)
    }

    func testVerticalSwipeNeverScrubs() {
        var scrub = LiveChannelTimelineScrub()
        scrub.begin(behindLive: 30)
        scrub.change(translationX: 5, translationY: 60, speed: 100, windowSeconds: 3_600, contactDuration: 0.015)
        scrub.change(translationX: 200, translationY: 80, speed: 100, windowSeconds: 3_600, contactDuration: 0.090)
        XCTAssertNil(scrub.behindLive)
        XCTAssertEqual(scrub.end(gestureEnded: true), .none)
    }

    func testScrubStaysInsideTheWindow() throws {
        var scrub = LiveChannelTimelineScrub()
        scrub.begin(behindLive: 50)
        scrub.change(translationX: -30, translationY: 0, speed: 5_000, windowSeconds: 60, contactDuration: 0.030)
        scrub.change(translationX: -3_000, translationY: 0, speed: 5_000, windowSeconds: 60, contactDuration: 0.060)
        XCTAssertEqual(try XCTUnwrap(scrub.behindLive), 60)
        scrub.change(translationX: 6_000, translationY: 0, speed: 5_000, windowSeconds: 60, contactDuration: 0.090)
        XCTAssertEqual(try XCTUnwrap(scrub.behindLive), 0)
    }

    func testRemotePanKeepsItsSensitivityButHonorsTheLatestSeekLimit() throws {
        var scrub = LiveChannelTimelineScrub()
        scrub.begin(behindLive: 60)
        scrub.change(translationX: -90, translationY: 0, speed: 100, windowSeconds: 3_600, contactDuration: 0.060)
        let locked = try XCTUnwrap(scrub.behindLive)
        scrub.change(translationX: -190, translationY: 0, speed: 100, windowSeconds: 3_600, contactDuration: 0.090)
        let first = try XCTUnwrap(scrub.behindLive)
        scrub.change(translationX: -290, translationY: 0, speed: 100, windowSeconds: 7_200, contactDuration: 0.120)
        XCTAssertEqual(try XCTUnwrap(scrub.behindLive) - first, first - locked, accuracy: 0.0001)
        scrub.change(translationX: -291, translationY: 0, speed: 100, windowSeconds: 65, contactDuration: 0.150)
        XCTAssertEqual(scrub.behindLive, 65)
        XCTAssertEqual(scrub.end(gestureEnded: true), .commit)
    }
}
#endif
