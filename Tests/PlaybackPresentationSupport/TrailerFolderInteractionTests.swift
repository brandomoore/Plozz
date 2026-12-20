import XCTest

@MainActor
final class TrailerFolderInteractionTests: XCTestCase {
    func testChooseNestedFolderAndReturnToPlaybackSettings() {
        continueAfterFailure = false
        #if os(tvOS)
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        #else
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        #endif
        app.launchArguments = ["--trailer-folder-fixture"]
        app.launch()
        defer { app.terminate() }
        func choose(_ target: XCUIElement) {
            XCTAssertTrue(target.waitForExistence(timeout: 5), app.debugDescription)
            #if os(tvOS)
            let focus = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
            for _ in 0..<12 {
                if focus.exists, target.frame.contains(CGPoint(x: focus.frame.midX, y: focus.frame.midY)) { break }
                XCUIRemote.shared.press(focus.exists && focus.frame.midY > target.frame.midY ? .up : .down)
            }
            XCUIRemote.shared.press(.select)
            #else
            target.tap()
            #endif
        }
        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let folder = app.buttons["cinema-previews-folder"]
        choose(folder)
        let source = app.buttons.matching(NSPredicate(format: "label CONTAINS 'NAS'")).firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        capture("Trailer sources")
        choose(source)
        choose(app.buttons["Trailers"])
        XCTAssertTrue(app.buttons["Upcoming"].waitForExistence(timeout: 5))
        choose(app.switches["trailer-folder-recursive"])
        XCTAssertEqual(app.switches["trailer-folder-recursive"].value as? String, "1")
        capture("Nested trailer folder")
        choose(app.buttons["trailer-folder-use"])
        XCTAssertTrue(folder.waitForExistence(timeout: 5), app.debugDescription)
        #if os(tvOS)
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCTAssertTrue(folder.frame.contains(CGPoint(x: focused.frame.midX, y: focused.frame.midY)))
        #endif
        XCTAssertTrue(app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "NAS › Media › Trailers", "NAS › Media › Trailers")
        ).firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        capture("Selected trailer path")
    }
}
