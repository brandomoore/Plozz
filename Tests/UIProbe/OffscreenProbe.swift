#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import AppShellMac

/// Unhosted XCTest: no app launch, global input, desktop capture or AX permission.
@MainActor
final class OffscreenProbe {
    private let panel: NSPanel
    private let host: NSView
    private let suite = "Plozz.OffscreenProbe.\(UUID().uuidString)"
    private let defaults: UserDefaults

    init(test: XCTestCase) throws {
        let application = NSApplication.shared
        if application.activationPolicy() != .prohibited {
            application.setActivationPolicy(.prohibited)
        }
        guard application.activationPolicy() == .prohibited, !application.isActive else {
            throw ProbeError("Cannot guarantee a background-only test")
        }
        let storage = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults = storage
        let model = MacViewer(profileID: "guest", defaults: storage).appearance
        let size = CGSize(width: 540, height: 240)
        host = NSHostingView(rootView: VStack(spacing: 12) {
            MacThemeControls(model: model)
        }
        .padding(20)
        .frame(width: size.width, height: size.height)
        .background { MacPageBackground() }
        .macAppearance(model)
        .defaultAppStorage(storage)
        .transaction { $0.disablesAnimations = true }
        .environment(\.accessibilityEnabled, true)
        .environment(\.locale, Locale(identifier: "en_US")))
        panel = test.offscreenWindow(size: size)
        panel.ignoresMouseEvents = true
        panel.contentView = host
    }

    func close() {
        panel.close()
        defaults.removePersistentDomain(forName: suite)
    }

    func execute(_ command: String) async throws -> [String: Any] {
        guard NSApp.activationPolicy() == .prohibited, !NSApp.isActive, !panel.isKeyWindow,
              !panel.isVisible, panel.alphaValue == 0, panel.ignoresMouseEvents else {
            throw ProbeError("Offscreen isolation lost")
        }
        if command == "quit" { return ["closed": true] }
        if command == "shot" {
            let image = try renderedShelf(host)
            let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
            return ["image": png.base64EncodedString()]
        }
        let parts = command.split(separator: " ", maxSplits: 1).map(String.init)
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            host.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            let controls = elements(host)
            if command == "tree" { return ["tree": controls.map(describe)] }
            guard parts.count == 2, ["wait", "press", "read"].contains(parts[0]) else {
                throw ProbeError("Unsupported offscreen action: \(command)")
            }
            let name = parts[1]
            if let target = controls.first(where: {
                $0.accessibilityIdentifier?() == name || $0.accessibilityLabel?() == name || $0.accessibilityTitle?() == name
            }) {
                if parts[0] == "read" { return describe(target) }
                if parts[0] == "wait" { return ["found": name] }
                guard target.accessibilityPerformPress?() == true else { throw ProbeError("Cannot press: \(name)") }
                await Task.yield()
                return ["target": name]
            }
            try await Task.sleep(for: .milliseconds(25))
        } while ContinuousClock.now < deadline
        throw ProbeError("Missing: \(parts[1])")
    }

    // SwiftUI virtual nodes expose individual selectors, not the full AppKit protocol.
    private func elements(_ node: AnyObject, depth: Int = 0) -> [AnyObject] {
        guard depth < 24 else { return [] }
        return [node] + (node.accessibilityChildren?() ?? []).flatMap { elements($0 as AnyObject, depth: depth + 1) }
    }

    private func describe(_ node: AnyObject) -> [String: String] {
        let value: Any? = node.accessibilityValue?()
        return ["identifier": node.accessibilityIdentifier?() ?? "", "label": node.accessibilityLabel?() ?? "",
                "title": node.accessibilityTitle?() ?? "", "value": value.map { String(describing: $0) } ?? ""]
    }
}

@MainActor
final class OffscreenProbeTests: XCTestCase {
    func testPressChangesOnlyTheHiddenFixtureWithoutActivating() async throws {
        let probe = try OffscreenProbe(test: self)
        defer { probe.close() }
        let before = try await probe.execute("read gradient-backgrounds")
        _ = try await probe.execute("press gradient-backgrounds")
        let after = try await probe.execute("read gradient-backgrounds")
        XCTAssertNotEqual(try XCTUnwrap(before["value"] as? String), try XCTUnwrap(after["value"] as? String))
        XCTAssertFalse(NSApp.isActive)
        XCTAssertNil(NSApp.keyWindow)
        XCTAssertFalse(NSApp.windows.contains(where: \.isVisible))
    }
}
#endif
