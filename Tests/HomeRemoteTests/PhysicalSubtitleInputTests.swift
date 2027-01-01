import XCTest

@MainActor
final class PhysicalSubtitleInputTests: XCTestCase {
    func testCaptureSubtitlePlayback() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["PLOZZ_SYNC_STREAM"], let url = URL(string: address),
              url.scheme == "http", url.host != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else {
            throw XCTSkip("Requires a private credential-free subtitle probe relay.")
        }
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--stream-sync-probe"]
        app.launchEnvironment["PLOZZ_SYNC_STREAM"] = address
        app.launchEnvironment["PLOZZ_SYNC_SCREENS"] = "1"
        app.launchEnvironment["PLOZZ_SYNC_HDR"] = env["PLOZZ_SYNC_HDR"]
        app.launchEnvironment["PLOZZ_SYNC_AUTO_CROP"] = env["PLOZZ_SYNC_AUTO_CROP"]
        app.launchEnvironment["PLOZZ_SYNC_RATE"] = env["PLOZZ_SYNC_RATE"]
        app.launch()
        defer { app.terminate() }
        let playing = app.descendants(matching: .any)["subtitle-probe-playing"]
        guard playing.waitForExistence(timeout: 40) else {
            return XCTFail("No advancing subtitle probe video in the foreground")
        }
        let route = try XCTUnwrap(playing.value as? String)
        print("PLZREMOTE_SUBTITLE route=\(route)")
        let first = Int(env["PLOZZ_SYNC_FIRST_MS"] ?? "") ?? 3000
        let interval = Int(env["PLOZZ_SYNC_INTERVAL_MS"] ?? "") ?? 1000
        let count = Int(env["PLOZZ_SYNC_COUNT"] ?? "") ?? 18
        guard (0...60000).contains(first), (500...5000).contains(interval),
              (1...80).contains(count), first + interval * (count - 1) <= 75000 else {
            return XCTFail("Invalid subtitle capture window")
        }
        let start = ContinuousClock.now
        for index in 0..<count {
            let milliseconds = first + index * interval
            try await ContinuousClock().sleep(until: start + .milliseconds(milliseconds))
            guard app.state == .runningForeground else { return XCTFail("Playback left the foreground") }
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            let elapsed = start.duration(to: .now).components
            image.name = "subtitle-\(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)"
            image.lifetime = .keepAlways
            add(image)
        }
        print("PLZREMOTE_SUBTITLE \(playing.label)")
    }

    func testObserveExistingSubtitleEditor() throws {
        guard ProcessInfo.processInfo.environment["PLOZZ_SUBTITLE_EXISTING_APP"] == "1" else {
            throw XCTSkip("Requires an explicitly selected physical TV and its already-running Plozz app.")
        }
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz")
        XCTAssertEqual(app.state, .runningForeground, "Do not relaunch or replace the current playback session.")
        guard app.state == .runningForeground else { return }
        let exercise = ProcessInfo.processInfo.environment["PLOZZ_SUBTITLE_EXERCISE_INPUT"] == "1"
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Text Size,")).firstMatch
        if exercise {
            let ready = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in row.exists && row.hasFocus }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 120), .completed,
                           "Open the affected Text Size row while the physical runner is attached.")
        }
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "Existing Plozz accessibility tree"
        tree.lifetime = .keepAlways
        add(tree)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Existing Plozz subtitle editor"
        image.lifetime = .keepAlways
        add(image)
        guard exercise else { return }
        XCTAssertTrue(row.exists && row.hasFocus, "Leave the affected Text Size row selected before this test.")
        guard row.exists && row.hasFocus else { return }
        func value() throws -> Int {
            let label = row.label
            let pattern = try NSRegularExpression(pattern: #"([0-9]+(?:[.,][0-9]+)?)\s*%"#)
            let match = try XCTUnwrap(pattern.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)))
            let range = try XCTUnwrap(Range(match.range(at: 1), in: label))
            let number = try XCTUnwrap(Int(label[range]), "Use a whole-percentage Text Size so the test can restore it.")
            return try XCTUnwrap((20...400).contains(number) ? number : nil)
        }
        func capture(_ name: String) {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = name
            tree.lifetime = .keepAlways
            add(tree)
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        let initial = try value()
        let delta = initial >= 28 ? -1 : 1
        let firstDirection: XCUIRemote.Button = delta < 0 ? .left : .right
        let returnDirection: XCUIRemote.Button = delta < 0 ? .right : .left
        for index in 1...8 {
            XCUIRemote.shared.press(firstDirection)
            guard row.hasFocus else {
                capture("Focus escaped on first-direction click \(index)")
                XCTFail("Text Size lost focus on first-direction click \(index).")
                return
            }
            XCTAssertEqual(try value(), initial + delta * index)
        }
        for index in 1...8 {
            XCUIRemote.shared.press(returnDirection)
            guard row.hasFocus else {
                capture("Focus escaped on return-direction click \(index)")
                XCTFail("Text Size lost focus on return-direction click \(index).")
                return
            }
            XCTAssertEqual(try value(), initial + delta * (8 - index))
        }
        let holdDirection: XCUIRemote.Button = initial >= 40 ? .left : .right
        XCUIRemote.shared.press(holdDirection, forDuration: 1.5)
        capture("After holding a direction in real playback")
        XCTAssertTrue(row.hasFocus)
        guard row.hasFocus else { return }
        let afterHold = try value()
        if holdDirection == .left {
            XCTAssertLessThan(afterHold, initial - 2)
        } else {
            XCTAssertGreaterThan(afterHold, initial + 2)
        }
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(try value(), afterHold)
        let restoreDirection: XCUIRemote.Button = afterHold < initial ? .right : .left
        for _ in 0..<abs(initial - afterHold) {
            XCUIRemote.shared.press(restoreDirection)
            guard row.hasFocus else {
                capture("Focus escaped while restoring Text Size")
                XCTFail("Text Size lost focus while restoring its original value.")
                return
            }
        }
        XCTAssertEqual(try value(), initial)
    }
}
