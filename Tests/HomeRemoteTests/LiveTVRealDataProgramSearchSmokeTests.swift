import XCTest

/// Local-only real-data smoke check (never CI): opens a Live TV search link in the Plozz already installed on a developer's
/// simulator and waits for the guides it holds to answer with programmes, not only channel names. It skips unless
/// `PLOZZ_REAL_DATA_SMOKE=1` is in the runner environment; `PLOZZ_SMOKE_QUERY` names the search (default "news").
final class LiveTVRealDataProgramSearchSmokeTests: XCTestCase {
    func testOwnerGuides_SearchLink_ListsMatchingProgrammes() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["PLOZZ_REAL_DATA_SMOKE"] == "1", "real-data smoke is opt-in")
        let query = environment["PLOZZ_SMOKE_QUERY"] ?? "news"
        var components = URLComponents()
        components.scheme = "plozz"
        components.host = "livetv"
        components.path = "/search"
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        let url = try XCTUnwrap(components.url)

        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz")
        app.activate()
        XCUIDevice.shared.system.open(url)
        // The system asks before a link opens an app (its focused default is Open). A question for another Plozz build
        // (a branded install also claims the scheme) is dismissed.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.PineBoard")
        for _ in 0..<4 {
            guard springboard.buttons["Open"].waitForExistence(timeout: 5) else { break }
            let ours = springboard.staticTexts["Open in \u{201C}Plozz\u{201D}?"].exists
            XCUIRemote.shared.press(ours ? .select : .menu)
            sleep(1)
        }

        // The Programs tab lists the search's programmes (`LiveTVProgramSearchView`).
        let programme = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'live-tv-search-program-' OR identifier BEGINSWITH 'live-tv-search-on-now-'"
        )).firstMatch
        let marked = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS[c] 'Matches your search' OR value CONTAINS[c] 'Matches your search'"
        )).firstMatch
        let answered = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in programme.exists || marked.exists }, object: nil
        )
        let result = XCTWaiter.wait(for: [answered], timeout: 180)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "program-search-\(query)"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(result, .completed, "the search for '\(query)' marked or listed a programme from the saved guides")
    }
}
