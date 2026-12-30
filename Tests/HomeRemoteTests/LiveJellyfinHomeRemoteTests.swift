import CryptoKit
import Foundation
import UIKit
import XCTest
import notify

final class LiveJellyfinHomeRemoteTests: XCTestCase {
    @MainActor
    func testLiveHomeUnwatch() async throws {
        try await exerciseWatchJourney(resetFromHome: true)
    }

    @MainActor
    func testLiveWatchJourney() async throws {
        try await exerciseWatchJourney(resetFromHome: false)
    }

    // The private broker must verify a dedicated non-admin identity before
    // POST /prepare seeds only S1 E1 of an untouched two-season series at the
    // front of Continue Watching. It must restore history even on test failure.
    private struct WatchJourney: Decodable {
        let provider: String
        let seriesTitle: String
        let seasonTitle: String
        let firstEpisodeTitle: String
        let episodeCount: Int
    }

    // GET /verify/<action> waits for delivery and reads each episode by ID,
    // independently of the app's optimistic state and server parent summaries.
    // The broker also checks the server's resume and Next Up feeds by episode ID.
    private struct WatchReadback: Decodable {
        let playedEpisodeNumbers: [Int]
        let inProgressEpisodeNumbers: [Int]
        let adjacentSeasonUnchanged: Bool
    }

