import XCTest
@testable import CoreModels

final class SubtitleCueStoreTests: XCTestCase {

    private func textCue(_ id: Int, _ start: Double, _ end: Double,
                         alignment: SubtitleAlignment? = nil) -> SubtitleCue {
        SubtitleCue(id: id, start: start, end: end,
                    body: .text(SubtitleText("cue \(id)", alignment: alignment)))
    }

    func testCueEqualityIncludesTextAndPresentationChanges() {
        let original = textCue(1, 1, 3)
        XCTAssertEqual(original, original)
        for text in [
            SubtitleText("Replacement"),
            SubtitleText("cue 1", isItalic: true),
            SubtitleText("cue 1", isBold: true),
            SubtitleText("cue 1", alignment: .topCenter),
            SubtitleText(runs: [.init("cue 1", color: .yellow)])
        ] {
            var revised = original
            revised.body = .text(text)
            XCTAssertNotEqual(original, revised)
        }
    }

    // MARK: Indexed query parity with the naive filter

    func testActiveMatchesNaiveAcrossTimeline() {
        let cues = [
            textCue(1, 0.0, 2.0),
            textCue(2, 1.5, 3.0),     // overlaps cue 1
            textCue(3, 3.0, 3.5),     // short cue right after
            textCue(4, 3.0, 9.0),     // long cue spanning many others (back-scan window)
            textCue(5, 5.0, 6.0),
            textCue(6, 8.9, 9.0)
        ]
        let store = SubtitleCueStore(cues: cues)
        var t = -1.0
        while t <= 10.0 {
            let indexed = store.active(at: t).map(\.id).sorted()
            let naive = cues.active(at: t).map(\.id).sorted()
            XCTAssertEqual(indexed, naive, "mismatch at t=\(t)")
            t += 0.05
        }
    }

    func testStartInclusiveEndExclusive() {
        let store = SubtitleCueStore(cues: [textCue(1, 1.0, 2.0)])
        XCTAssertEqual(store.active(at: 1.0).map(\.id), [1], "start is inclusive")
        XCTAssertEqual(store.active(at: 2.0).map(\.id), [], "end is exclusive")
        XCTAssertEqual(store.active(at: 1.999).map(\.id), [1])
    }

    func testPacketAndPictureTimebasesAgreeAtOnePictureCueBoundaries() {
        let milliseconds = [959, 1001, 1043, 1084, 1126, 1168, 1210, 1251, 1293]
        let cues = zip(milliseconds, milliseconds.dropFirst()).map { start, end in
            let pts = Double(start) * 0.001
            return textCue(start, pts, pts + Double(end - start) / 1000)
        }
        let store = SubtitleCueStore(cues: cues)
        for delay in [0, 250, -250] {
            let offset = Double(delay) / 1000
            for (index, ms) in milliseconds.enumerated() {
                let picture = Double(ms + delay) / 1000
                let expected = index < cues.count ? [ms] : []
                let before = index > 0 ? [milliseconds[index - 1]] : []
                for (time, active) in [(picture, expected), (picture - 1 / 90_000.0, before)] {
                    XCTAssertEqual(store.active(at: time, offset: offset).map(\.id), active)
                    XCTAssertEqual(cues.active(at: time, offset: offset).map(\.id), active)
                }
            }
        }
    }

    func testDelayAndPacketDurationDoNotHoldTheOutgoingLineForAnExtraPicture() {
        let start = Double(30_906) * 0.001
        let cue = textCue(1, start, start + 0.042)
        let timeline = SubtitleCueStore(cues: [cue])
        XCTAssertEqual(timeline.active(at: 31.047, offset: 0.1), [cue])
        XCTAssertTrue(timeline.active(at: 31.048, offset: 0.1).isEmpty)
    }

    func testBeforeFirstAndAfterLastAreEmpty() {
        let store = SubtitleCueStore(cues: [textCue(1, 5.0, 6.0), textCue(2, 7.0, 8.0)])
        XCTAssertTrue(store.active(at: 0.0).isEmpty)
        XCTAssertTrue(store.active(at: 100.0).isEmpty)
        XCTAssertTrue(store.active(at: 6.5).isEmpty, "gap between cues")
    }

    func testOffsetShiftsActivation() {
        let store = SubtitleCueStore(cues: [textCue(1, 10.0, 12.0)])
        XCTAssertTrue(store.active(at: 10.0, offset: 2.0).isEmpty)
        XCTAssertEqual(store.active(at: 12.0, offset: 2.0).map(\.id), [1])
    }

    func testSubframeDialogueGapKeepsPreviousLineWithoutMovingNextStart() {
        let first = textCue(1, 16.819, 19.720)
        let second = textCue(2, 19.755, 21.795)
        let store = SubtitleCueStore(cues: [second, first])
        let frame = 1001.0 / 24000
        XCTAssertTrue(store.active(at: 19.73).isEmpty)
        XCTAssertTrue(store.active(at: 19.73, dialogueFrameDuration: 1.0 / 30).isEmpty)
        XCTAssertEqual(store.active(at: 20.73, offset: 1, dialogueFrameDuration: frame), [first])
        XCTAssertEqual(store.active(at: 20.755, offset: 1, dialogueFrameDuration: frame), [second])
        XCTAssertTrue(store.active(at: 21.795, dialogueFrameDuration: frame).isEmpty)
    }

