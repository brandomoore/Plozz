import AVKit
import CoreModels
import EnginePlozzigen
import UIKit
import XCTest
@testable import FeaturePlayback

@MainActor
final class LiveTVHDRHostedTests: XCTestCase {
    func testHDRHLSPlaysAcrossPreviewAndFullscreen() async throws {
        try await verifyHDRHLSPlayback(requiresDisplayMatching: false)
    }

    func testHDRHLSPlaybackReleasesDisplayOnReturnToPreview() async throws {
        try await verifyHDRHLSPlayback(requiresDisplayMatching: true)
    }

    private func verifyHDRHLSPlayback(requiresDisplayMatching: Bool) async throws {
        let directory = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "stream", withExtension: "m3u8", subdirectory: "LiveHDR"
        )).deletingLastPathComponent()
        var files: [String: Data] = [:]
        for name in ["stream.m3u8", "init.mp4", "segment0.m4s"] {
            files["/\(name)"] = try Data(contentsOf: directory.appendingPathComponent(name))
        }
        let responses = files
        let server = try IPTVTestHTTPServer { request in
            let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            guard let data = responses[path] else { return .init(status: 404) }
            return .init(data: data, headers: [
                "Content-Type": path.hasSuffix(".m3u8") ? "application/vnd.apple.mpegurl" : "video/mp4"
            ])
        }
        addTeardownBlock { await server.stop() }
        let url = try await server.start().appendingPathComponent("stream.m3u8")
        // A physical tvOS XCTest host can remain foreground-inactive with a key,
        // visible window. Wait for the rendering surface, not input activation;
        // decoded frames, clock progress and display ownership are checked below.
        try await requireEventually("The test host must connect a foreground window scene") {
            self.foregroundScene != nil
        }
        let scene = try XCTUnwrap(foregroundScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        let previousIdleTimerSetting = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerSetting
        }
        window.makeKeyAndVisible()
        try await requireEventually("The mounted test window must be foreground, key, visible, and laid out") {
            (scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive)
                && window.isKeyWindow
                && !window.isHidden && host.view.window === window
                && host.view.bounds.width > 0 && host.view.bounds.height > 0
        }
        let engine = try PlozzigenVideoEngine()
        let transition = LiveChannelDisplayTransition()
        defer {
            transition.reset()
            engine.stop()
        }
        if requiresDisplayMatching, !window.avDisplayManager.isDisplayCriteriaMatchingEnabled {
            throw XCTSkip("Display restoration requires an Apple TV with Match Content enabled; this destination cannot verify HDR output ownership.")
        }
        let surface = engine.makeVideoOutputView()
        surface.frame = host.view.bounds
        surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.addSubview(surface)
        XCTAssertNil(window.avDisplayManager.preferredDisplayCriteria)
        var failures: [AppError] = []
        engine.onFailure = { failures.append($0) }

        // A real HLS URL and mounted renderer exercise the native route, unlike a metadata-only probe.
        engine.configureLiveOutput(.init(isAudible: false, suppressesDisplayMatching: true))
        await engine.loadLive(url: url, httpHeaders: [:])
        try await requireAdvancingVideo(engine)
        XCTAssertEqual(engine.probedSourceFacts?.range, .hdr10)
        XCTAssertNil(window.avDisplayManager.preferredDisplayCriteria, "The guide preview must not own HDR output.")

        engine.configureLiveOutput(.init(isAudible: false, suppressesDisplayMatching: false))
        try await requireAdvancingVideo(engine)
        if requiresDisplayMatching {
            try await requireEventually("Fullscreen HDR must request display matching") {
                window.avDisplayManager.preferredDisplayCriteria != nil
            }
        }
        XCTAssertEqual(engine.probedSourceFacts?.range, .hdr10)
        XCTAssertTrue(surface.window === window)

        // Disabling the cosmetic fades must not disable restoration of the retained preview's output.
        let settings = PlaybackSettings(fadeOnDynamicRangeChange: false, fadeOnFrameRateChange: false)
        let kind = LiveChannelDisplayTransition.exitKind(range: engine.probedSourceFacts?.range, settings: settings)
        let token = try XCTUnwrap(transition.beginExit(kind: kind))
        var dismissed = false
        await transition.finishExit(
            token, kind: kind, windowVeil: nil,
            restoreOutput: {
                engine.configureLiveOutput(.init(isAudible: false, suppressesDisplayMatching: true))
            },
            dismiss: { dismissed = true })
        XCTAssertTrue(dismissed)
        try await requireEventually("Returning to the guide must release the HDR display request without stopping the app") {
            window.avDisplayManager.preferredDisplayCriteria == nil
        }
        try await requireAdvancingVideo(engine)
        XCTAssertTrue(surface.window === window, "Restoration must keep the retained preview mounted.")
        XCTAssertNil(window.avDisplayManager.preferredDisplayCriteria, "Late engine callbacks must not restore HDR ownership.")
        XCTAssertTrue(failures.isEmpty, "Playback or output-policy changes reported a failure.")
        engine.stop()
        XCTAssertNil(window.avDisplayManager.preferredDisplayCriteria)
    }

    private var foregroundScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first { $0.activationState == .foregroundInactive }
    }

    private var lifecycleDiagnostics: String {
        let scenes = UIApplication.shared.connectedScenes.map { scene in
            let windows = (scene as? UIWindowScene)?.windows.map {
                "key=\($0.isKeyWindow),hidden=\($0.isHidden),bounds=\($0.bounds)"
            }.joined(separator: ";") ?? "none"
            return "state=\(scene.activationState.rawValue),windows=[\(windows)]"
        }.sorted().joined(separator: ";")
        return "appState=\(UIApplication.shared.applicationState.rawValue),scenes=[\(scenes)]"
    }

    private func requireAdvancingVideo(_ engine: PlozzigenVideoEngine) async throws {
        try await requireEventually("HDR HLS must present a decoded video frame") {
            await engine.hasRenderedVideoFrame()
        }
        let initial = engine.currentTime
        try await requireEventually("HDR HLS must advance after its first rendered frame") {
            engine.isPlaybackPositionReady && engine.currentTime >= initial + 0.5
        }
    }

    private func requireEventually(
        _ message: String, file: StaticString = #filePath, line: UInt = #line,
        _ predicate: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        let attachment = XCTAttachment(string: lifecycleDiagnostics)
        attachment.name = "HDR test lifecycle at timeout"
        attachment.lifetime = .keepAlways
        add(attachment)
        _ = try XCTUnwrap(Optional<Bool>.none, "\(message); \(lifecycleDiagnostics)", file: file, line: line)
    }
}
