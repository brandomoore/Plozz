import Foundation
import XCTest

/// The horizontal timeline shift on the production-wired Live TV screen (`PlozzFocusHost`
/// `--live-root-fixture --visual-focus-fixture --live-root-pinned-guide`), read from the fixture recorder's per-frame
/// samples of the guide's presentation layer (what the render server shows, not the model value).
///
/// A shift is the run of frames in which the timeline offset changes. Every shift must be one standard, monotonic
/// ease-out of 100 ms (the parameter `t` of the bezier is the curve's own progress), with the focus on its target.
@MainActor
final class GuideShiftAnimationRemoteTests: XCTestCase {
    private struct Frame {
        let time: Double      // CACurrentMediaTime at the sample
        let offset: Double    // presentation-layer bounds.minX of the guide
        let focused: Bool     // the focus target's frame is visible and is the native focus
    }

    private struct Shift {
        let frames: [Frame]   // the frame before the first change, then every frame up to the settled one
        var distance: Double { frames.last!.offset - frames.first!.offset }
        var steps: [Double] { zip(frames.dropFirst(), frames).map { $0.offset - $1.offset } }
        /// The longest wait between two samples: a main-thread stall shows as a gap, not as a smooth step.
        var gapAfterFirstChange: Double { zip(frames.dropFirst(2), frames.dropFirst()).map { $0.time - $1.time }.max() ?? 0 }
        /// First changed frame to the settled frame, plus one frame of presentation.
        var duration: Double { frames.last!.time - frames[1].time }
    }

    private static let budget = 0.100
    private static let frameAllowance = 1.0 / 60.0

    func testTimelineShiftIsOneEvenMonotonicMoveWithinTheBudget() throws {
        let directory = URL(fileURLWithPath: "/tmp/plozz-guide-shift-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--live-root-fixture", "--visual-focus-fixture", "--live-root-pinned-guide"]
        app.launchEnvironment["PLOZZ_GUIDE_PROFILE_DIR"] = directory.path
        app.launchEnvironment["PLOZZ_GUIDE_PROFILE_TRACE"] = "0"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["live-tv-channel-channels-1"].waitForExistence(timeout: 20))
        if app.buttons["live-tv-heading"].hasFocus { XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.8) }
        XCUIRemote.shared.press(.right)
        Thread.sleep(forTimeInterval: 1.0)
        // Right along the programmes (each press that reaches the edge shifts the timeline), then back Left.
        for _ in 0..<14 { XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.5) }
        for _ in 0..<14 { XCUIRemote.shared.press(.left); Thread.sleep(forTimeInterval: 0.5) }
        try "1".write(to: directory.appendingPathComponent("checkpoint-request"), atomically: true, encoding: .utf8)
        let url = directory.appendingPathComponent("app-1.tsv")
        let deadline = Date().addingTimeInterval(8)
        while !FileManager.default.fileExists(atPath: url.path), Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        let text = try String(contentsOf: url, encoding: .utf8)
        let copy = URL(fileURLWithPath: "/tmp/guide-shift-last.tsv")
        try? FileManager.default.removeItem(at: copy)
        try? FileManager.default.copyItem(at: url, to: copy)

        let frames: [Frame] = text.split(separator: "\n").compactMap { line in
            let field = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard field.count >= 12, field[0] == "frame", let time = Double(field[1]), let offset = Double(field[11]) else { return nil }
            return Frame(time: time, offset: offset, focused: field[7] == "1")
        }
        XCTAssertGreaterThan(frames.count, 100, "The fixture recorder wrote too few frame samples")
        let shifts = Self.shifts(in: frames)
        let large = shifts.filter { abs($0.distance) > 100 }
        XCTAssertGreaterThanOrEqual(large.count, 3, "Expected several timeline shifts, found \(shifts.map(\.distance))")
        var verified = 0
        for shift in large {
            let steps = shift.steps
            let samples = shift.frames.dropFirst()
            let summary = "distance \(Int(shift.distance)) first-to-last \(Int(shift.duration * 1000)) ms "
                + "longest gap after the first change \(Int(shift.gapAfterFirstChange * 1000)) ms steps \(steps.map { Int($0) })"
            print("GUIDESHIFT \(summary)")
            let sign = shift.distance < 0 ? -1.0 : 1.0
            XCTAssertTrue(steps.allSatisfy { $0 * sign >= 0 }, "not monotonic: \(summary)")
            // The focus highlight stays on its target for the whole move.
            XCTAssertTrue(samples.allSatisfy(\.focused), "focus left its target mid-move: \(summary)")
            // The move is the standard 100 ms ease-out, rendered by the system: every sample in the middle of it implies
            // the same start time on that curve, however late a busy main thread took the sample.
            let from = shift.frames[0].offset
            let to = shift.frames.last!.offset
            let starts = samples.compactMap { frame -> Double? in
                let progress = (frame.offset - from) / (to - from)
                guard progress > 0.03, progress < 0.97 else { return nil }
                return frame.time - Self.budget * Self.elapsedFraction(forProgress: progress)
            }
            if starts.count >= 2 {
                verified += 1
                let spread = starts.max()! - starts.min()!
                XCTAssertLessThanOrEqual(spread, 0.012,
                    "the shift does not follow one 100 ms ease-out (start times spread \(Int(spread * 1000)) ms): \(summary)")
            }
            // Never longer than the budget (+ a frame) once it has started moving, and no stall that outlasts it.
            XCTAssertLessThanOrEqual(shift.duration, Self.budget + Self.frameAllowance, "outlasts ~100 ms: \(summary)")
        }
        XCTAssertGreaterThanOrEqual(verified, 4, "too few shifts had samples inside the move to verify the curve")
    }

    /// UIKit's standard ease-out, cubic-bezier(0, 0, 0.58, 1): the fraction of the duration at which `progress` is reached.
    private static func elapsedFraction(forProgress progress: Double) -> Double {
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if easeOut(x: mid) < progress { low = mid } else { high = mid }
        }
        return xOf(parameter: (low + high) / 2)
    }

    private static func bezier(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
        let u = 1 - t
        return 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t
    }

    private static func xOf(parameter t: Double) -> Double { bezier(t, 0, 0.58) }
    private static func easeOut(x t: Double) -> Double { bezier(t, 0, 1) }

    /// Runs of changing offsets, split where the offset rests for more than 0.2 s.
    private static func shifts(in frames: [Frame]) -> [Shift] {
        var result: [Shift] = []
        var current: [Frame] = []
        var lastChange = 0.0
        for (index, frame) in frames.enumerated() where index > 0 {
            let previous = frames[index - 1]
            if abs(frame.offset - previous.offset) > 0.5 {
                if current.isEmpty || frame.time - lastChange > 0.2 {
                    if current.count > 1 { result.append(Shift(frames: current)) }
                    current = [previous]
                }
                current.append(frame)
                lastChange = frame.time
            } else if !current.isEmpty, frame.time - lastChange > 0.2 {
                result.append(Shift(frames: current))
                current = []
            }
        }
        if current.count > 1 { result.append(Shift(frames: current)) }
        return result
    }
}
