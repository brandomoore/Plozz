import AppKit
import CoreModels
import SharedRendering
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
        guest.density.density = .extraLarge
        guest.watchStatus.indicator = .watched
        guest.watchStatus.color = .orange
        guest.watchStatus.episodeCountStyle = .floating
        guest.nightShift.settings.scheduleMode = .manual
        guest.nightShift.settings.macManualOnTime = Date(timeIntervalSinceReferenceDate: 86_340)
        guest.nightShift.settings.macManualOffTime = Date(timeIntervalSinceReferenceDate: 86_460)
        guest.nightShift.isPreviewing = true

        XCTAssertEqual(TransparencyPreferenceStore(defaults: defaults).load(), .on)
        XCTAssertTrue(NightShiftSettingsStore(defaults: defaults).load().isEnabled)
        let restored = MacViewer(profileID: "guest", defaults: defaults)
        XCTAssertEqual(restored.transparency.preference, .off)
        XCTAssertEqual(restored.cards.style, .framed)
        XCTAssertEqual(restored.density.density, .extraLarge)
        XCTAssertEqual(restored.watchStatus.indicator, .watched)
        XCTAssertEqual(restored.watchStatus.color, .orange)
        XCTAssertEqual(restored.watchStatus.episodeCountStyle, .floating)
        XCTAssertEqual(primary.density.density, .default)
        XCTAssertEqual(primary.watchStatus.color, .default)
        XCTAssertFalse(restored.nightShift.settings.isEnabled)
        XCTAssertFalse(restored.nightShift.isPreviewing)
        XCTAssertEqual(restored.nightShift.settings.manualOnMinutes, 1439)
        XCTAssertEqual(restored.nightShift.settings.manualOffMinutes, 1)
        XCTAssertEqual(restored.nightShift.settings.macManualOffTime.timeIntervalSinceReferenceDate, 60)
        restored.transparency.preference = .system
        restored.cards.style = .borderless
        restored.watchStatus.color = .purple
        guest.refreshSyncedSettings()
        XCTAssertEqual(guest.watchStatus.color, .purple)
        XCTAssertEqual(guest.density.density, .extraLarge)
        XCTAssertEqual(guest.transparency.preference, .system)
        XCTAssertEqual(guest.cards.style, .borderless)
    }

    func testSearchOnlyTargetsAvailableCircadianControls() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "guest", defaults: defaults)
        func targets() -> Set<String> { Set(MacAppearanceSearch.targets(for: viewer)) }
        let base: Set<String> = ["liquid-glass", "card-style", "circadian", "watch-indicators", "watch-indicator-color",
                                 "episode-count", "episode-count-style", "display-size"]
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

    func testSeriesWatchMarkRecognizesEpisodeHistoryWithoutAPercentage() throws {
        for started in [false, true] {
            let item = MediaItem(id: "series", title: "Series", kind: .series, hasBeenPlayed: started)
            let card = Color.white.frame(width: 120, height: 180)
                .macWatchStatus(item, spoilers: .default)
                .environment(\.plozzWatchStatusIndicator, .unwatched)
                .environment(\.plozzWatchIndicatorColor, .red)
            let corner = try pixel(card, x: 109, y: 9)
            XCTAssertEqual(corner.redComponent > corner.blueComponent + 0.4, !started)
        }
    }

    func testWatchChoicesUpdateMountedPostersAndKeepCountsIndependent() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        let viewer = MacViewer(profileID: "guest", defaults: defaults)
        let watch = viewer.watchStatus
        watch.color = .red
        let size = CGSize(width: 900, height: 360)
        let host = NSHostingView(rootView: CardAppearanceFixture(viewer: viewer) {
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 12) {
                    MacCardAppearanceControls(watch: watch, density: viewer.density)
                }
                .toggleStyle(MacSettingsSwitchStyle())
                .frame(width: 540)
                ForEach([
                    MediaItem(id: "new", title: "New", kind: .movie),
                    MediaItem(id: "seen", title: "Seen", kind: .movie, isPlayed: true),
                    MediaItem(id: "show", title: "Show", kind: .series, unwatchedEpisodeCount: 3)
                ], id: \.id) { item in
                    MacCardFace(item: item, style: .poster, titleLogo: .off).frame(width: 120)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(.white)
            .environment(session)
            .environment(\.colorScheme, .light)
        })
        let window = offscreenWindow(size: size)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func check(_ message: String, inset: Bool = false, _ matches: (NSColor, NSColor, NSColor) -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            repeat {
                await Task.yield()
                let bitmap = try renderedShelf(host)
                let scale = bitmap.pixelsWide / Int(size.width)
                func color(_ x: Int, _ y: Int) throws -> NSColor {
                    try XCTUnwrap(bitmap.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB))
                }
                let count = try inset ? color(886, 17) : color(882, 3)
                if try matches(color(649, 9), color(766, 16), count) { return }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < deadline
            XCTFail(message)
        }
        func red(_ color: NSColor) -> Bool { color.redComponent > color.blueComponent + 0.4 }
        try await check("Missing unwatched flag or attached count") { red($0) && !red($1) && $2.brightnessComponent < 0.5 }
        try click(window, at: .init(x: 86, y: size.height - 40))
        try await check("Watch selection did not move the mark") { !red($0) && red($1) && $2.brightnessComponent < 0.5 }
        watch.color = .blue
        try await check("The check did not recolor") { _, seen, _ in seen.blueComponent > seen.redComponent + 0.4 }
        try click(window, at: .init(x: 454, y: size.height - 40))
        try await check("Hiding marks also hid the count") { _, seen, count in
            watch.indicator == .hidden && seen.saturationComponent < 0.1 && count.brightnessComponent < 0.5
        }
        watch.episodeCountStyle = .floating
        try await check("Floating count still touches the edge") { _, _, count in count.brightnessComponent > 0.6 }
        try await check("Missing floating count", inset: true) { _, _, count in count.brightnessComponent < 0.5 }
        watch.showsUnwatchedEpisodeCount = false
        try await check("Count did not disappear", inset: true) { _, _, count in count.brightnessComponent > 0.6 }
        let restored = MacViewer(profileID: "guest", defaults: defaults)
        XCTAssertEqual(restored.watchStatus.indicator, .hidden)
        XCTAssertEqual(restored.watchStatus.color, .blue)
    }

    func testPlayerEpisodeMarkRespectsSpoilersProgressAndCurrentPlayback() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "guest", defaults: defaults)
        let session = MacSession(defaults: defaults, initialVolume: 0)
        viewer.watchStatus.color = .red
        viewer.watchStatus.showsProgressBars = false
        let episode = MediaItem(id: "episode", title: "Pilot", kind: .episode, runtime: 3600)
        var started = episode
        started.resumePosition = 600
        let host = NSHostingView(rootView: HStack(alignment: .top, spacing: 0) {
            MacPlayerEpisodeCard(item: episode, playing: false, spoilers: .default) {}.frame(width: 160)
            MacPlayerEpisodeCard(item: episode, playing: true, spoilers: .default) {}.frame(width: 160)
            MacPlayerEpisodeCard(item: episode, playing: false, spoilers: .init(isEnabled: true)) {}.frame(width: 160)
            MacPlayerEpisodeCard(item: started, playing: false, spoilers: .default) {}.frame(width: 160)
        }
        .frame(width: 640, height: 155, alignment: .top).background(.white)
        .environment(session).macMediaPreferences(viewer))
        let window = offscreenWindow(size: .init(width: 640, height: 155))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        await Task.yield()
        let image = try renderedShelf(host)
        let scale = image.pixelsWide / 640
        let flags = try (0..<4).map { index in
            let sample = try XCTUnwrap(image.colorAt(x: (160 * index + 149) * scale, y: 9 * scale)?.usingColorSpace(.sRGB))
            return sample.redComponent > sample.blueComponent + 0.4
        }
        XCTAssertEqual(flags, [true, false, false, false])
    }

    func testMountedRailKeepsQuarterPeekAndGridResizesAtEveryDensity() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "guest", defaults: defaults)
        var gridWidth: CGFloat = 0
        let host = NSHostingView(rootView: CardAppearanceFixture(viewer: viewer) {
            VStack(spacing: 0) {
                MacCardRail(title: Text("Movies"), customTitle: nil) { width in
                    ForEach(0..<24, id: \.self) { _ in Color.red.frame(width: width, height: 40) }
                }
                .frame(height: 76)
                MacMediaGrid {
                    Color.blue.frame(height: 20).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
                }
            }
            .background(.white)
        })
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 960, height: 96))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        for width in [CGFloat(555), 760, 835, 1035, 1240, 1342, 1357, 1523, 1900] {
            window.setContentSize(.init(width: width, height: 96))
            var columns: [Int] = []
            var grid: [CGFloat] = []
            for density in UIDensity.allCases {
                viewer.density.density = density
                let deadline = ContinuousClock.now + .seconds(3)
                var runs: [Int] = []
                var trailing = 0
                while true {
                    await Task.yield()
                    let bitmap = try renderedShelf(host)
                    let scale = bitmap.pixelsWide / Int(width)
                    runs = []
                    trailing = 0
                    for x in 0..<bitmap.pixelsWide {
                        let color = try XCTUnwrap(bitmap.colorAt(x: x, y: 56 * scale)?.usingColorSpace(.sRGB))
                        if color.redComponent > color.blueComponent + 0.5 { trailing += 1 }
                        else if trailing > 0 { runs.append(trailing); trailing = 0 }
                    }
                    if let first = runs.first, gridWidth > 0, abs(first - trailing * 4) <= 5,
                       abs(CGFloat(runs.reduce(0, +) + trailing) / CGFloat(scale)
                           + CGFloat(runs.count) * 20 * density.scale + MacRailLayout.inset - width) < CGFloat(runs.count) + 1 { break }
                    guard ContinuousClock.now < deadline else {
                        return XCTFail("Rail did not settle at \(width) \(density): \(runs), trailing \(trailing)")
                    }
                    try await Task.sleep(for: .milliseconds(15))
                }
                let first = try XCTUnwrap(runs.first)
                XCTAssertTrue(runs.allSatisfy { abs($0 - first) <= 2 }, "\(width) \(density): \(runs)")
                if density == .standard, width == 1342 || width == 1357 {
                    XCTAssertEqual(runs.count, 8)
                    XCTAssertEqual(CGFloat(first) / window.backingScaleFactor, 140, accuracy: 3)
                }
                columns.append(runs.count)
                grid.append(gridWidth)
            }
            XCTAssertGreaterThan(try XCTUnwrap(columns.first), try XCTUnwrap(columns.last))
            XCTAssertLessThan(try XCTUnwrap(grid.first), try XCTUnwrap(grid.last))
        }
    }

    private func pixel(_ view: some View, x: Int, y: Int) throws -> NSColor {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        return try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
    }
}

private struct CardAppearanceFixture<Content: View>: View {
    let viewer: MacViewer
    @ViewBuilder let content: () -> Content

    var body: some View { content().macMediaPreferences(viewer) }
}

private struct TransparencyProbe: View {
    @Environment(\.macReduceTransparency) private var opaque
    var body: some View { opaque ? Color.white : Color.black }
}
