import AppKit
import CoreModels
import SharedRendering
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacAppearanceControlsTests: XCTestCase {
    private struct SchemeProbe: View {
        @Environment(\.colorScheme) private var scheme
        let report: (ColorScheme) -> Void

        var body: some View {
            Color.clear.onChange(of: scheme, initial: true) { report(scheme) }
        }
    }

    func testCompactAppearancePreviewsFollowControlsInLightAndDark() async throws {
        for scheme in [ColorScheme.light, .dark] {
            try await exerciseControls(scheme: scheme, compact: true)
        }
    }

    func testRegularAppearancePreviewsFollowControlsInLightAndDark() async throws {
        for scheme in [ColorScheme.light, .dark] {
            try await exerciseControls(scheme: scheme, compact: false)
        }
    }

    private func exerciseControls(scheme: ColorScheme, compact: Bool) async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let primary = ThemeSettingsStore(defaults: defaults)
        primary.save(.pureBlack)
        primary.saveGradientEnabled(false)
        let model = MacViewer(profileID: "guest", defaults: defaults).appearance
        model.theme = .system
        model.gradientEnabled = false

        let width: CGFloat = compact ? 494 : 600
        let height: CGFloat = compact ? 310 : 380
        var controlsHeight: CGFloat = 0
        var controlScheme: ColorScheme?
        let host = NSHostingView(rootView: VStack(spacing: 16) {
            VStack(spacing: 12) {
                MacThemeControls(model: model, compact: compact)
            }
            .controlSize(compact ? .regular : .large)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }
            MacLogoPicker()
        }
        .frame(width: width, height: height, alignment: .top)
        .background { MacPageBackground() }
        .background { SchemeProbe { controlScheme = $0 } }
        .macContentScheme()
        .macAppearance(model)
        .defaultAppStorage(defaults)
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.colorScheme, scheme)
        .environment(\._accessibilityReduceMotion, compact))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: width, height: height))
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        func wait(_ message: String, until ready: () throws -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            repeat {
                await Task.yield()
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                if try ready() { return }
                try await Task.sleep(for: .milliseconds(16))
            } while ContinuousClock.now < deadline
            let shot = XCTAttachment(data: try pixels(host.bounds), uniformTypeIdentifier: "public.png")
            shot.name = "Appearance-Failed-\(Int(width))"
            shot.lifetime = .keepAlways
            add(shot)
            XCTFail("\(message); theme=\(model.theme), scheme=\(String(describing: controlScheme)), gradient=\(model.gradientEnabled), height=\(controlsHeight), blue=\(try blue())")
            throw AppError.invalidResponse
        }

        func press(x: CGFloat, top: CGFloat) throws {
            let point = CGPoint(x: x, y: host.isFlipped ? top : height - top)
            try click(window, at: host.convert(point, to: nil))
        }

        func bitmap(_ rect: CGRect) throws -> NSBitmapImageRep {
            var area = rect
            if !host.isFlipped { area.origin.y = height - rect.maxY }
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: area))
            host.cacheDisplay(in: area, to: image)
            return image
        }

        func pixels(_ rect: CGRect) throws -> Data {
            try XCTUnwrap(bitmap(rect).representation(using: .png, properties: [:]))
        }

        // Sample the unobstructed welcome background, not the grouped Settings surface.
        func blue(offset: CGFloat = 5) throws -> CGFloat {
            let patch = try bitmap(.init(x: width * 0.6, y: controlsHeight + offset, width: 3, height: 3))
            return try XCTUnwrap(patch.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB)).blueComponent
        }

        try await wait("Theme controls were not laid out") { controlsHeight > 100 }
        // Compare the system override with actual device-space renders, not unconverted palette values.
        var measured: [AppTheme: CGFloat] = [:]
        for (index, choice) in AppTheme.pickerOrder.enumerated() {
            try press(x: width * (CGFloat(index) + 0.5) / 4, top: 36)
            try await wait("Missing live background for \(choice)") {
                guard model.theme == choice, controlScheme == (choice.preferredColorScheme ?? scheme) else { return false }
                let value = try blue()
                switch choice {
                case .pureBlack: return value < 0.08
                case .dark: return (0.09...0.30).contains(value)
                case .light: return value > 0.90
                case .system:
                    let target = try XCTUnwrap(measured[scheme == .light ? .light : .dark])
                    return abs(value - target) < 0.02
                }
            }
            measured[choice] = try blue()
            XCTAssertFalse(model.gradientEnabled)
        }

        let systemBlue = try XCTUnwrap(measured[.system])
        let swatch = CGRect(x: width * 0.56, y: 26, width: width * 0.17, height: 20)
        let flat = try pixels(swatch)
        try press(x: width - 17, top: controlsHeight - 10)
        try await wait("Gradient switch didn't update both the swatch and the welcome background") {
            try model.gradientEnabled && abs(blue() - systemBlue) > 0.018 && pixels(swatch) != flat
        }

        XCTAssertEqual(try blue(offset: -10), try blue(), accuracy: 0.02,
                       "The toggle should inherit the page background, not draw a separate gradient")
        let gradientRow = CGRect(x: 0, y: controlsHeight - 20, width: 160, height: 20)
        let original = try pixels(gradientRow)
        try press(x: width / 2, top: controlsHeight + 52)
        try await wait("The logo picker didn't save the selected mark") {
            defaults.string(forKey: "com.plozz.logo") == PlozzLogoChoice.mascot.rawValue
        }
        XCTAssertEqual(try pixels(gradientRow), original, "Logo selection must not change the gradient control")
        // A native bordered button can draw a smaller corner than its requested border shape.
        let edge = try bitmap(.init(x: 0, y: 0, width: 28, height: 8))
        func edgeBlue(_ x: Int) throws -> CGFloat {
            let sample = edge.colorAt(x: edge.pixelsWide * x / 28, y: edge.pixelsHigh * 3 / 8)
            return try XCTUnwrap(sample?.usingColorSpace(.sRGB)).blueComponent
        }
        XCTAssertEqual(try edgeBlue(3), try edgeBlue(0), accuracy: 0.015, "Background must show through the corner")
        XCTAssertGreaterThan(abs(try edgeBlue(22) - edgeBlue(3)), 0.025, "The card face must still fill its top edge")
        let shot = XCTAttachment(data: try pixels(host.bounds), uniformTypeIdentifier: "public.png")
        shot.name = "Appearance-\(scheme == .light ? "light" : "dark")-\(Int(width))"
        shot.lifetime = .keepAlways
        add(shot)

        let restored = ThemeSettingsStore(defaults: defaults, namespace: "guest")
        XCTAssertEqual(restored.load(), .system)
        XCTAssertTrue(restored.loadGradientEnabled())
        XCTAssertEqual(primary.load(), .pureBlack)
        XCTAssertFalse(primary.loadGradientEnabled())
    }
}
