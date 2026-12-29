#if targetEnvironment(simulator) || os(macOS)
import Network
import XCTest
#if os(iOS)
import UIKit
#endif

/// One opt-in XCTest session, scoped to a synthetic host. Never accept a
/// bundle identifier, arbitrary launch arguments or a screen-wide capture.
@MainActor
final class UIProbeTests: XCTestCase {
    func testSession() async throws {
        guard let configuration = ProcessInfo.processInfo.environment["PLOZZ_UI_PROBE"] else {
            throw XCTSkip("Run through tools/ui-probe.py")
        }
        let fields = configuration.split(separator: ":").map(String.init)
        guard fields.count == 3, let port = NWEndpoint.Port(fields[0]) else {
            throw ProbeError("Invalid probe configuration")
        }
        // Only the controller writes files; the test runner connects once and never listens.
        let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        connection.start(queue: .global())
        defer { connection.cancel() }
        try await reply(["session": fields[1]], to: connection)
        let fixture = fields[2]
        let start = ProcessInfo.processInfo.systemUptime
        continueAfterFailure = false
        #if os(macOS)
        let app = try OffscreenProbe(test: self, fixture: fixture)
        defer { app.close() }
        let ready = fixture == "controls" ? "show-username" : fixture
        _ = try await app.execute("wait \(ready)")
        #else
        let app = XCUIApplication()
        let ready: String
        switch fixture {
        case let name where name.hasPrefix("view."):
            app.launchEnvironment["PLOZZ_FEATURE_SHOT"] = name
            ready = name
        case "playback":
            #if os(tvOS)
            app.launchArguments = ["--read-ahead-settings-fixture", "--playback-settings-workspace", "--probe-playback-fixture"]
            #else
            app.launchArguments = ["--playback-settings-fixture"]
            #endif
            ready = "Autoplay next episode"
        #if os(tvOS)
        case "navigation":
            app.launchArguments = ["--navigation-handoff-fixture", "--navigation-card-row"]
            ready = "handoff-page-home"
        case "rails":
            app.launchArguments = ["--focus-navigation-fixture"]
            ready = "Navigation fixture ready"
        case "showcase":
            app.launchArguments = [
                "--production-home-fixture", "--native-sidebar-home", "--short-showcase-rows",
                "--hero-showcase-home", "--distinct-home-artwork", "--focus-style=system",
                "-PlozzHardwareTier", "legacy"
            ]
            ready = "home-hero-action-row"
        case "appearance", "cards":
            app.launchArguments = ["--probe-\(fixture)-fixture"]
            ready = fixture == "cards" ? "card-labels-recommended" : "Black"
        #elseif os(iOS)
        case "appearance":
            app.launchArguments = ["--appearance-interaction-fixture"]
            ready = "appearance-cards"
        case "cards":
            app.launchArguments = ["--appearance-interaction-fixture", "--probe-cards-fixture"]
            ready = "card-label-customization"
        case "settings":
            app.launchArguments = ["--settings-interaction-fixture"]
            ready = "settings-category-appearance"
        case "home-settings":
            app.launchArguments = ["--settings-interaction-fixture", "--libraries-in-more"]
            ready = "settings-category-editHome"
        case "navigation":
            app.launchArguments = ["--navigation-interaction-fixture", "--navigation-scroll-fixture"]
            ready = "Search"
        #endif
        case "detail":
            app.launchArguments = ["--detail-selection-fixture"]
            ready = "detail-hero-play"
        default: throw ProbeError("Unsupported fixture: \(fixture)")
        }
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        if fixture.hasPrefix("view.") {
            guard app.wait(for: .runningForeground, timeout: 20) else { throw ProbeError("Fixture did not launch") }
        } else {
            try require(element(ready, in: app), named: ready, timeout: 20)
        }
        #endif
        let launchMS = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        try await reply(["ready": ready, "launch_ms": launchMS], to: connection)

        for _ in 1...500 {
            let size = try await receive(2, from: connection).reduce(0) { $0 * 256 + Int($1) }
            guard size > 0, size <= 4096 else { throw ProbeError("Invalid command length") }
            let command = String(decoding: try await receive(size, from: connection), as: UTF8.self)
            let result: [String: Any]
            do {
                #if os(macOS)
                result = try await app.execute(command)
                #else
                result = try execute(command, in: app)
                #endif
            } catch {
                try await reply(["error": String(describing: error)], to: connection)
                throw error
            }
            try await reply(result, to: connection)
            if command == "quit" { return }
        }
        throw ProbeError("Session command limit exceeded")
    }