    func testTinyDialogueOverlapSwitchesOnceWithoutFlashingTwoLines() {
        let first = textCue(1, 1, 2.015), next = textCue(2, 2, 3)
        let store = SubtitleCueStore(cues: [first, next])
        XCTAssertEqual(store.active(at: 2), [first, next])
        XCTAssertEqual(store.active(at: 2.49, offset: 0.5, dialogueFrameDuration: 0.04), [first])
        XCTAssertEqual(store.active(at: 2.5, offset: 0.5, dialogueFrameDuration: 0.04), [next])
        var voice = next
        voice.body = .text(.init("Aside", isItalic: true))
        for cues in [[first, voice], [first, textCue(2, 2, 3, alignment: .topCenter)],
                     [textCue(1, 1, 2.04), next], [first, next, textCue(3, 2, 4)]] {
            XCTAssertEqual(SubtitleCueStore(cues: cues).active(at: 2, dialogueFrameDuration: 0.04), cues)
        }
    }

    func testDialogueContinuityPreservesFullFramesFastEffectsAndPositionedClears() {
        let first = textCue(1, 1, 2)
        let second = textCue(2, 2.035, 3)
        let sign = textCue(3, 1, 2, alignment: .topLeft)
        let effect = SubtitleCue(id: 4, start: 1, end: 2, body: .text(.init("Effect", rawASS: "{\\fad(0,50)}Effect")))
        for cues in [[first, textCue(2, 2.04, 3)], [textCue(1, 1.9, 2), second],
                     [first, textCue(2, 2.035, 2.1)], [sign, second], [effect, second],
                     [textCue(5, 0, 1.5), textCue(6, 0.1, 0.8), first, second],
                     [first, second, textCue(6, 2.5, 4)]] {
            XCTAssertTrue(SubtitleCueStore(cues: cues).active(at: 2.01, dialogueFrameDuration: 0.04).isEmpty)
        }
    }

    func testUnsortedInputIsHandled() {
        let store = SubtitleCueStore(cues: [
            textCue(3, 6.0, 7.0), textCue(1, 1.0, 2.0), textCue(2, 3.0, 4.0)
        ])
        XCTAssertEqual(store.active(at: 1.5).map(\.id), [1])
        XCTAssertEqual(store.active(at: 6.5).map(\.id), [3])
    }

    func testEmptyStore() {
        let store = SubtitleCueStore(cues: [])
        XCTAssertTrue(store.isEmpty)
        XCTAssertTrue(store.active(at: 1.0).isEmpty)
    }

    // MARK: Timeline change detection (cue-boundary crossings)

    @MainActor
    func testTimelineEmitsOnlyOnBoundaryCrossings() {
        let store = SubtitleCueStore(cues: [textCue(1, 1.0, 2.0), textCue(2, 5.0, 6.0)])
        let timeline = SubtitleCueTimeline(store: store)

        XCTAssertTrue(timeline.update(to: 0.0))          // empty → still a first emit
        XCTAssertFalse(timeline.update(to: 0.5))         // still empty, no change
        XCTAssertTrue(timeline.update(to: 1.0))          // cue 1 turns on
        XCTAssertEqual(timeline.active.map(\.id), [1])
        XCTAssertFalse(timeline.update(to: 1.5))         // still cue 1, no change
        XCTAssertTrue(timeline.update(to: 2.0))          // cue 1 turns off
        XCTAssertTrue(timeline.active.isEmpty)
        XCTAssertTrue(timeline.update(to: 5.2))          // cue 2 turns on
        XCTAssertEqual(timeline.active.map(\.id), [2])
    }

    @MainActor
    func testTimelineOffsetChangeForcesRecompute() {
        let store = SubtitleCueStore(cues: [textCue(1, 10.0, 12.0)])
        let timeline = SubtitleCueTimeline(store: store)
        _ = timeline.update(to: 10.5)
        XCTAssertEqual(timeline.active.map(\.id), [1])
        timeline.offset = 2.0                            // now cue starts at 12.0
        XCTAssertTrue(timeline.update(to: 10.5))         // offset change re-emits
        XCTAssertTrue(timeline.active.isEmpty)
    }

    @MainActor
    func testTimelineReplaceClearsSignature() {
        let timeline = SubtitleCueTimeline(store: SubtitleCueStore(cues: [textCue(1, 1.0, 2.0)]))
        _ = timeline.update(to: 1.5)
        XCTAssertEqual(timeline.active.map(\.id), [1])
        timeline.replace(store: SubtitleCueStore(cues: [textCue(9, 1.0, 2.0)]))
        XCTAssertTrue(timeline.update(to: 1.5))
        XCTAssertEqual(timeline.active.map(\.id), [9])
    }
}
