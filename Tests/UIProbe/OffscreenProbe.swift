#if os(macOS)
import AppKit
import SwiftUI
import XCTest

private struct ProbeControls: View {
    @State private var showUsername = true

    var body: some View {
        VStack(spacing: 20) {
            TrackerConnectedStatus(username: showUsername ? "Viewer" : nil)
            Toggle("Show username", isOn: $showUsername)
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("show-username")
        }
    }
}

/// Unhosted XCTest: no app launch, global input, desktop capture or AX permission.
@MainActor
final class OffscreenProbe {
    private let panel: NSPanel
    private let host: NSView
    private let suite = "Plozz.OffscreenProbe.\(UUID().uuidString)"
    private let defaults: UserDefaults
    private final class Mount {
        var name: String?
    }
    private let mount = Mount()

    init(test: XCTestCase, fixture: String = "controls") throws {
        let application = NSApplication.shared
        if application.activationPolicy() != .prohibited {
            application.setActivationPolicy(.prohibited)
        }
        guard application.activationPolicy() == .prohibited, !application.isActive else {
            throw ProbeError("Cannot guarantee a background-only test")
        }
        let storage = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults = storage
        guard fixture == "controls" || fixture.hasPrefix("view.") else {
            throw ProbeError("Unsupported fixture: \(fixture)")
        }
        let size = fixture == "controls" ? CGSize(width: 540, height: 240) : CGSize(width: 960, height: 780)
        host = NSHostingView(rootView: Group { [mount] in
            if fixture == "controls" {
                ProbeControls()
            } else {
                FeatureShot(name: fixture) { mount.name = fixture }
            }
        }
        .frame(width: size.width, height: size.height)
        .background(.background)
        .defaultAppStorage(storage)
        .transaction { $0.disablesAnimations = true }
        .environment(\.accessibilityEnabled, true)
        .environment(\.locale, Locale(identifier: "en_US")))
        panel = test.offscreenWindow(size: size)
        panel.appearance = NSAppearance(named: .darkAqua)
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
        if command == "shot" || command == "jpeg" {
            let image = try renderedShelf(host)
            if command == "jpeg" { return try jpeg(image) }
            let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
            return ["image": png.base64EncodedString()]
        }
        let parts = command.split(separator: " ", maxSplits: 1).map(String.init)
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            host.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            if let name = mount.name, command == "wait \(name)" { return ["found": name] }
            let controls = elements(host)
            if command == "tree" { return ["tree": controls.map(describe)] }
            guard parts.count == 2, ["wait", "press", "toggle", "read", "tile"].contains(parts[0]) else {
                throw ProbeError("Unsupported offscreen action: \(command)")
            }
            let name = parts[1]
            let matches = controls.lazy.filter {
                $0.accessibilityIdentifier?() == name || $0.accessibilityLabel?() == name || $0.accessibilityTitle?() == name
            }
            if parts[0] == "tile" { return try tile(Array(matches), named: name) }
            if let target = matches.first {
                if parts[0] == "read" { return describe(target) }
                if parts[0] == "wait" { return ["found": name] }
                if parts[0] == "toggle" {
                    guard matches.count == 1, target.accessibilityRole?() == .checkBox,
                          let previous = describe(target)["value"], previous == "0" || previous == "1" else {
                        throw ProbeError("Expected one binary switch: \(name)")
                    }
                    guard target.accessibilityPerformPress?() == true else { throw ProbeError("Cannot press: \(name)") }
                    let expected = previous == "1" ? "0" : "1"
                    repeat {
                        await Task.yield()
                        if try await execute("read \(name)")["value"] as? String == expected {
                            return ["target": name, "previous": previous, "value": expected]
                        }
                        try await Task.sleep(for: .milliseconds(4))
                    } while ContinuousClock.now < deadline
                    throw ProbeError("Switch did not change: \(name)")
                }
                guard target.accessibilityPerformPress?() == true else { throw ProbeError("Cannot press: \(name)") }
                await Task.yield()
                return ["target": name]
            }
            try await Task.sleep(for: .milliseconds(25))
        } while ContinuousClock.now < deadline
        throw ProbeError("Missing: \(parts[1])")
    }

    private func tile(_ matches: [AnyObject], named name: String) throws -> [String: Any] {
        guard let target = matches.first else { throw ProbeError("Missing: \(name)") }
        guard matches.count == 1 else { throw ProbeError("Ambiguous: \(name)") }
        guard let frame = target.accessibilityFrame?(), !frame.isEmpty, !frame.isInfinite,
              frame.minX.isFinite, frame.minY.isFinite, frame.maxX.isFinite, frame.maxY.isFinite else {
            throw ProbeError("No accessibility frame: \(name)")
        }
        // AX frames are in screen points; convert through the hidden panel into the host's flipped coordinates.
        let local = host.convert(panel.convertFromScreen(frame), from: nil)
        let area = host.backingAlignedRect(local, options: .alignAllEdgesOutward).intersection(host.bounds)
        guard !area.isEmpty, let image = host.bitmapImageRepForCachingDisplay(in: area) else {
            throw ProbeError("Cannot capture: \(name)")
        }
        host.cacheDisplay(in: area, to: image)
        return try jpeg(image)
    }

    private func jpeg(_ image: NSBitmapImageRep) throws -> [String: Any] {
        guard let data = image.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
            throw ProbeError("Cannot encode JPEG")
        }
        return ["image": data.base64EncodedString(), "width": image.pixelsWide,
                "height": image.pixelsHigh, "format": "jpeg"]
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
    func testJPEGTileRendersTheCheckboxWithoutShowingThePanel() async throws {
        let probe = try OffscreenProbe(test: self)
        defer { probe.close() }
        @MainActor
        func capture(_ command: String) async throws -> NSBitmapImageRep {
            let result = try await probe.execute(command)
            XCTAssertEqual(result["format"] as? String, "jpeg")
            let encoded = try XCTUnwrap(result["image"] as? String)
            let data = try XCTUnwrap(Data(base64Encoded: encoded))
            XCTAssertTrue(data.starts(with: [0xff, 0xd8]))
            let image = try XCTUnwrap(NSBitmapImageRep(data: data))
            XCTAssertEqual(result["width"] as? Int, image.pixelsWide)
            XCTAssertEqual(result["height"] as? Int, image.pixelsHigh)
            return image
        }

        _ = try await probe.execute("wait show-username")
        let full = try await capture("jpeg")
        let before = try await capture("tile show-username")
        XCTAssertLessThan(before.pixelsWide * before.pixelsHigh, full.pixelsWide * full.pixelsHigh)
        _ = try await probe.execute("press show-username")
        let after = try await capture("tile show-username")
        guard before.pixelsWide == after.pixelsWide, before.pixelsHigh == after.pixelsHigh else {
            return XCTFail("The switch tile changed size after pressing")
        }
        XCTAssertTrue((0..<before.pixelsHigh).contains { y in
            (0..<before.pixelsWide).contains { x in before.colorAt(x: x, y: y) != after.colorAt(x: x, y: y) }
        })
        XCTAssertFalse(NSApp.isActive)
        XCTAssertFalse(NSApp.windows.contains(where: \.isVisible))
    }

    func testPressChangesOnlyTheHiddenFixtureWithoutActivating() async throws {
        let probe = try OffscreenProbe(test: self)
        defer { probe.close() }
        let before = try await probe.execute("read show-username")
        _ = try await probe.execute("press show-username")
        let after = try await probe.execute("read show-username")
        XCTAssertNotEqual(try XCTUnwrap(before["value"] as? String), try XCTUnwrap(after["value"] as? String))
        let toggled = try await probe.execute("toggle show-username")
        XCTAssertEqual(toggled["previous"] as? String, after["value"] as? String)
        XCTAssertEqual(toggled["value"] as? String, before["value"] as? String)
        XCTAssertFalse(NSApp.isActive)
        XCTAssertNil(NSApp.keyWindow)
        XCTAssertFalse(NSApp.windows.contains(where: \.isVisible))
    }
}
#endif
