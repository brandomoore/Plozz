import AppKit
import Combine
import CoreModels
import FeatureAuthCore
import SwiftUI
import XCTest
@testable import AppShellMac
@testable import EnginePlozzigenMac

@MainActor
final class MacDiagnosticOverlayTests: XCTestCase {
    private func makeSession() throws -> MacSession {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        XCTAssertNil(session.failure)
        return session
    }

    private func wait(_ description: String, until ready: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            await Task.yield()
            if try ready() { return }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        XCTFail(description)
        throw AppError.invalidResponse
    }

    func testSettingsSearchAndSwitchesFollowTheActiveViewerAcrossWindows() async throws {
        let session = try makeSession()
        let original = try XCTUnwrap(session.viewer)
        let catalog = MacSettingsCatalog(session: session)
        let index = SettingsSearchIndex(entries: catalog.entries, locale: .init(identifier: "en"))
        for (query, id) in [("home fps", "mac-home-performance-overlay"),
                            ("video bitrate", "mac-playback-diagnostics-overlay")] {
            XCTAssertEqual(index.results(for: query).first?.id, id)
            XCTAssertEqual(catalog.pages[id], .support)
        }

        let controls = NSHostingView(rootView: VStack(alignment: .leading, spacing: 12) {
            MacDiagnosticControls()
        }.toggleStyle(MacSettingsSwitchStyle()).frame(width: 420, alignment: .leading).environment(session))
        let settings = offscreenWindow(size: controls.fittingSize)
        settings.contentView = controls
        settings.orderBack(nil)
        defer { settings.close() }
        let home = NSHostingView(rootView: Color.white.overlay {
            MacHomeDiagnostics()
        }.environment(session).environment(\.scenePhase, .active))
        let window = offscreenWindow(size: .init(width: 480, height: 320))
        window.contentView = home
        window.orderBack(nil)
        defer { window.close() }

        func probe(_ view: NSView) -> MacHomeDisplayLink.Probe? {
            if let match = view as? MacHomeDisplayLink.Probe { return match }
            return view.subviews.lazy.compactMap { probe($0) }.first
        }
        await Task.yield()
        controls.layoutSubtreeIfNeeded()
        home.layoutSubtreeIfNeeded()
        XCTAssertNil(probe(home))
        XCTAssertEqual(original.diagnostics.settings, .default)
        try click(settings, at: CGPoint(x: 20, y: settings.frame.height * 0.25))
        try await wait("Home switch did not update its viewer") { original.diagnostics.settings.homePerformanceOverlayEnabled }
        try await wait("Home switch did not attach the display link") {
            home.layoutSubtreeIfNeeded()
            return probe(home)?.link != nil
        }
        let active = try XCTUnwrap(probe(home))
        XCTAssertFalse(original.diagnostics.settings.isEnabled)
        session.busy = true
        try await wait("Obscured Home retained its display link") { home.layoutSubtreeIfNeeded(); return active.link == nil }
        session.busy = false
        try await wait("Uncovered Home did not resume") { home.layoutSubtreeIfNeeded(); return probe(home)?.link != nil }
        let resumed = try XCTUnwrap(probe(home))
        session.addProfile(named: "Guest")
        let guest = try XCTUnwrap(session.viewer)
        XCTAssertNotEqual(original.profileID, guest.profileID)
        try await wait("Viewer switch did not stop the link") { home.layoutSubtreeIfNeeded(); return resumed.link == nil }
        XCTAssertEqual(guest.diagnostics.settings, .default)
        controls.layoutSubtreeIfNeeded()
        try click(settings, at: CGPoint(x: 20, y: settings.frame.height * 0.75))
        try await wait("Playback switch did not update the guest") { guest.diagnostics.settings.isEnabled }
        XCTAssertNil(probe(home))
        XCTAssertEqual(DiagnosticsSettingsStore(defaults: original.defaults).load(), .init(homePerformanceOverlayEnabled: true))
        XCTAssertEqual(DiagnosticsSettingsStore(defaults: guest.defaults, namespace: guest.profileID).load(),
                       .init(isEnabled: true))
        session.select(profile: original.profileID)
        try await wait("Restored viewer lost the Home preference") { home.layoutSubtreeIfNeeded(); return probe(home)?.link != nil }
        let restored = try XCTUnwrap(probe(home))
        session.viewer?.diagnostics.settings.homePerformanceOverlayEnabled = false
        try await wait("Disabled Home retained its display link") { home.layoutSubtreeIfNeeded(); return restored.link == nil }
    }