    private final class WatchBrokerDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    @MainActor
    private func exerciseWatchJourney(resetFromHome: Bool) async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires an owned simulator.")
        #else
        guard let address = ProcessInfo.processInfo.environment["PLOZZ_WATCH_JOURNEY_BROKER"] else {
            throw XCTSkip("Requires an authorized, history-restoring watch journey broker.")
        }
        continueAfterFailure = false
        let broker = try XCTUnwrap(URL(string: address))
        guard broker.scheme == "http", broker.host == "127.0.0.1", broker.port != nil,
              broker.path.count > 1, broker.user == nil, broker.password == nil,
              broker.query == nil, broker.fragment == nil else { throw URLError(.badURL) }
        let session = URLSession(configuration: .ephemeral, delegate: WatchBrokerDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        func request(_ path: String, method: String = "GET") async throws -> Data {
            var request = URLRequest(url: broker.appendingPathComponent(path), timeoutInterval: 40)
            request.httpMethod = method
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return data
        }
        let config = try await JSONDecoder().decode(WatchJourney.self, from: request("prepare", method: "POST"))
        XCTAssertGreaterThan(config.episodeCount, 1)
        func verify(_ action: String, watched: [Int]) async throws {
            let data = try await request("verify/" + action)
            let readback = try JSONDecoder().decode(WatchReadback.self, from: data)
            XCTAssertEqual(readback.playedEpisodeNumbers.sorted(), watched, action)
            XCTAssertTrue(readback.inProgressEpisodeNumbers.isEmpty, action)
            XCTAssertTrue(readback.adjacentSeasonUnchanged, action)
        }
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--live-watch-journey", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment = ["PLOZZ_WATCH_JOURNEY_BROKER": address, "PLOZZ_LIVE_HOME_PROVIDER": config.provider]
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = name + " hierarchy"
            tree.lifetime = .keepAlways
            add(tree)
        }
        func focused(_ source: XCUIElement) -> Bool {
            source.exists && (source.hasFocus || source.descendants(matching: .any)
                .matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists)
        }
        func waitForFocus(_ source: XCUIElement, before label: String) async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while !focused(source), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
            }
            guard focused(source) else { throw WatchJourneyError.unfocusedSource(label) }
        }
        func choose(_ label: String, from source: XCUIElement) async throws {
            try await waitForFocus(source, before: label)
            capture("Before \(label)")
            // Native menu labels live below the focusable cell. The checkmark
            // image can report Selected even while a different cell has focus.
            guard focused(source) else { throw WatchJourneyError.unfocusedSource(label) }
            let target = app.cells.containing(.other, identifier: label).firstMatch
            remote.press(.select, forDuration: 1)
            if !target.waitForExistence(timeout: 3) {
                guard focused(source) else { throw WatchJourneyError.missingAction(label) }
                remote.press(.select, forDuration: 1)
                guard target.waitForExistence(timeout: 8) else { throw WatchJourneyError.missingAction(label) }
            }
            for _ in 0..<7 {
                if target.hasFocus { break }
                remote.press(.down)
            }
            capture(label)
            guard target.hasFocus else { throw WatchJourneyError.unfocusedAction(label) }
            remote.press(.select)
        }
        let card = app.buttons[config.seriesTitle].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 45), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Continue Watching"].exists, app.debugDescription)
        try await choose(resetFromHome ? "Mark as Unwatched" : "Mark as Watched", from: card)
        try await verify(resetFromHome ? "unwatched" : "watched", watched: resetFromHome ? [] : [1])
        if resetFromHome {
            XCTAssertTrue(card.waitForNonExistence(timeout: 15), app.debugDescription)
            capture("Home after reset")
            return
        }
        XCTAssertTrue(card.waitForExistence(timeout: 15), app.debugDescription)
        try await choose("Go to Show", from: card)
        let play = app.buttons.matching(identifier: "detail-hero-play")
            .matching(NSPredicate(format: "label CONTAINS %@", "S1 E2")).firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 25), app.debugDescription)
        let season = app.buttons.containing(.staticText, identifier: config.seasonTitle).firstMatch
        XCTAssertTrue(season.waitForExistence(timeout: 20), app.debugDescription)
        capture("Show after Home completion")
        remote.press(.down)
        // With a resume target, Down can land directly on the episode rail.
        if !focused(season) { remote.press(.up) }
        try await choose("Mark Season Watched", from: season)
        try await verify("season-watched", watched: Array(1...config.episodeCount))
        try await choose("Mark Season Unwatched", from: season)
        try await verify("season-unwatched", watched: [])
        try await waitForFocus(season, before: "Episode rail")
        capture("Season reset")
        remote.press(.down)
        let episode = app.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH %@", "E1 · \(config.firstEpisodeTitle),"
        )).firstMatch
        if !focused(episode) { remote.press(.left) }
        XCTAssertTrue(episode.waitForExistence(timeout: 10), app.debugDescription)
        try await choose("Mark as Watched", from: episode)
        try await verify("watched", watched: [1])
        try await choose("Mark as Unwatched", from: episode)
        try await verify("unwatched", watched: [])
        try await waitForFocus(episode, before: "Return to Home")
        capture("Episode reset")
        remote.press(.menu)
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(card.waitForNonExistence(timeout: 15), app.debugDescription)
        capture("Returned Home")
        #endif
    }

    private enum WatchJourneyError: Error {
        case unfocusedSource(String), missingAction(String), unfocusedAction(String)
    }

    @MainActor
    func testInstalledShowcaseNavigation() throws {
        let environment = ProcessInfo.processInfo.environment
        guard #available(tvOS 26, *), let device = environment["PLOZZ_HOME_TARGET_DEVICE"], !device.isEmpty,
              environment["PLOZZ_SHOWCASE_INSTALLED"] == device else {
            throw XCTSkip("Requires the existing foreground app on the explicitly selected Apple TV.")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz")
        let route = environment["PLOZZ_SHOWCASE_ROUTE"]
        let firstHold = route == "first-hold"
        let firstReady = route == "first-ready" || firstHold
        if firstReady {
            // Start the unbound runner before the parent launches Plozz. Runner
            // startup can otherwise hide the entire first interactive refresh.
            XCTAssertNotEqual(app.state, .runningForeground)
            print("SHOWCASE waiting for foreground")
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        } else {
            XCTAssertEqual(app.state, .runningForeground)
        }
        let timings = app.descendants(matching: .any).matching(identifier: "showcase-input-diagnostics").firstMatch
        func readTimings() -> (moves: [Substring], inputs: Substring) {
            guard let value = timings.value as? String,
                  let separator = value.firstIndex(of: "|") else {
                XCTFail("Missing Showcase timing data")
                return ([], "")
            }
            let details = value[value.index(after: separator)...].split(
                separator: "|", maxSplits: 1, omittingEmptySubsequences: false
            )
            if details.count == 2 { print("SHOWCASE shelves=\(details[1])") }
            return (value[..<separator].split(separator: ";"), details[0])
        }
        func dumpTimings() {
            let trace = readTimings()
            print("SHOWCASE inputs=\(trace.inputs)")
            print("SHOWCASE focus=\(trace.moves.joined(separator: ";"))")
        }
        if route == "read" {
            XCTAssertTrue(timings.exists, "Launch with --measure-showcase-input before navigating.")
            dumpTimings()
            return
        }
        let viewport = app.scrollViews["showcase-rows"]
        let hero = app.buttons["home-hero-action-row"]
        let resumeAfterPause = route == "first-resume"
        let immediate = firstReady || route == "first-burst" || resumeAfterPause
        let firstPass = immediate || route == "first-pass"
        var commands = [TimeInterval]()
        func traverse() {
            let ticks = processorTicks()
            for direction in [XCUIRemote.Button.down, .up] {
                // Resume just as deferred Home refreshes become eligible. Do not
                // poll for quiescence: that would miss presses queued behind them.
                if resumeAfterPause && direction == .up { Thread.sleep(forTimeInterval: 1) }
                for _ in 0..<5 {
                    commands.append(ProcessInfo.processInfo.systemUptime)
                    XCUIRemote.shared.press(direction)
                }
            }
            let after = processorTicks()
            let busy = 1 - Double(after.idle - ticks.idle) / Double(after.total - ticks.total)
            print("SHOWCASE first-pass times=\(commands)")
            print("SHOWCASE busy=\(busy) thermal=\(ProcessInfo.processInfo.thermalState.rawValue)")
        }
        var entryCommand: TimeInterval?
        let focused = NSPredicate(format: "hasFocus == true")
        let onHero = app.buttons.matching(identifier: "home-hero-action-row").matching(focused).firstMatch
        if firstHold {
            XCTAssertTrue(onHero.waitForExistence(timeout: 15))
            let start = ProcessInfo.processInfo.systemUptime
            let ticks = processorTicks()
            XCUIRemote.shared.press(.down, forDuration: 2.5)
            let reversal = ProcessInfo.processInfo.systemUptime
            XCUIRemote.shared.press(.up, forDuration: 2.5)
            let after = processorTicks()
            let busy = 1 - Double(after.idle - ticks.idle) / Double(after.total - ticks.total)
            print("SHOWCASE cold hold start=\(start) reversal=\(reversal) busy=\(busy) thermal=\(ProcessInfo.processInfo.thermalState.rawValue)")
            let trace = readTimings()
            print("SHOWCASE inputs=\(trace.inputs)")
            print("SHOWCASE focus=\(trace.moves.joined(separator: ";"))")
            let moves = trace.moves.map { $0.split(separator: " ") }
            let entry = try XCTUnwrap(moves.first)
            XCTAssertEqual(entry.count, 10, "The hold must enter a shelf directly from Featured")
            let firstIndex = try XCTUnwrap(Int(entry[9]))
            XCTAssertEqual(Int(entry[3]), firstIndex)
            var row = firstIndex
            var down = 0, up = 0
            for move in moves.dropFirst() {
                XCTAssertEqual(move.count, 9)
                switch try XCTUnwrap(UInt(move[1])) {
                case UIFocusHeading.down.rawValue:
                    XCTAssertEqual(up, 0, "Down focus arrived after reversal")
                    row += 1
                    down += 1
                case UIFocusHeading.up.rawValue:
                    row -= 1
                    up += 1
                default: return XCTFail("Unexpected non-vertical move during the hold")
                }
                XCTAssertEqual(Int(move[3]), row, "The hold skipped a shelf")
            }
            XCTAssertGreaterThanOrEqual(down, 5)
            XCTAssertGreaterThanOrEqual(up, 5)
            for move in moves {
                let focus = try XCTUnwrap(Double(move[0]))
                let commit = try XCTUnwrap(Double(move[2]))
                XCTAssertGreaterThanOrEqual(focus, start)
                XCTAssertGreaterThanOrEqual(commit, focus)
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(Double(move[6])), commit,
                                            "The next repeat arrived before visible progress")
            }
            return
        }
        if firstReady ? onHero.waitForExistence(timeout: 15) : hero.exists && hero.hasFocus {
            entryCommand = ProcessInfo.processInfo.systemUptime
            XCUIRemote.shared.press(.down)
            // AX reads take seconds on a busy TV. Keep them out of the first
            // burst so presses can arrive during the hero-to-shelf handoff.
            if immediate { traverse() }
        }
        guard viewport.waitForExistence(timeout: 15) else {
            if firstPass, timings.exists {
                if let entryCommand { print("SHOWCASE entry command=\(entryCommand)") }
                dumpTimings()
            }
            return XCTFail("Showcase rows not visible after entering the shelves")
        }
        let rows = viewport.scrollViews
        let first = firstPass ? viewport.buttons.matching(focused).firstMatch
            : rows.element(boundBy: 0).buttons.matching(focused).firstMatch
        let last = rows.element(boundBy: 5).buttons.matching(focused).firstMatch
        guard first.waitForExistence(timeout: 6) else {
            if firstPass, timings.exists {
                if let entryCommand { print("SHOWCASE entry command=\(entryCommand)") }
                dumpTimings()
            }
            return XCTFail("No focused media card in the Showcase viewport")
        }
        if route == "poster-menu" {
            XCUIRemote.shared.press(.down)
            let poster = rows.element(boundBy: 1).buttons.matching(focused).firstMatch
            XCTAssertTrue(poster.waitForExistence(timeout: 6))
            let card = try poster.snapshot()
            XCTAssertTrue(card.hasFocus && !card.label.isEmpty && card.frame.height > card.frame.width)
            XCUIRemote.shared.press(.select, forDuration: 1.2)
            let actions = app.descendants(matching: .any)
            let watched = actions.matching(NSPredicate(
                format: "label IN %@", ["Mark as Watched", "Mark as Unwatched"]
            )).firstMatch
            XCTAssertTrue(watched.waitForExistence(timeout: 6))
            XCTAssertTrue(actions.matching(NSPredicate(
                format: "label IN %@", ["Add to Watchlist", "Remove from Watchlist"]
            )).firstMatch.exists)
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(poster.waitForExistence(timeout: 6))
            XCTAssertTrue(poster.label == card.label, "Closing the menu changed the focused poster")
            XCUIRemote.shared.press(.up)
            XCTAssertTrue(first.waitForExistence(timeout: 6))
            return
        }
        if firstPass {
            let origin = immediate ? nil : first.label
            XCTAssertTrue(timings.exists, "First traversal needs --measure-showcase-input.")
            let entryCommand = try XCTUnwrap(entryCommand, "First traversal must start on the featured hero")
            let handoffTrace = readTimings()
            print("SHOWCASE handoff=\(handoffTrace.moves.joined(separator: ";")) inputs=\(handoffTrace.inputs)")
            let handoff = handoffTrace.moves.map { $0.split(separator: " ") }.first { fields in
                guard fields.count == 10, let time = Double(fields[0]), time >= entryCommand else { return false }
                return fields[1] == "0"
            }
            let entry = try XCTUnwrap(handoff, "No native hero-to-shelf handoff after Down")
            // A loading Continue Watching slot may precede the first usable shelf.
            let firstRow = try XCTUnwrap(Int(entry[9]))
            XCTAssertEqual(Int(entry[3]), firstRow, "Down missed the first usable shelf at focus time")
            let focus = try XCTUnwrap(Double(entry[0]))
            let commit = try XCTUnwrap(Double(entry[2]))
            let moved = try XCTUnwrap(Double(entry[6]))
            XCTAssertGreaterThanOrEqual(commit, focus)
            XCTAssertGreaterThanOrEqual(moved, commit, "No presentation progress after entering the shelves")
            print("SHOWCASE entry command=\(entryCommand) focus=\(focus - entryCommand) movement=\(moved - entryCommand)")
            if !immediate { traverse() }
            let returned = first.waitForExistence(timeout: 6)
            dumpTimings()
            XCTAssertTrue(returned)
            if let origin { XCTAssertEqual(first.label, origin) }
            let trace = readTimings()
            let inputs = trace.inputs.split(separator: ";").map { $0.split(separator: " ") }.filter {
                guard $0.count == 3, let time = Double($0[0]) else { return false }
                return time >= commands[0]
            }
            XCTAssertEqual(inputs.compactMap { UInt($0[1]) },
                           Array(repeating: UIFocusHeading.down.rawValue, count: 5)
                           + Array(repeating: UIFocusHeading.up.rawValue, count: 5))
            let moves = trace.moves.map { $0.split(separator: " ") }.filter {
                guard $0.count == 9, let time = Double($0[0]) else { return false }
                return time >= commands[0]
            }
            let expected = [1, 2, 3, 4, 5, 4, 3, 2, 1, 0].map { firstRow + $0 }
            XCTAssertEqual(moves.compactMap { Int($0[3]) }, expected)
            for (command, move) in zip(commands, moves) {
                let start = try XCTUnwrap(Double(move[6]))
                XCTAssertGreaterThanOrEqual(start, command, "Missing presentation progress for a row move")
            }
            return
        }
        // Offscreen shelves may not have accessible buttons until visited.
        // Verify the same warm path on both builds, outside the measured burst.
        let origin = first.label
        var rowHeads = [String]()
        for index in 0...5 {
            if index > 0 { XCUIRemote.shared.press(.down) }
            let buttons = rows.element(boundBy: index).buttons
            XCTAssertTrue(buttons.matching(focused).firstMatch.waitForExistence(timeout: 4),
                          "Preflight did not reach shelf \(index)")
            let label = buttons.firstMatch.label
            XCTAssertFalse(label.isEmpty, "Missing first card on shelf \(index)")
            rowHeads.append(label)
        }
        for _ in 0..<5 { XCUIRemote.shared.press(.up) }
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        XCTAssertEqual(first.label, origin)
        let fingerprint = SHA256.hash(data: Data(rowHeads.joined(separator: "\n").utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
        let recordsInput = timings.exists
        print("SHOWCASE timingProbe=\(recordsInput)")
        let before = processorTicks()
        Thread.sleep(forTimeInterval: 2)
        let after = processorTicks()
        let idle = Double(after.idle - before.idle) / Double(after.total - before.total)
        print("SHOWCASE rows=\(fingerprint) preflightBusy=\(1 - idle)")
        defer { if recordsInput { dumpTimings() } }
        if let route = environment["PLOZZ_SHOWCASE_ROUTE"], !route.isEmpty {
            if route.hasSuffix(":hold") {
                XCTAssertTrue(recordsInput, "Held input needs --measure-showcase-input to verify repeats.")
                XCTAssertEqual(route.split(separator: ":").dropFirst().first, "DU")
            }
            measureShowcaseRoute(route, app: app, card: first, first: origin, verifyHold: { start, end in
                let events = readTimings().moves.compactMap { event -> (UInt, Int)? in
                    let fields = event.split(separator: " ")
                    guard fields.count == 9, let time = Double(fields[0]), start <= time, time < end,
                          let heading = UInt(fields[1]), let commit = Double(fields[2]), commit >= time,
                          let row = Int(fields[3]) else { return nil }
                    return (heading, row)
                }
                let down = events.prefix { $0.0 == UIFocusHeading.down.rawValue }.count
                let up = events.dropFirst(down)
                print("SHOWCASE held down=\(down) up=\(up.count)")
                XCTAssertGreaterThan(down, 1)
                XCTAssertGreaterThan(up.count, 1)
                XCTAssertTrue(up.allSatisfy { $0.0 == UIFocusHeading.up.rawValue })
                var expectedRow = 0
                for (heading, row) in events {
                    expectedRow += heading == UIFocusHeading.down.rawValue ? 1 : -1
                    XCTAssertEqual(row, expectedRow, "Hold skipped or repeated a shelf")
                }

                // The OS accelerates holds. Verify both directions, then restore
                // the starting row outside the sample, not by assuming symmetry.
                if hero.exists && hero.hasFocus {
                    XCTAssertEqual(expectedRow, 0)
                    XCUIRemote.shared.press(.down)
                } else {
                    XCTAssertTrue(rows.element(boundBy: expectedRow).buttons.matching(focused).firstMatch.exists)
                }
                for _ in 0..<expectedRow {
                    XCUIRemote.shared.press(.up)
                }
            }) {}
            return
        }
        let options = XCTMeasureOptions()
        options.iterationCount = 8
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        var iteration = 0
        measure(metrics: [XCTClockMetric(), XCTHitchMetric(application: app), XCTCPUMetric(application: app),
                          XCTMemoryMetric(application: app)], options: options) {
            iteration += 1
            let thermal = ProcessInfo.processInfo.thermalState.rawValue
            let ticks = processorTicks()
            for down in [true, false] {
                XCTAssertEqual(app.state, .runningForeground)
                var times = [Double]()
                if !down { self.startMeasuring() }
                for _ in 0..<5 {
                    times.append(ProcessInfo.processInfo.systemUptime)
                    XCUIRemote.shared.press(down ? .down : .up)
                }
                let returned = ProcessInfo.processInfo.systemUptime
                // No AX work between presses or while measuring the return animation.
                Thread.sleep(forTimeInterval: 0.7)
                if !down { self.stopMeasuring() }
                let target = down ? last : first
                // Read focus and identity from the same frame, not two AX
                // queries separated by metrics teardown or a Home refresh.
                guard let snapshot = try? target.snapshot() else {
                    XCTFail("No focused card at the end of burst \(iteration), down=\(down)")
                    return
                }
                let reached = snapshot.hasFocus
                let checked = ProcessInfo.processInfo.systemUptime
                print("SHOWCASE burst=\(iteration) down=\(down) times=\(times) returned=\(returned) checked=\(checked) reached=\(reached)")
                XCTAssertTrue(reached, "Five presses must move exactly five rows.")
                if !down { XCTAssertEqual(snapshot.label, origin) }
                if recordsInput {
                    let moves = readTimings().moves.map { $0.split(separator: " ") }.filter {
                        guard let time = $0.first.flatMap({ Double($0) }) else { return false }
                        return time >= times[0] && time < returned + 0.7
                    }
                    let expected = down ? [1, 2, 3, 4, 5] : [4, 3, 2, 1, 0]
                    XCTAssertEqual(moves.compactMap { $0.count == 9 ? Int($0[3]) : nil }, expected)
                    for (press, move) in zip(times, moves) {
                        guard move.count == 9, let started = Double(move[6]), started > 0,
                              let pause = Double(move[8]) else {
                            XCTFail("Missing presentation progress for a row move")
                            return
                        }
                        print("SHOWCASE progress delay=\(started - press) pause=\(pause)")
                    }
                    if let final = moves.last, final.count == 9, let arrival = Double(final[7]) {
                        XCTAssertGreaterThan(arrival, times[4], "The final row did not arrive before inspection.")
                        print("SHOWCASE arrival=\(arrival - times[4])")
                    } else {
                        XCTFail("Missing final presentation measurement")
                    }
                }
            }
            let after = processorTicks()
            print("SHOWCASE busy=\(1 - Double(after.idle - ticks.idle) / Double(after.total - ticks.total)) thermal=\(thermal)")
        }
    }

    private func processorTicks() -> (total: UInt64, idle: UInt64) {
        var info = host_cpu_load_info_data_t()
        var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let capacity = Int(size)
        let port = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics(port, HOST_CPU_LOAD_INFO, $0, &size)
            }
        }
        precondition(result == KERN_SUCCESS)
        let (user, system, idle, nice) = info.cpu_ticks
        return (UInt64(user) + UInt64(system) + UInt64(idle) + UInt64(nice), UInt64(idle))
    }

    @MainActor
    func testPhysicalShowcaseRoute() throws {
        guard #available(tvOS 26, *),
              let route = ProcessInfo.processInfo.environment["PLOZZ_SHOWCASE_ROUTE"],
              let run = ProcessInfo.processInfo.environment["PLOZZ_SHOWCASE_RUN"],
              UUID(uuidString: run) != nil else { throw XCTSkip("Physical Showcase opt-in only") }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        let ready = expectation(description: "Confirmed live host")
        var token: Int32 = 0
        XCTAssertEqual(notify_register_dispatch("com.thatcube.Plozz.probe.\(run)", &token, .main) { _ in ready.fulfill() }, UInt32(NOTIFY_STATUS_OK))
        defer {
            notify_cancel(token)
            notify_post("com.thatcube.Plozz.audit.\(run)")
        }
        print("SHOWCASE waiting")
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 60), .completed)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        func snapshot(_ name: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "\(name)-AX"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        let hero = app.buttons["home-hero-action-row"]
        let viewport = app.scrollViews["showcase-rows"]
        let focused = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        let rows = viewport.scrollViews
        func position(_ tag: String) {
            print("SHOWCASE \(tag) hero=\(hero.exists && hero.hasFocus) viewport=\(viewport.exists) focus=\(focused.exists ? focused.frame : .zero)")
            for (index,row) in rows.allElementsBoundByIndex.prefix(7).enumerated() {
                let cards = row.buttons
                let hasFocus = cards.matching(NSPredicate(format: "hasFocus == true")).count
                print("SHOWCASE row=\(index) cards=\(cards.count) focused=\(hasFocus) y=\(row.frame.minY)")
            }
        }
        if route.hasPrefix("probe") {
            position("before")
            snapshot("before")
            for key in route.dropFirst(5) {
                XCUIRemote.shared.press(["R": .right, "L": .left, "U": .up, "D": .down][key]!)
                position("after-\(key)")
                snapshot("after-\(key)")
            }
            return
        }
        XCTAssertTrue(viewport.waitForExistence(timeout: 15))
        if hero.exists && hero.hasFocus { XCUIRemote.shared.press(.down) }
        position("ready")
        let card = viewport.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 6))
        let first = card.label
        if let notBefore = ProcessInfo.processInfo.environment["PLOZZ_SHOWCASE_NOT_BEFORE"].flatMap(Double.init) {
            let wait = notBefore - ProcessInfo.processInfo.systemUptime
            if wait > 0 { Thread.sleep(forTimeInterval: min(wait, 90)) }
            XCTAssertTrue(card.exists && card.hasFocus && card.label == first)
        }
        measureShowcaseRoute(route, app: app, card: card, first: first, audit: {
            notify_post("com.thatcube.Plozz.audit.\(run)")
        }, onFailure: { snapshot("failed-route") })
        position("complete")
    }

    @available(tvOS 26, *)
    @MainActor
    private func measureShowcaseRoute(
        _ route: String, app: XCUIApplication, card: XCUIElement, first: String,
        audit: @escaping () -> Void = {}, verifyHold: ((TimeInterval, TimeInterval) -> Void)? = nil,
        onFailure: @escaping () -> Void
    ) {
        let paths = route.split(separator: ":")
        let keys: [Character: XCUIRemote.Button] = ["R": .right, "L": .left, "U": .up, "D": .down]
        guard (3...4).contains(paths.count), let milliseconds = Int(paths[0]), (0...2500).contains(milliseconds),
              !paths[1].isEmpty, paths[1].allSatisfy({ keys[$0] != nil }),
              let count = Int(paths[2]), (1...10).contains(count),
              paths.count == 3 || paths[3] == "groups" || paths[3] == "hold" else {
            return XCTFail("Expected milliseconds:directions:iterations[:groups|hold]")
        }
        let holds = paths.count == 4 && paths[3] == "hold"
        let buttons = paths[1].compactMap { keys[$0] }
        let interval = Double(milliseconds) / 1000
        // XCUIRemote.press is synchronous. A stalled app can slow down the
        // driver itself, so replay measured offsets rather than a nominal rate.
        let replay: [[Int]]?
        if let raw = ProcessInfo.processInfo.environment["PLOZZ_SHOWCASE_OFFSETS_MS"] {
            guard !holds, let offsets = try? JSONDecoder().decode([[Int]].self, from: Data(raw.utf8)),
                  offsets.count == count + 1, offsets.allSatisfy({ sample in
                      sample.count == buttons.count && sample.first == 0
                          && (sample.last ?? 0) <= 30_000 && zip(sample, sample.dropFirst()).allSatisfy(<)
                  }) else {
                return XCTFail("Expected ascending millisecond offsets from zero for each press, including warmup")
            }
            replay = offsets
        } else {
            replay = nil
        }
        let options = XCTMeasureOptions()
        options.iterationCount = count
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        var iteration = 0
        measure(metrics: [XCTClockMetric(), XCTHitchMetric(application: app), XCTCPUMetric(application: app), XCTMemoryMetric(application: app)], options: options) {
            var times = [Int]()
            iteration += 1
            if let replay, iteration > replay.count {
                XCTFail("More measurement iterations than recorded input samples")
                return
            }
            let offsets = replay?[iteration - 1]
            let thermal = ProcessInfo.processInfo.thermalState.rawValue
            let ticks = processorTicks()
            let begin = ProcessInfo.processInfo.systemUptime
            self.startMeasuring()
            let origin = ProcessInfo.processInfo.systemUptime
            for (index,button) in buttons.enumerated() {
                let pause = paths.count == 4 && !holds ? Double(index / 3) * 0.65 : 0
                let offset = offsets.map { Double($0[index]) / 1000 } ?? (interval * Double(index) + pause)
                let wait = origin + offset - ProcessInfo.processInfo.systemUptime
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                times.append(Int((ProcessInfo.processInfo.systemUptime - origin) * 1000))
                if holds {
                    XCUIRemote.shared.press(button, forDuration: interval)
                } else {
                    XCUIRemote.shared.press(button)
                }
            }
            Thread.sleep(forTimeInterval: 0.9)
            let end = ProcessInfo.processInfo.systemUptime
            self.stopMeasuring()
            let after = processorTicks()
            let busy = 1 - Double(after.idle - ticks.idle) / Double(after.total - ticks.total)
            print("SHOWCASE load=\(busy) cores=\(ProcessInfo.processInfo.activeProcessorCount) thermal=\(thermal),\(ProcessInfo.processInfo.thermalState.rawValue)")
            print("SHOWCASE sample=\(iteration) times=\(times) origin=\(origin) duration=\(end-origin) setup=\(origin-begin)")
            audit()
            if holds { verifyHold?(origin, end) }
            guard card.exists, card.hasFocus, card.label == first else {
                onFailure()
                XCTFail("Route missed the initial card")
                return
            }
        }
    }

    @MainActor
    func testContinueWatchingMenusWithRealPlexLibrary() throws {
        guard let broker = ProcessInfo.processInfo.environment["PLOZZ_JELLYFIN_HOME_BROKER"] else {
            throw XCTSkip("Requires the authorized read-only live Home broker.")
        }
        continueAfterFailure = false
        for focusStyle in ["system", "highlight", "outlined"] {
            for portrait in [false, true] {
                let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
                app.launchArguments = [
                    "--live-jellyfin-home", "--live-home-context-menu", "--focus-style=\(focusStyle)",
                    "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
                ] + (portrait ? ["--continue-watching-posters"] : [])
                app.launchEnvironment = [
                    "PLOZZ_JELLYFIN_HOME_BROKER": broker + "/plex",
                    "PLOZZ_LIVE_HOME_PROVIDER": "plex",
                    "PLOZZ_LIVE_HOME_RUN_ID": UUID().uuidString
                ]
                app.launch()
                defer { app.terminate() }
                let runID = try XCTUnwrap(app.launchEnvironment["PLOZZ_LIVE_HOME_RUN_ID"])
                exerciseContinueWatchingMenus(
                    app, runID: runID, configuration: "\(focusStyle), portrait=\(portrait)"
                )
            }
        }
    }

    @MainActor
    private func exerciseContinueWatchingMenus(
        _ app: XCUIApplication, runID: String, configuration: String
    ) {
        XCTAssertTrue(app.buttons["live-home-start"].waitForExistence(timeout: 35), app.debugDescription)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Real Home data ready"].waitForExistence(timeout: 60))
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 20))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in hero.exists && hero.hasFocus }, object: nil
        )], timeout: 10), .completed)
        XCTAssertTrue(app.staticTexts["Continue Watching"].exists)
        XCUIRemote.shared.press(.down)
        let card = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertNotEqual(card.identifier, "home-hero-action-row")
        let label = card.label
        for duration in [0.6, 1.2] {
            XCUIRemote.shared.press(.select, forDuration: duration)
            let watched = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", "Mark as Watched")).firstMatch
            let opened = watched.waitForExistence(timeout: 5)
            if !opened {
                let screenshot = XCTAttachment(screenshot: app.screenshot())
                screenshot.name = "Live Plex context menu failure"
                screenshot.lifetime = .keepAlways
                add(screenshot)
                let tree = XCTAttachment(string: app.debugDescription)
                tree.name = "Live Plex context menu accessibility tree"
                tree.lifetime = .keepAlways
                add(tree)
            }
            XCTAssertTrue(opened, "Plex menu: \(configuration), hold=\(duration)")
            XCTAssertTrue(app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", "Remove from Continue Watching")).firstMatch.exists)
            XCUIRemote.shared.press(.menu)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in card.exists && card.hasFocus && card.label == label },
                object: nil
            )], timeout: 10), .completed)
        }
        XCTAssertEqual(notify_post("com.thatcube.Plozz.live-home.\(runID).finish"), UInt32(NOTIFY_STATUS_OK))
        XCTAssertTrue(app.staticTexts["Real Home measured"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testShowcaseWithRealJellyfinLibrary() throws {
        try exerciseShowcase(provider: "jellyfin")
    }

    @MainActor
    func testShowcaseWithRealPlexLibrary() throws {
        try exerciseShowcase(provider: "plex")
    }

    @MainActor
    private func exerciseShowcase(provider: String) throws {
        guard let broker = ProcessInfo.processInfo.environment["PLOZZ_JELLYFIN_HOME_BROKER"] else {
            throw XCTSkip("Requires the authorized read-only live Home broker.")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--live-jellyfin-home", "--live-showcase-home"]
        app.launchEnvironment = [
            "PLOZZ_JELLYFIN_HOME_BROKER": broker + "/" + provider,
            "PLOZZ_LIVE_HOME_PROVIDER": provider,
            "PLOZZ_LIVE_HOME_RUN_ID": UUID().uuidString
        ]
        app.launch()
        defer { app.terminate() }
        let start = app.buttons["live-home-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 35))
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Real Home data ready"].waitForExistence(timeout: 60))
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 20))
        let initial = XCTAttachment(screenshot: app.screenshot())
        initial.name = "Live Showcase initial focus"
        initial.lifetime = .keepAlways
        add(initial)
        for _ in 0..<6 {
            if hero.exists && hero.hasFocus { break }
            XCUIRemote.shared.press(.up)
        }
        XCTAssertEqual(XCTWaiter.wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in hero.exists && hero.hasFocus }, object: nil)
        ], timeout: 10), .completed)
        func focusedCard() -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        }
        XCUIRemote.shared.press(.down)
        let rowQuery = app.scrollViews["showcase-rows"].scrollViews
        XCTAssertEqual(XCTWaiter.wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in rowQuery.count >= 4 }, object: nil)
        ], timeout: 5), .completed)
        let rows = rowQuery.allElementsBoundByIndex
        XCTAssertGreaterThanOrEqual(rows.count, 4, "The live library must provide several real Home rows.")
        var shortRows = 0
        func assertGutterEntry(_ row: XCUIElement, from departure: CGRect) {
            let cards = row.buttons.allElementsBoundByIndex.sorted { $0.frame.maxX < $1.frame.maxX }
            if cards.count <= 3, let last = cards.last, departure.minX > last.frame.maxX {
                XCTAssertTrue(last.hasFocus, "A short real row must select its nearest edge card.")
            }
        }
        for (index, row) in rows.enumerated() {
            let departure = focusedCard().frame
            if index > 0 { XCUIRemote.shared.press(.down) }
            XCTAssertEqual(XCTWaiter.wait(for: [
                XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    row.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists
                }, object: nil)
            ], timeout: 5), .completed, "Down must enter the immediately adjacent real row.")
            if index > 0 { assertGutterEntry(row, from: departure) }
            if row.buttons.count <= 3 { shortRows += 1 }
            for _ in 0..<4 { XCUIRemote.shared.press(.right) }
            if row.buttons.count > 1 {
                let cards = row.buttons.allElementsBoundByIndex
                let right = try XCTUnwrap(cards.firstIndex { $0.hasFocus })
                XCUIRemote.shared.press(.left)
                let left = try XCTUnwrap(cards.firstIndex { $0.hasFocus })
                if right == left {
                    let failure = XCTAttachment(screenshot: app.screenshot())
                    failure.name = "Live Showcase horizontal focus"
                    failure.lifetime = .keepAlways
                    add(failure)
                }
                XCTAssertNotEqual(right, left, "The live row must support horizontal navigation; row \(index), cards \(cards.count).")
                XCUIRemote.shared.press(.right)
                XCTAssertTrue(cards[right].hasFocus)
            }
        }
        for row in rows.dropLast().reversed() {
            let departure = focusedCard().frame
            XCUIRemote.shared.press(.up)
            XCTAssertEqual(XCTWaiter.wait(for: [
                XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    row.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists
                }, object: nil)
            ], timeout: 5), .completed, "Up must enter the immediately adjacent real row.")
            assertGutterEntry(row, from: departure)
        }
        XCUIRemote.shared.press(.up)
        XCTAssertTrue(hero.exists && hero.hasFocus, "Up must return through the live rows to the Showcase hero.")
        let runID = try XCTUnwrap(app.launchEnvironment["PLOZZ_LIVE_HOME_RUN_ID"])
        XCTAssertEqual(notify_post("com.thatcube.Plozz.live-home.\(runID).finish"), UInt32(NOTIFY_STATUS_OK))
        XCTAssertTrue(app.staticTexts["Real Home measured"].waitForExistence(timeout: 10))
        print("LIVE_SHOWCASE passed provider=\(provider) realLibrary=true readOnly=true rows=\(rows.count) shortRows=\(shortRows)")
    }

    func testProfileRealHome() throws {
        #if targetEnvironment(simulator)
        guard ProcessInfo.processInfo.environment["PLOZZ_PERFORMANCE_ATTACH"] == "1",
              ProcessInfo.processInfo.environment["PLOZZ_JELLYFIN_HOME_BROKER"] != nil,
              let runID = ProcessInfo.processInfo.environment["PLOZZ_LIVE_HOME_RUN_ID"] else {
            throw XCTSkip("Requires the explicitly authorized live profiling lane.")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        XCTAssertEqual(app.state, .runningForeground)
        let start = app.buttons["live-home-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 35))
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasFocus == true"), object: start)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Real Home data ready"].waitForExistence(timeout: 35))
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 5)
        XCTAssertTrue(hero.hasFocus)
        func focusedLabel() -> String {
            app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch.label
        }
        var rowDepth = 0
        for depth in 1...8 {
            XCUIRemote.shared.press(.down)
            let before = focusedLabel()
            XCUIRemote.shared.press(.right)
            let moved = !before.isEmpty && before != focusedLabel()
            XCUIRemote.shared.press(.left)
            if moved {
                rowDepth = depth
                break
            }
        }
        XCTAssertGreaterThan(rowDepth, 0, "Real data must include a horizontally navigable media row.")
        for _ in 0..<rowDepth { XCUIRemote.shared.press(.up) }
        XCTAssertTrue(hero.hasFocus)
        XCTAssertEqual(notify_post("com.thatcube.Plozz.live-home.\(runID).navigation"), UInt32(NOTIFY_STATUS_OK))
        for _ in 0..<3 {
            for _ in 0..<rowDepth { XCUIRemote.shared.press(.down) }
            XCTAssertFalse(hero.hasFocus)
            let before = focusedLabel()
            for _ in 0..<4 { XCUIRemote.shared.press(.right) }
            XCTAssertTrue(before != focusedLabel(), "Native horizontal focus must actually move.")
            for _ in 0..<4 { XCUIRemote.shared.press(.left) }
            for _ in 0..<rowDepth { XCUIRemote.shared.press(.up) }
            XCTAssertTrue(hero.hasFocus)
        }
        XCTAssertEqual(notify_post("com.thatcube.Plozz.live-home.\(runID).finish"), UInt32(NOTIFY_STATUS_OK))
        XCTAssertTrue(app.staticTexts["Real Home measured"].waitForExistence(timeout: 10))
        #else
        throw XCTSkip("The live profiling lane is simulator-only.")
        #endif
    }
}