    private func receive(_ count: Int, from connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error { continuation.resume(throwing: error) }
                else if let data, data.count == count { continuation.resume(returning: data) }
                else { continuation.resume(throwing: ProbeError("Controller disconnected")) }
            }
        }
    }

    private func reply(_ result: [String: Any], to connection: NWConnection) async throws {
        var data = try JSONSerialization.data(withJSONObject: result)
        data.append(10)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    #if targetEnvironment(simulator)
    private func element(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR label == %@ OR title == %@", name, name, name
        )).firstMatch
    }

    private func require(_ target: XCUIElement, named name: String, timeout: TimeInterval = 5) throws {
        // XCTest's waiter delays its first poll even when the element is already present.
        guard target.exists || target.waitForExistence(timeout: timeout) else { throw ProbeError("Missing: \(name)") }
    }

    private func execute(_ command: String, in app: XCUIApplication) throws -> [String: Any] {
        if command == "quit" { return ["closed": true] }
        guard app.state == .runningForeground else { throw ProbeError("Fixture is not in the foreground") }
        if command == "shot" {
            return ["image": app.screenshot().pngRepresentation.base64EncodedString()]
        }
        #if os(iOS)
        if command == "jpeg" {
            let screenshot = app.screenshot().image
            guard let pixels = screenshot.cgImage, let data = screenshot.jpegData(compressionQuality: 0.85),
                  app.state == .runningForeground else { throw ProbeError("Cannot capture the foreground fixture") }
            return ["image": data.base64EncodedString(), "format": "jpeg",
                    "width": pixels.width, "height": pixels.height]
        }
        #endif
        if command == "tree" {
            return ["tree": app.debugDescription]
        }
        let parts = command.split(separator: " ", maxSplits: 1).map(String.init)
        if parts.count == 2, parts[0] == "wait" || parts[0] == "read" {
            let target = element(parts[1], in: app)
            try require(target, named: parts[1])
            if parts[0] == "wait" { return ["found": parts[1]] }
            let snapshot = try target.snapshot()
            return ["identifier": snapshot.identifier, "label": snapshot.label, "title": snapshot.title,
                    "enabled": snapshot.isEnabled, "selected": snapshot.isSelected,
                    "value": snapshot.value.map { String(describing: $0) } ?? ""]
        }
        #if os(tvOS)
        let buttons: [String: XCUIRemote.Button] = [
            "up": .up, "down": .down, "left": .left, "right": .right, "select": .select, "menu": .menu
        ]
        if let button = buttons[command] {
            XCUIRemote.shared.press(button)
        } else if parts.count == 2, parts[0] == "focus" {
            let target = app.descendants(matching: .any).matching(NSPredicate(
                format: "hasFocus == true AND (identifier == %@ OR label == %@ OR title == %@)",
                parts[1], parts[1], parts[1]
            )).firstMatch
            try require(target, named: "focus on \(parts[1])")
            let snapshot = try target.snapshot()
            return ["focus": snapshot.identifier, "label": snapshot.label]
        } else if command != "focus" {
            throw ProbeError("Unsupported remote command: \(command)")
        }
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard focused.exists else { return ["focus": NSNull()] }
        let snapshot = try focused.snapshot()
        return ["focus": snapshot.identifier, "label": snapshot.label]
        #else
        if parts.first == "swipe" {
            switch command {
            case "swipe up": app.swipeUp()
            case "swipe down": app.swipeDown()
            case "swipe left": app.swipeLeft()
            case "swipe right": app.swipeRight()
            default: throw ProbeError("Unsupported gesture: \(command)")
            }
            return ["gesture": command]
        }
        guard parts.count == 2, ["tap", "toggle"].contains(parts[0]) else { throw ProbeError("Unsupported action: \(command)") }
        let target = element(parts[1], in: app)
        guard target.exists, target.isHittable else { throw ProbeError("Not hittable: \(parts[1])") }
        if parts[0] == "toggle" {
            guard target.elementType == .switch, let previous = target.value as? String, ["0", "1"].contains(previous) else {
                throw ProbeError("Expected a binary switch: \(parts[1])")
            }
            target.tap()
            let expected = previous == "1" ? "0" : "1"
            guard target.value as? String == expected else {
                throw ProbeError("Switch did not change: \(parts[1])")
            }
            return ["target": parts[1], "previous": previous, "value": expected]
        }
        target.tap()
        return ["target": parts[1]]
        #endif
    }
    #endif
}

struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
#endif
