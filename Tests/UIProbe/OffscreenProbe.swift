#if os(macOS)
import AppKit
import CoreModels
import CoreSecureStore
import FeatureAuthCore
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
    private var playbackSession: MacSession?
    private final class Mount {
        var name: String?
    }
    private let mount = Mount()

    init(test: XCTestCase, fixture: String = "settings") throws {
        let application = NSApplication.shared
        if application.activationPolicy() != .prohibited {
            application.setActivationPolicy(.prohibited)
        }
        guard application.activationPolicy() == .prohibited, !application.isActive else {
            throw ProbeError("Cannot guarantee a background-only test")
        }
        let storage = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults = storage
        let size: CGSize
        if fixture.hasPrefix("view.") {
            size = CGSize(width: 960, height: 780)
            host = NSHostingView(rootView: FeatureShot(name: fixture) { [mount] in mount.name = fixture }
                .frame(width: size.width, height: size.height)
                .background(.background)
                .defaultAppStorage(storage)
                .environment(\.accessibilityEnabled, true)
                .environment(\.locale, Locale(identifier: "en_US")))
        } else if fixture == "playback" {
            let session = MacSession(defaults: storage, initialVolume: 0,
                                     localState: try DurableLocalStateStore(secureStore: InMemorySecureStore()))
            session.restore { AccountStore(secureStore: InMemorySecureStore()) }
            session.choosingServer = true
            let server = MediaServer(id: "fixture", name: "Cinema",
                                     baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
            try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
            playbackSession = session
            let viewer = try XCTUnwrap(session.viewer)
            viewer.appearance.theme = .dark
            let view = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .playback)
                .defaultAppStorage(storage)
                .transaction { $0.disablesAnimations = true }
                .environment(\.accessibilityEnabled, true)
                .environment(\.locale, Locale(identifier: "en_US")))
            view.sizingOptions = []
            host = view
            size = CGSize(width: 960, height: 780)
        } else {
            switch fixture {
            case "settings": size = CGSize(width: 540, height: 240)
            case "cards": size = CGSize(width: 650, height: 530)
            case "appearance": size = CGSize(width: 650, height: 300)
            default: throw ProbeError("Unsupported fixture: \(fixture)")
            }
            host = Self.appearanceHost(fixture: fixture, size: size, storage: storage)
        }
        panel = test.offscreenWindow(size: size)
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.ignoresMouseEvents = true
        panel.contentView = host
    }

    private static func appearanceHost(fixture: String, size: CGSize, storage: UserDefaults) -> NSView {
        let viewer = MacViewer(profileID: "guest", defaults: storage)
        let model = viewer.appearance
        model.theme = .dark
        model.gradientEnabled = true
        return NSHostingView(rootView: VStack(spacing: 12) {
            if fixture == "cards" {
                MacCardAppearanceControls(watch: viewer.watchStatus, density: viewer.density)
                MacCardStyleControl(cards: viewer.cards, watchStatus: viewer.watchStatus)
            } else {
                MacThemeControls(model: model)
                if fixture == "appearance" {
                    MacTransparencyControl(model: viewer.transparency)
                }
            }
        }
        .padding(20)
        .frame(width: size.width, height: size.height)
        .background { MacPageBackground() }
        .macAppearance(model)
        .defaultAppStorage(storage)
        .transaction { $0.disablesAnimations = true }
        .environment(\.accessibilityEnabled, true)
        .environment(\.locale, Locale(identifier: "en_US")))
    }

    func close() {
        panel.close()
        playbackSession?.library?.deactivate()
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
    func testJPEGTileRendersTheLiveSwitchWithoutShowingThePanel() async throws {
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

        _ = try await probe.execute("wait gradient-backgrounds")
        let full = try await capture("jpeg")
        let before = try await capture("tile gradient-backgrounds")
        XCTAssertLessThan(before.pixelsWide * before.pixelsHigh, full.pixelsWide * full.pixelsHigh)
        _ = try await probe.execute("press gradient-backgrounds")
        let after = try await capture("tile gradient-backgrounds")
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
        let before = try await probe.execute("read gradient-backgrounds")
        _ = try await probe.execute("press gradient-backgrounds")
        let after = try await probe.execute("read gradient-backgrounds")
        XCTAssertNotEqual(try XCTUnwrap(before["value"] as? String), try XCTUnwrap(after["value"] as? String))
        let toggled = try await probe.execute("toggle gradient-backgrounds")
        XCTAssertEqual(toggled["previous"] as? String, after["value"] as? String)
        XCTAssertEqual(toggled["value"] as? String, before["value"] as? String)
        XCTAssertFalse(NSApp.isActive)
        XCTAssertNil(NSApp.keyWindow)
        XCTAssertFalse(NSApp.windows.contains(where: \.isVisible))
    }
}
#endif
