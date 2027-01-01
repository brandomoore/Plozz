import UIKit
import XCTest

/// J2 on the production-wired screen: every row's first visible programme or gap starts on the timeline's leading edge,
/// the one the ruler's first line marks, at Now and after paging forward. The leading edge is the plate column's trailing
/// edge plus the list's column gap (12 pt at 1080p). A programme cut by the window has a
/// frame that starts left of the edge, so each row's first visible frame is clipped to the edge before comparing.
///
/// Drives `PlozzFocusHost --live-root-fixture --visual-focus-fixture --live-root-pinned-guide --live-root-heading-nav` with `XCUIRemote`.
@MainActor
final class LiveTVGuideEdgeRemoteTests: XCTestCase {
    private enum ID {
        static func plate(_ row: Int) -> String { "live-tv-channel-channels-\(row)" }
    }

    private var app: XCUIApplication!
    private var trace: [String] = []

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        trace = []
    }

    override func tearDown() {
        let attachment = XCTAttachment(string: trace.joined(separator: "\n"))
        attachment.name = "live-tv-guide-edge-trace"
        attachment.lifetime = .keepAlways
        add(attachment)
        app?.terminate()
        app = nil
        super.tearDown()
    }

    func testEveryRowStartsOnTheLeadingEdgeAtNowAndAfterPagingForward() {
        launch()
        let (leadingX, rows) = measure()
        assertFlushLeading(leadingX: leadingX, rows: rows, state: "Now")
        attachScreenshot("now")

        // Paging forward: Right along the first row until the window has moved on from the first programmes.
        for _ in 0..<14 { XCUIRemote.shared.press(.right) }
        let (pagedLeading, pagedRows) = measure()
        assertFlushLeading(leadingX: pagedLeading, rows: pagedRows, state: "paged forward")
        attachScreenshot("paged")
    }

    /// Each visible row's first frame, clipped to the leading edge, must sit on it.
    private func assertFlushLeading(leadingX: CGFloat, rows: [Int: CGFloat], state: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(rows.isEmpty, "\(state): no row shows a programme", file: file, line: line)
        for (row, first) in rows.sorted(by: { $0.key < $1.key }) {
            record("\(state) row \(row): first visible starts at \(first), leading edge \(leadingX)")
            XCTAssertEqual(first, leadingX, accuracy: 1, "\(state): row \(row) starts off the leading edge", file: file, line: line)
        }
    }

    /// The leading edge from plate 1, and for each of the first three rows the clipped minX of its first visible programme.
    private func measure() -> (CGFloat, [Int: CGFloat]) {
        let plate = app.buttons[ID.plate(1)]
        XCTAssertTrue(plate.waitForExistence(timeout: 20))
        // 1080p list gap (`LiveTVLayout.cellGap`, 12 pt); this runs on the 1080p simulator.
        let leadingX = plate.frame.maxX + 12
        var rows: [Int: CGFloat] = [:]
        for row in 1...3 {
            // The fixture gives each programme its own identifier; its title carries the row and start ("row-<n>@<seconds>").
            let programmes = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "row-\(row)@"))
                .allElementsBoundByIndex
                .map(\.frame)
                .filter { $0.maxX > leadingX }
            guard let first = programmes.min(by: { $0.minX < $1.minX }) else { continue }
            rows[row] = max(first.minX, leadingX)
        }
        return (leadingX, rows)
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "live-tv-guide-edge-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func launch() {
        app?.terminate()
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--live-root-fixture", "--visual-focus-fixture", "--live-root-pinned-guide", "--live-root-heading-nav"]
        app.launch()
        XCTAssertTrue(app.buttons[ID.plate(1)].waitForExistence(timeout: 40), app.debugDescription)
    }

    private func record(_ line: String) {
        print("LIVE_TV_GUIDE_EDGE \(line)")
        trace.append(line)
    }
}
