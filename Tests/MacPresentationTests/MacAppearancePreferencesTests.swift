import AppKit
import CoreModels
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacAppearancePreferencesTests: XCTestCase {
    func testAppearanceUsesViewerScopeAndReloadsSyncedPreferences() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let primary = MacViewer(profileID: "owner", defaults: defaults, ownsRoot: true)
        let guest = MacViewer(profileID: "guest", defaults: defaults)
        primary.transparency.preference = .on
        primary.nightShift.settings.isEnabled = true
        guest.transparency.preference = .off
        guest.cards.style = .framed
        guest.nightShift.settings.scheduleMode = .manual
        guest.nightShift.settings.macManualOnTime = Date(timeIntervalSinceReferenceDate: 86_340)
        guest.nightShift.settings.macManualOffTime = Date(timeIntervalSinceReferenceDate: 86_460)
        guest.nightShift.isPreviewing = true

        XCTAssertEqual(TransparencyPreferenceStore(defaults: defaults).load(), .on)
        XCTAssertTrue(NightShiftSettingsStore(defaults: defaults).load().isEnabled)
        let restored = MacViewer(profileID: "guest", defaults: defaults)
        XCTAssertEqual(restored.transparency.preference, .off)
        XCTAssertEqual(restored.cards.style, .framed)
        XCTAssertFalse(restored.nightShift.settings.isEnabled)
        XCTAssertFalse(restored.nightShift.isPreviewing)
        XCTAssertEqual(restored.nightShift.settings.manualOnMinutes, 1439)
        XCTAssertEqual(restored.nightShift.settings.manualOffMinutes, 1)
        XCTAssertEqual(restored.nightShift.settings.macManualOffTime.timeIntervalSinceReferenceDate, 60)
        restored.transparency.preference = .system
        restored.cards.style = .borderless
        guest.refreshSyncedSettings()
        XCTAssertEqual(guest.transparency.preference, .system)
        XCTAssertEqual(guest.cards.style, .borderless)
    }

    func testSearchOnlyTargetsAvailableCircadianControls() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "guest", defaults: defaults)
        func targets() -> Set<String> { Set(MacAppearanceSearch.targets(for: viewer)) }
        let base: Set<String> = ["liquid-glass", "card-style", "circadian"]
        XCTAssertEqual(targets(), base)
        viewer.nightShift.settings.isEnabled = true
        let common = base.union(["circadian-warmth", "circadian-dimness", "circadian-schedule-mobile"])
        viewer.nightShift.settings.scheduleMode = .solar
        XCTAssertEqual(targets(), common.union(["circadian-region", "circadian-fade"]))
        viewer.nightShift.settings.scheduleMode = .manual
        XCTAssertEqual(targets(), common.union(["circadian-on", "circadian-off", "circadian-fade"]))
        viewer.nightShift.settings.scheduleMode = .alwaysOn
        XCTAssertEqual(targets(), common)
    }

    func testSceneMultipliesAtNightWithoutLiftingBlackOrTintingTheDay() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "guest", defaults: defaults)
        let model = viewer.nightShift
        model.settings.scheduleMode = .manual
        model.settings.manualOnMinutes = 20 * 60
        model.settings.manualOffMinutes = 6 * 60
        model.settings.warmth = .onFire
        model.settings.dimness = .none
        model.settings.isEnabled = true
        let clock = Calendar.current
        let noon = try XCTUnwrap(clock.date(from: DateComponents(year: 2026, month: 1, day: 12, hour: 12)))
        model.previewDate = noon
        func sample(_ x: Int) throws -> NSColor {
            let scene = HStack(spacing: 0) { Color.white; Color.black }
                .frame(width: 40, height: 20)
                .macAppearancePreferences(viewer)
            return try pixel(scene, x: x, y: 10)
        }
        XCTAssertGreaterThan(try sample(10).blueComponent, 0.95)
        model.previewDate = clock.date(byAdding: .hour, value: 12, to: noon)
        XCTAssertLessThan(try sample(10).blueComponent, 0.05)
        XCTAssertGreaterThan(try sample(10).redComponent, 0.95)
        XCTAssertLessThan(try sample(30).redComponent, 0.05)
        model.settings.dimness = .strong
        XCTAssertLessThan(try sample(10).redComponent, 0.75)
        model.settings.isEnabled = false
        XCTAssertGreaterThan(try sample(10).blueComponent, 0.95)
    }

    func testSceneFollowsSystemTransparencyUnlessViewerOverridesIt() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "guest", defaults: defaults)
        func opaque(system: Bool) throws -> Bool {
            let scene = TransparencyProbe().frame(width: 20, height: 20)
                .macAppearancePreferences(viewer)
                .environment(\._accessibilityReduceTransparency, system)
            return try pixel(scene, x: 10, y: 10).redComponent > 0.5
        }
        XCTAssertTrue(try opaque(system: true))
        XCTAssertFalse(try opaque(system: false))
        viewer.transparency.preference = .off
        XCTAssertTrue(try opaque(system: false))
        viewer.transparency.preference = .on
        XCTAssertFalse(try opaque(system: true))
    }

    func testCardPickerUpdatesLiveCardInsetAndPersistsSelection() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "guest", defaults: defaults)
        viewer.transparency.preference = .off
        let size = CGSize(width: 520, height: 210)
        let host = NSHostingView(rootView: MacCardStyleControl(cards: viewer.cards, watchStatus: viewer.watchStatus)
            .frame(width: size.width, height: size.height)
            .macAppearancePreferences(viewer))
        let window = offscreenWindow(size: size)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        func choose(_ style: CardStyle, at x: CGFloat) async throws {
            host.layoutSubtreeIfNeeded()
            try click(window, at: host.convert(.init(x: x, y: size.height / 2), to: nil))
            let deadline = ContinuousClock.now + .seconds(2)
            while viewer.cards.style != style, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(16))
            }
            XCTAssertEqual(CardStyleSettingsStore(defaults: defaults, namespace: "guest").load(), style)
        }
        func edgeContrast() throws -> CGFloat {
            let card = Color(.sRGB, red: 1, green: 0, blue: 0).macCardPresentation(viewer.cards.style)
                .frame(width: 100, height: 120)
                .macAppearancePreferences(viewer)
            let edge = try pixel(card, x: 4, y: 60)
            let center = try pixel(card, x: 50, y: 60)
            return abs(edge.redComponent - center.redComponent) + abs(edge.greenComponent - center.greenComponent)
        }
        try await choose(.framed, at: size.width * 0.75)
        XCTAssertGreaterThan(try edgeContrast(), 0.3)
        try await choose(.borderless, at: size.width * 0.25)
        XCTAssertLessThan(try edgeContrast(), 0.05)
    }

    private func pixel(_ view: some View, x: Int, y: Int) throws -> NSColor {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        return try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
    }
}

private struct TransparencyProbe: View {
    @Environment(\.macReduceTransparency) private var opaque
    var body: some View { opaque ? Color.white : Color.black }
}
