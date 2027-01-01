import CoreUI
import SwiftUI
import XCTest
@testable import FeatureLiveTV
#if os(tvOS)
import UIKit
#endif

/// Token values are the mockup's `LAYOUT["4k"]` and `AL(true)` × 0.75 (a generated table below), not copies of the production literals.
final class LiveTVGlassLayoutTests: XCTestCase {
    private let u: CGFloat = 0.75
    /// The mockup's `AL(K).z`: round(n × 1.2) in the 2560 space.
    private func z(_ n: CGFloat) -> CGFloat { (n * 1.2).rounded() }

    func testGuideTokensAreTheMockupFourKValuesTimesThreeQuarters() {
        let l = LiveTVGlassLayout.uhd4K
        let table: [(String, CGFloat, CGFloat)] = [
            ("rowH", l.rowHeight, 82), ("rowGap", l.rowGap, 10), ("cg", l.cellGap, 10), ("cellR", l.cellRadius, 24),
            ("rulerH (the mockup's 50, raised to hold the filter heading)", l.rulerHeight, 72), ("ruler to first row", l.rulerRowGap, 14), ("plateW (+8, as appleScreen)", l.plateWidth, 202 + 8)]
        for (name, value, mockup) in table { XCTAssertEqual(value, mockup * u, accuracy: 0.001, name) }
        // Text is a point larger than the mockup's 21 and 18.
        XCTAssertEqual([l.cellFontSize, l.rulerFontSize], [22, 19])
        // The plate scales its parts by rowHeight / 82, so the reference values give pPad 8 and logoPad 22 once scaled.
        let scale = l.rowHeight / 82
        XCTAssertEqual(l.plateLeadingInset * scale, 8 * u, accuracy: 0.001)
        XCTAssertEqual(l.plateLogoTrailingInset * scale, 22 * u, accuracy: 0.001)
        XCTAssertEqual(l.windowMinutes, 180)
        XCTAssertEqual(LiveTVGlassLayout.hd1080.windowMinutes, 120)
    }

    func testScreenFrameHeroPanelAndTrayTokensAreTheMockupValuesTimesThreeQuarters() {
        let l = LiveTVGlassLayout.uhd4K
        XCTAssertEqual(l.leadingInset, (96 + 10) * u, accuracy: 0.001, "LX: PX + cg, both sides alike")
        XCTAssertEqual(l.trailingInset, 96 * u, accuracy: 0.001, "PX")
        XCTAssertEqual(
            l.heroBlockBottom, (z(330) - LiveTVGlassLayout.menuRowClearance) * u + LiveTVGlassLayout.uhdBlockDrop, accuracy: 0.001,
            "hb, lowered by the block drop and raised clear of the guide sheet")
        XCTAssertEqual(l.guideTop, (z(330) + z(28)) * u + LiveTVGlassLayout.uhdBlockDrop, accuracy: 0.001, "gy")
        XCTAssertEqual(l.headingLeadingX, (96 + 10 - 4) * u, accuracy: 0.001, "heading, inside the guide sheet")
        XCTAssertEqual(l.panelWidth, 760 * u, accuracy: 0.001)
        XCTAssertEqual(l.panelMargin, 40 * u, accuracy: 0.001)
        XCTAssertEqual(l.uiScale, 1.2 * u, accuracy: 0.0001)
        XCTAssertEqual(l.ui(680), z(680) * u, accuracy: 0.5, "hero text column")
        XCTAssertEqual(l.ui(60), z(60) * u, accuracy: 0.5, "button height")
        XCTAssertEqual(l.ui(52), z(52) * u, accuracy: 0.5, "hero title")
        let hd = LiveTVGlassLayout.hd1080
        XCTAssertEqual([hd.leadingInset, hd.trailingInset, hd.guideTop, hd.headingLeadingX, hd.panelWidth, hd.panelMargin, hd.uiScale],
                       [92, 80, 358, 88, 600, 40, 1])
    }

    func testChooserPicksUHDFromThe3840By2160Mode() {
        XCTAssertEqual(LiveTVGlassLayout.chooser(pixelWidth: 3_840, pixelHeight: 2_160), .uhd4K)
        XCTAssertEqual(LiveTVGlassLayout.chooser(pixelWidth: 1_920, pixelHeight: 1_080), .hd1080)
        XCTAssertEqual(LiveTVGlassLayout.chooser(pixelWidth: 2_560, pixelHeight: 1_440), .hd1080)
    }

    func testFourKShowsTenBrowsingRowsNineSheetRowsAndThreeHours() {
        let layout = LiveTVGlassLayout.uhd4K
        let canvas = CGSize(width: 1_920, height: 1_080)
        // Plain browsing guide: 1080 canvas minus 20 pt bottom inset, ruler, and ruler-to-list gap.
        let lead = min(CGFloat(8), layout.rowGap)
        let listTop = layout.guideTop + layout.rulerHeight + (layout.rulerRowGap - lead)
        let available = canvas.height - 20 - listTop
        let pitch = layout.rowHeight + layout.rowGap
        let browsingRows = Int(((available - lead + layout.rowGap) / pitch).rounded(.down))
        // The block drop leaves room for exactly the guide's nine rows (it was ten, capped to nine, with empty screen under them).
        XCTAssertEqual(browsingRows, LiveTVLayout.guideVisibleRows)
        let sheetPlan = PrototypeGuideSheetPlan(glass: layout, canvas: canvas, rowCount: 50, displayScale: 2)
        XCTAssertEqual(sheetPlan.fitRows, 9)
        XCTAssertEqual(layout.windowSeconds, 3 * 3_600)
        let hd = LiveTVGlassLayout.hd1080
        let hdSheet = PrototypeGuideSheetPlan(glass: hd, canvas: canvas, rowCount: 50, displayScale: 1)
        XCTAssertGreaterThan(sheetPlan.fitRows, hdSheet.fitRows)
    }

    func testTheEnvironmentDefaultsTo1080pAndAnOverrideWins() {
        XCTAssertEqual(EnvironmentValues().liveTVGlassLayout, .hd1080)
        var values = EnvironmentValues()
        values.liveTVGlassLayout = .uhd4K
        XCTAssertEqual(values.liveTVGlassLayout, .uhd4K)
    }

    #if os(tvOS)
    /// A display-mode change recomputes the published tokens without rebuilding the host.
    @MainActor func testTrackingRecomputesTheEnvironmentOnAScreenModeChange() async throws {
        defer { LiveTVGlassLayout.override = nil }
        final class Box { var seen: [LiveTVGlassLayout] = [] }
        struct Probe: View {
            let box: Box
            @Environment(\.liveTVGlassLayout) private var layout
            var body: some View { box.seen.append(layout); return Color.clear }
        }
        LiveTVGlassLayout.override = .hd1080
        let box = Box()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        window.rootViewController = UIHostingController(rootView: Probe(box: box).liveTVGlassLayoutTracking())
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(box.seen.last, .hd1080)
        LiveTVGlassLayout.override = .uhd4K
        NotificationCenter.default.post(name: UIScreen.modeDidChangeNotification, object: UIScreen.main)
        try await Task.sleep(for: .milliseconds(400))
        window.layoutIfNeeded()
        XCTAssertEqual(box.seen.last, .uhd4K)
        window.isHidden = true
    }
    #endif
}
