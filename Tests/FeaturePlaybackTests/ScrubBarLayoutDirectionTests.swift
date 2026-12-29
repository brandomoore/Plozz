#if canImport(SwiftUI) && canImport(UIKit)
import CoreUI
import SwiftUI
import UIKit
import XCTest
@testable import FeaturePlayback

/// The scrub timeline places its playhead by physical position, and the Siri Remote
/// pan that drives it is physical too. Rendering the real timeline (bar, knob and time
/// labels) under both layout directions proves they stay together, growing left to
/// right with the swipe, whatever language the system uses.
@MainActor
final class ScrubBarLayoutDirectionTests: XCTestCase {
    private let width = 400
    private let barHeight = 44
    private let labelsTop = 52
    private let height = 82

    func testPlayedFillAndKnobFollowTimeLeftToRightInEveryLayoutDirection() throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let image = try render(direction)
            let middle = barHeight / 2
            let played = image.red(x: 50, y: middle)
            let unplayed = image.red(x: 300, y: middle)
            XCTAssertGreaterThan(
                played, unplayed,
                "\(direction): the played part of the track is on the left, where time starts"
            )
            // 25% of 400pt is x = 100: the white knob sits there and nowhere near the right edge.
            XCTAssertGreaterThan(image.red(x: 100, y: middle), 240, "\(direction): knob at the playhead")
            XCTAssertLessThan(image.red(x: 380, y: middle), unplayed + 8, "\(direction): nothing bright at the far end")
        }
    }

    func testCurrentTimeStaysOverKnobAndRemainingTimeStaysOnTheRightInEveryLayoutDirection() throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let image = try render(direction)
            let runs = image.brightRuns(rows: labelsTop..<height, threshold: 90, gap: 14)
            XCTAssertEqual(runs.count, 2, "\(direction): one current-time label and one remaining-time label")
            guard runs.count == 2 else { continue }
            let current = runs[0]
            let remaining = runs[1]
            // 25% of 400pt is x = 100: the current time is centred on the knob.
            XCTAssertEqual(Double(current.lowerBound + current.upperBound) / 2, 100, accuracy: 8,
                           "\(direction): current time centred over the knob")
            XCTAssertGreaterThan(remaining.lowerBound, 250, "\(direction): remaining time is on the right")
            XCTAssertGreaterThanOrEqual(remaining.upperBound, width - 8, "\(direction): remaining time ends at the right edge")
        }
    }

    private func render(_ direction: LayoutDirection) throws -> Pixels {
        let model = PlayerControlsModel()
        model.duration = 100
        model.currentSeconds = 25
        model.bufferedSeconds = 0
        model.controlsVisible = true
        return try pixels(
            PlayerTimeline(model: model, palette: .dark, leadingInset: 0, trailingInset: 0)
                .frame(width: CGFloat(width), height: CGFloat(height))
                .environment(\.layoutDirection, direction)
                .environment(\.plozzReducePanelGlass, true)
                .background(.black)
        )
    }

    private struct Pixels {
        let width: Int
        let bytes: [UInt8]
        func red(x: Int, y: Int) -> Int { Int(bytes[(y * width + x) * 4]) }

        /// Horizontal runs of columns holding a bright pixel in `rows`, merging runs
        /// closer than `gap` so the glyphs of one label form one run.
        func brightRuns(rows: Range<Int>, threshold: Int, gap: Int) -> [ClosedRange<Int>] {
            let columns = (0..<width).filter { x in rows.contains { red(x: x, y: $0) > threshold } }
            var runs: [ClosedRange<Int>] = []
            for x in columns {
                if let last = runs.last, x - last.upperBound <= gap {
                    runs[runs.count - 1] = last.lowerBound...x
                } else {
                    runs.append(x...x)
                }
            }
            return runs
        }
    }

    private func pixels(_ view: some View) throws -> Pixels {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return Pixels(width: image.width, bytes: bytes)
    }
}
#endif
