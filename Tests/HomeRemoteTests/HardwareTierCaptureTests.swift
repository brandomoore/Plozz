import XCTest
import UIKit

/// Opt-in, simulator-only visual capture of Home Showcase and Series/Season
/// detail on the standard and legacy (A8 / A10X) hardware tiers from the same
/// build. Enable with `TEST_RUNNER_PLOZZ_HARDWARE_TIER_CAPTURE=1`; set
/// `TEST_RUNNER_PLOZZ_CAPTURE_DIR` to also write the PNGs to a directory.
/// Screenshots are for visual review, not performance evidence.
@MainActor
final class HardwareTierCaptureTests: XCTestCase {
    private static let tiers = ["standard", "legacy"]

    func testCaptureHomeShowcaseOnBothTiers() throws {
        try requireCapture()
        // Both page backgrounds: the Showcase rows sit over hero artwork either way.
        for background in ["gradient", "flat"] {
            for tier in Self.tiers {
                let app = launch(tier: tier, arguments: [
                    "--production-home-fixture", "--pinned-home", "--cached-home-hero",
                    "--hero-showcase-home", "--distinct-home-artwork"
                ] + (background == "flat" ? ["--gradient-off"] : []))
                defer { app.terminate() }
                XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
                settle()
                capture(app, name: "home-showcase-\(background)-\(tier)")
                // Into the rows: the Showcase viewport edge (mask vs. clip) is visible here.
                XCUIRemote.shared.press(.down)
                settle()
                capture(app, name: "home-showcase-rows-\(background)-\(tier)")
            }
        }
    }

    /// Scrolls the upper Showcase rows across the viewport's top edge (the
    /// legacy clip vs. the standard mask fade), then walks back up and checks
    /// that focus lands on the same first-row card on both tiers.
    func testShowcaseRowsScrollPastTheTopEdgeAndReturnFocusUpOnBothTiers() throws {
        try requireCapture()
        for tier in Self.tiers {
            // Continue Watching plus eight library rows, so rows can leave through the top.
            let app = launch(tier: tier, arguments: [
                "--production-home-fixture", "--pinned-home", "--cached-home-hero",
                "--hero-showcase-home", "--distinct-home-artwork",
                "--progressive-library-rows", "--populated-home-return"
            ])
            defer { app.terminate() }
            XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
            settle()
            XCUIRemote.shared.press(.down)
            waitForStableCard(in: app, tier: tier)
            let topCard = focusedCard(in: app)
            let topLabel = topCard.label
            let topMinY = topCard.frame.minY

            // Two rows down: the rows above travel up through the top edge.
            var labels = [topLabel]
            for step in 1...2 {
                XCUIRemote.shared.press(.down)
                // In flight, while a row crosses the edge (timing-dependent, review only).
                if step == 2 { capture(app, name: "home-showcase-scrolling-gradient-\(tier)") }
                waitForStableCard(in: app, tier: tier)
                let label = focusedCard(in: app).label
                XCTAssertFalse(labels.contains(label), "[\(tier)] Down must enter a new row (step \(step)).")
                labels.append(label)
            }
            settle()
            capture(app, name: "home-showcase-scrolled-gradient-\(tier)")

            // Back up through the edge, one row at a time, to the first row.
            for expected in labels.dropLast().reversed() {
                XCUIRemote.shared.press(.up)
                waitForStableCard(in: app, tier: tier)
                let card = focusedCard(in: app)
                XCTAssertEqual(card.label, expected, "[\(tier)] Up must return to the row above.")
                XCTAssertTrue(card.isHittable, "[\(tier)] The card focused by Up must be on screen.")
            }
            let returned = focusedCard(in: app)
            XCTAssertEqual(returned.frame.minY, topMinY, accuracy: 1,
                           "[\(tier)] The first row must settle back where it started.")
            settle()
            capture(app, name: "home-showcase-returned-gradient-\(tier)")
        }
    }

    func testCaptureSeriesAndSeasonDetailOnBothTiers() throws {
        try requireCapture()
        for tier in Self.tiers {
            let app = launch(tier: tier, arguments: ["--episode-breadcrumb-fixture", "--series-navigation"])
            defer { app.terminate() }
            XCTAssertTrue(app.buttons.firstMatch.waitForExistence(timeout: 30))
            settle()
            capture(app, name: "series-detail-\(tier)")
            // Down into the season bar and episode rail.
            XCUIRemote.shared.press(.down)
            settle()
            capture(app, name: "season-detail-\(tier)")
        }
    }

    private func requireCapture() throws {
        #if targetEnvironment(simulator)
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PLOZZ_HARDWARE_TIER_CAPTURE"] == "1")
        continueAfterFailure = false
        #else
        throw XCTSkip("Runs only in an isolated simulator.")
        #endif
    }

    private func launch(tier: String, arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = arguments + ["-PlozzHardwareTier", tier]
        app.launch()
        return app
    }

    private func focusedCard(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(
            NSPredicate(format: "hasFocus == true AND label BEGINSWITH %@", "Fixture movie")
        ).firstMatch
    }

    private func waitForStableCard(in app: XCUIApplication, tier: String) {
        var previousLabel = ""
        var previousFrame = CGRect.zero
        var unchangedSince = Date()
        let settled = NSPredicate { [self] _, _ in
            let card = focusedCard(in: app)
            guard card.exists else { return false }
            let frame = card.frame
            guard card.label == previousLabel,
                  abs(frame.minX - previousFrame.minX) < 0.5,
                  abs(frame.minY - previousFrame.minY) < 0.5 else {
                previousLabel = card.label
                previousFrame = frame
                unchangedSince = Date()
                return false
            }
            return Date().timeIntervalSince(unchangedSince) >= 0.3
        }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 8
        ), .completed, "[\(tier)] A Showcase card must hold focus once scrolling settles.")
    }

    private func settle() {
        // Lets entrance and recede animations finish; capture only, no assertion.
        Thread.sleep(forTimeInterval: 3)
    }

    private func capture(_ app: XCUIApplication, name: String) {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = ProcessInfo.processInfo.environment["PLOZZ_CAPTURE_DIR"], !directory.isEmpty {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try? screenshot.pngRepresentation.write(to: url)
        }
    }
}