    func testHomeRatesUseTheDisplayBudgetAndResetEachPublicationWindow() throws {
        var pacing = MacHomePacing()
        for tick in 0..<119 {
            XCTAssertNil(pacing.record(timestamp: Double(tick) / 120, target: Double(tick + 1) / 120))
        }
        let sample = try XCTUnwrap(pacing.record(timestamp: 1, target: 1 + 1.0 / 60))
        XCTAssertEqual(sample.fps, 119, accuracy: 0.01)
        XCTAssertEqual(sample.lateCallbacks, 1)
        XCTAssertEqual(sample.worstMilliseconds, 1000.0 / 60, accuracy: 0.01)
        for tick in 61..<120 {
            XCTAssertNil(pacing.record(timestamp: Double(tick) / 60, target: Double(tick + 1) / 60))
        }
        let next = try XCTUnwrap(pacing.record(timestamp: 2, target: 2 + 1.0 / 60))
        XCTAssertEqual(next.fps, 60, accuracy: 0.01)
        XCTAssertEqual(next.lateCallbacks, 0)
    }

    func testPlaybackHUDRendersOnlyOverActiveVideoWithoutInterceptingClicks() async throws {
        let session = try makeSession()
        let model = try XCTUnwrap(session.viewer?.diagnostics)
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        session.open(url)
        defer { session.closePlayer() }
        let player = try XCTUnwrap(session.player)
        var presses = 0
        func surface(_ phase: ScenePhase) -> some View {
            Button { presses += 1 } label: { Color.white.contentShape(.rect) }
                .buttonStyle(.plain)
                .overlay(alignment: .topLeading) { MacPlaybackDiagnostics(player: player) }
                .environment(session)
                .environment(\.scenePhase, phase)
        }
        let host = NSHostingView(rootView: surface(.active))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func hasPanel() throws -> Bool {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let rect = host.convert(CGRect(x: 19, y: 390, width: 3, height: 3), from: nil)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
            host.cacheDisplay(in: rect, to: bitmap)
            let color = try XCTUnwrap(bitmap.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB))
            return color.redComponent < 0.5
        }
        await Task.yield()
        XCTAssertFalse(try hasPanel())
        model.settings.isEnabled = true
        try await wait("Playback diagnostics did not render", until: hasPanel)
        try click(window, at: CGPoint(x: 24, y: 390))
        try await wait("The overlay intercepted the player click") { presses == 1 }
        player.panel = .title
        try await wait("The HUD covered the title drawer") { try !hasPanel() }
        player.panel = nil
        try await wait("Closing the drawer did not restore the HUD", until: hasPanel)
        host.rootView = surface(.inactive)
        try await wait("Inactive scene retained its HUD") { try !hasPanel() }
        host.rootView = surface(.active)
        try await wait("Active scene lost its HUD", until: hasPanel)
        model.settings.isEnabled = false
        try await wait("Disabled HUD remained visible") { try !hasPanel() }
    }

    func testTelemetryFollowsThePlayingRenditionWithoutCopyingSensitiveSourceFields() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let request = PlaybackRequest(item: .init(id: "secret", title: "private", kind: .movie),
                                      streamURL: url, isTranscoding: true,
                                      sourceMetadata: .init(video: .init(codec: "private", width: 1, height: 1)),
                                      sourceProvider: .plex, serverName: "private", sourceFileName: "private")
        let player = try MacPlayer(url: url, title: "private", request: .video(request))
        player.volume = 0
        var diagnostics: PlaybackDiagnostics?
        let subscription = player.diagnosticSnapshots.sink { diagnostics = $0 }
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        window.contentView = NSHostingView(rootView: MacPlayerView(player: player, close: {}))
        window.orderBack(nil)
        defer { subscription.cancel(); player.stop(); window.close() }
        try await wait("Engine telemetry never reached the overlay") {
            (diagnostics?.positionSeconds ?? 0) > 0 && diagnostics?.resolution != nil
        }
        let sample = try XCTUnwrap(diagnostics)
        XCTAssertEqual(sample.mode, .transcode)
        XCTAssertEqual(sample.sourceProvider, .plex)
        XCTAssertEqual(sample.resolution?.width, Int(player.engine.sourceVideoWidth))
        XCTAssertGreaterThan(try XCTUnwrap(sample.resolution?.width), 1)
        XCTAssertNil(sample.serverName)
        XCTAssertNil(sample.sourceFileName)
        XCTAssertNil(sample.originalSource)
        XCTAssertNil(sample.streamTransport)
        XCTAssertFalse(sample.videoLineText.localizedCaseInsensitiveContains("private"))
        try await wait("Position did not advance with the engine's telemetry") {
            (diagnostics?.positionSeconds ?? 0) > (sample.positionSeconds ?? 0)
        }
    }
}
