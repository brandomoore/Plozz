#if os(tvOS)
import CoreGraphics
import UIKit
import XCTest
@testable import FeatureLiveTV

@MainActor
final class PrototypeGuideRulerViewTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// 1,000 pt wide: a 200 pt station column and a 10 pt gap leave 790 pt of timeline showing two hours,
    /// so a half-hour tick is 197.5 pt.
    private func makeRuler(offset: CGFloat = 0, isRTL: Bool = false) -> PrototypeGuideRulerView {
        let ruler = PrototypeGuideRulerView(offset: offset)
        ruler.frame = CGRect(x: 0, y: 0, width: 1_000, height: 44)
        ruler.configure(.init(
            start: start, now: start, width: 1_000, tickAnchor: offset, span: 6 * 3_600, viewportSeconds: 7_200,
            stationWidth: 200, columnGap: 10, fontSize: 20, showsDay: true, isRTL: isRTL,
            calendar: calendar, locale: Locale(identifier: "en_US_POSIX"), timeZone: calendar.timeZone,
            dayInk: .white, dayFill: .darkGray))
        ruler.layoutIfNeeded()
        return ruler
    }

    private func allLabels(in view: UIView) -> [UILabel] {
        var found: [UILabel] = []
        for subview in view.subviews {
            if let label = subview as? UILabel { found.append(label) } else { found += allLabels(in: subview) }
        }
        return found
    }

    private func isShown(_ label: UILabel) -> Bool {
        guard !label.isHidden, label.alpha > 0, let text = label.text, !text.isEmpty else { return false }
        return label.superview?.isHidden == false
    }

    /// Shown time labels, left to right, in the ruler's coordinates.
    private func shownLabels(_ ruler: PrototypeGuideRulerView) -> [(text: String, frame: CGRect)] {
        var shown: [(text: String, frame: CGRect)] = []
        for label in allLabels(in: ruler) where isShown(label) {
            let frame = label.convert(label.bounds, to: ruler)
            if frame.maxX > 210, frame.minX < 1_000 { shown.append((label.text ?? "", frame)) }
        }
        return shown.sorted { $0.frame.minX < $1.frame.minX }
    }

    /// The tick at the timeline's leading edge has no label: the Smart Guide's name sits there, and its time is inferred.
    func testHalfHourLabelsSitAtTheirTicksPastTheStationColumn() throws {
        let labels = shownLabels(makeRuler())
        XCTAssertGreaterThanOrEqual(labels.count, 3, "\(labels)")
        let first = try XCTUnwrap(labels.first)
        XCTAssertEqual(first.frame.minX, 210 + 197.5 + LiveTVLayout.rulerLabelInset, accuracy: 0.5)
        XCTAssertEqual(labels[1].frame.minX - first.frame.minX, 197.5, accuracy: 0.5)
        XCTAssertNotEqual(first.text, labels[1].text)
    }

    func testAPageMoveSlidesTheLabelsWithTheTimeline() throws {
        let ruler = makeRuler()
        let before = shownLabels(ruler)
        ruler.move(to: 197.5, animated: false)
        let after = shownLabels(ruler)
        // The first shown label now leads at the edge, where labels are left out; the next one is first.
        let lead = try XCTUnwrap(after.first)
        XCTAssertEqual(lead.text, before[1].text)
        XCTAssertEqual(lead.frame.minX, 210 + 197.5 + LiveTVLayout.rulerLabelInset, accuracy: 0.5)
        XCTAssertFalse(after.contains { $0.text == before[0].text })
    }

    func testAnAnimatedMoveLandsWhereAnUnanimatedOneDoes() {
        let animated = makeRuler()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1_000, height: 400))
        window.addSubview(animated)
        animated.move(to: 395, animated: true)
        // A retarget mid-move continues from the move to the new destination.
        animated.move(to: 592.5, animated: true)
        let direct = makeRuler()
        direct.move(to: 592.5, animated: false)
        XCTAssertEqual(shownLabels(animated).map(\.text), shownLabels(direct).map(\.text))
        XCTAssertEqual(shownLabels(animated).first.map(\.frame.minX), shownLabels(direct).first.map(\.frame.minX))
        window.isHidden = true
    }

    func testRightToLeftLabelsRunFromTheTrailingSide() throws {
        let ruler = makeRuler(isRTL: true)
        var shown: [(String, CGRect)] = []
        for label in allLabels(in: ruler) where isShown(label) {
            shown.append((label.text ?? "", label.convert(label.bounds, to: ruler)))
        }
        shown.sort { $0.1.maxX > $1.1.maxX }
        let first = try XCTUnwrap(shown.first)
        // The timeline area is 0...790 in RTL; the leading tick is unlabelled, so the next tick's label comes first.
        XCTAssertEqual(first.1.maxX, 790 - 197.5 - LiveTVLayout.rulerLabelInset, accuracy: 0.5)
        XCTAssertEqual(first.0, shownLabels(makeRuler()).first?.text)
    }

    func testTheRulerIsClearBetweenLabels() throws {
        let ruler = makeRuler()
        let width = 1_000, height = 44
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            ruler.layer.render(in: context)
        }
        // The station column and the end of each half-hour tick carry no ink.
        for (x, y) in [(100, 22), (210 + 190, 2), (210 + 190, 40)] {
            XCTAssertLessThan(pixels[(y * width + x) * 4 + 3], 80, "(\(x), \(y))")
        }
    }

    func testTheVisibleDayShowsOnlyAwayFromToday() {
        func dayShown(_ ruler: PrototypeGuideRulerView) -> Bool {
            ruler.subviews.contains { !$0.isHidden && $0.subviews.contains { ($0 as? UILabel)?.text?.isEmpty == false } }
        }
        let ruler = makeRuler()
        XCTAssertFalse(dayShown(ruler))
        // Scrolled just past the next midnight (UTC), the ruler names the visible day.
        let hours = calendar.dateComponents([.hour], from: start).hour ?? 0
        let toMidnight = CGFloat(24 - hours) * 2 * 197.5
        ruler.configure(.init(
            start: start, now: start, width: 1_000, tickAnchor: toMidnight, span: 48 * 3_600, viewportSeconds: 7_200,
            stationWidth: 200, columnGap: 10, fontSize: 20, showsDay: true, isRTL: false,
            calendar: calendar, locale: Locale(identifier: "en_US_POSIX"), timeZone: calendar.timeZone,
            dayInk: .white, dayFill: .darkGray))
        ruler.move(to: toMidnight + 10, animated: false)
        XCTAssertTrue(dayShown(ruler))
    }
}
#endif
