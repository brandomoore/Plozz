import CoreModels
import CoreUI
import EnginePlozzigen
import SwiftUI
import UIKit
import XCTest
@testable import FeaturePlayback

@MainActor
final class LiveHLSDesignHostedTests: XCTestCase {
    func testRemoteLiftPreviewsAndSelectSeeksOnceWhilePlayingOrPaused() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let input = LiveChannelInput.stream(url: try XCTUnwrap(URL(string: "https://fixture.invalid/live.m3u8")), httpHeaders: [:])
        let tracks = LiveChannelPlayerModel(engine: try PlozzigenVideoEngine(), input: input, isAudible: false)
        defer { tracks.stop(); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        func observer(in view: UIView) -> LiveChannelTimelineScrubPan.ObserverView? {
            if let pan = view as? LiveChannelTimelineScrubPan.ObserverView, pan.isEnabled { return pan }
            return view.subviews.lazy.compactMap { observer(in: $0) }.first
        }
        let cases: [(LiveChannelPlaybackPhase, TimeInterval, TimeInterval)] = [
            (.playing, 10, 0), (.playing, 3600, 1200), (.paused, 10, 0), (.paused, 3600, 1200)
        ]
        for (index, (phase, history, behind)) in cases.enumerated() {
            var targets: [Double] = []
            var select: (() -> Void)?
            defer { select = nil }
            host.rootView = AnyView(LiveHLSDesignFixture(input: input, tracks: tracks, showsDiagnostics: false,
                phase: phase, history: history, behind: behind, onSeek: { targets.append($0) },
                onTimelineSelectReady: { select = $0 }).id(index))
            window.layoutIfNeeded()
            let deadline = ContinuousClock.now + .seconds(3)
            while (select == nil || observer(in: host.view) == nil), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            let remote = try XCTUnwrap(observer(in: host.view))
            let confirm = try XCTUnwrap(select)
            func swipe(_ speed: Double, release: Bool) {
                let distance = 150.0
                remote.began?()
                remote.changed?(CGPoint(x: -distance, y: 0), speed, distance / speed)
                remote.ended?(release)
            }
            swipe(100, release: false)
            XCTAssertTrue(targets.isEmpty)
            swipe(100, release: true)
            XCTAssertTrue(targets.isEmpty, "Lifting previews the position until Select.")
            confirm()
            XCTAssertEqual(targets.count, 1)
            let movement = try XCTUnwrap(targets.first) - behind
            XCTAssertGreaterThan(movement, 0)
            if history == 10 {
                XCTAssertLessThan(movement, 0.5, "A modest swipe should allow fine adjustment in a short buffer.")
            }
            swipe(1500, release: true)
            swipe(1500, release: true)
            XCTAssertEqual(targets.count, 1, "Consecutive flicks do not issue intermediate decoder seeks.")
            confirm()
            XCTAssertEqual(targets.count, 2)
            XCTAssertGreaterThan(try XCTUnwrap(targets.last), behind + movement)
            swipe(100, release: true)
            remote.began?()
            remote.changed?(CGPoint(x: 20, y: 0), 100, 0.2)
            remote.ended?(true)
            confirm()
            XCTAssertEqual(targets.count, 3)
            XCTAssertEqual(try XCTUnwrap(targets.last), behind + movement, accuracy: 0.01, "A brush of the remote leaves the held position alone.")
        }
    }

    func testLiveRewindStepDrawsIntermediatePlayheadPositions() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        func timeline(behind: Double, history: Double, preview: Double? = nil) -> some View {
            LiveChannelTimeline(
                program: nil, earlierPrograms: [], seekWindowSeconds: history,
                behindLiveSeconds: behind, isAtLiveEdge: behind == 0, isPaused: false,
                holdsFocusedShape: true, followsRemotePan: preview != nil, scrubBehind: .constant(preview)
            )
            .frame(width: 400, height: 82)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.black)
        }
        let host = UIHostingController(rootView: timeline(behind: 0, history: 10))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let strip = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 1), format: format)
        func playheadX() throws -> Int {
            let image = strip.image { context in
                context.cgContext.translateBy(x: 0, y: -9)
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            }
            let pixels = try XCTUnwrap(image.cgImage)
            var gray = [UInt8](repeating: 0, count: 400)
            try gray.withUnsafeMutableBytes { bytes in
                let bitmap = try XCTUnwrap(CGContext(
                    data: bytes.baseAddress, width: 400, height: 1, bitsPerComponent: 8, bytesPerRow: 400,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0
                ))
                bitmap.draw(pixels, in: CGRect(x: 0, y: 0, width: 400, height: 1))
            }
            return try XCTUnwrap(gray.firstIndex { $0 > 200 })
        }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertGreaterThan(try playheadX(), 390)
        // With no programme, the entire rewind window spans the rail. Sample the
        // leading edge of the eight-point knob at each step of a remote preview.
        func preview(_ steps: [(Double, Int)], behind: Double, history: Double) async throws -> [Int] {
            var positions: [Int] = []
            let deadline = ContinuousClock.now + .seconds(2)
            for (seconds, target) in steps {
                host.rootView = timeline(behind: behind, history: history, preview: seconds)
                var position: Int
                repeat {
                    try await Task.sleep(for: .milliseconds(10))
                    position = try playheadX()
                } while abs(position - target) > 3 && ContinuousClock.now < deadline
                XCTAssertEqual(position, target, accuracy: 3)
                positions.append(position)
            }
            return positions
        }
        _ = try await preview([(5, 196), (10, 0)], behind: 0, history: 10)
        let backward = try await preview([(30, 356), (90, 276), (150, 196)], behind: 0, history: 300)
        XCTAssertGreaterThan(Set(backward.filter { (205...369).contains($0) }).count, 1, "\(backward)")
        let forward = try await preview([(120, 236), (90, 276), (30, 356)], behind: 150, history: 300)
        XCTAssertGreaterThan(Set(forward.filter { (205...320).contains($0) }).count, 1, "\(forward)")
        _ = try await preview([(135, 216)], behind: 30, history: 300)
        host.rootView = timeline(behind: 135, history: 300)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(try playheadX(), 216, accuracy: 3, "Confirming the preview must not move the playhead.")
    }

    func testLivePlaybackButtonMatchesOnDemandWithMenuOpen() async throws {
        try await comparePlaybackButtons(menuOpen: true)
    }

    func testLivePlaybackButtonMatchesOnDemandWhenFocused() async throws {
        try await comparePlaybackButtons(menuOpen: false)
    }

    private func comparePlaybackButtons(menuOpen: Bool) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.makeKeyAndVisible()
        let input = LiveChannelInput.stream(url: try XCTUnwrap(URL(string: "https://fixture.invalid/live.m3u8")), httpHeaders: [:])
        let tracks = LiveChannelPlayerModel(engine: try PlozzigenVideoEngine(), input: input)
        defer {
            PlayerScreenshotHook.pendingPanel = nil
            LiveChannelScreenshotHook.pendingSurface = nil
            tracks.stop()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }

        for backdrop in [Color.black, .white] {
            let audio = SystemPlaybackAudio(backend: SystemPlaybackAudioPreferences(readState: { .init(values: [:]) }))
            let model = PlayerControlsModel(systemAudio: audio)
            model.controlsVisible = true
            model.duration = 3600
            model.currentSeconds = 600
            model.engineCapabilities = [.videoZoom]
            PlayerScreenshotHook.pendingPanel = menuOpen ? .playback : nil
            host.rootView = AnyView(
                PlayerControls(model: model, palette: .dark, actions: .init(), onExitToSurface: {})
                    .environment(\.plozzReducePanelGlass, false)
                    .environment(\.colorScheme, .dark)
                    .environment(\.locale, Locale(identifier: "en_US"))
                    .background(backdrop)
            )
            try await Task.sleep(for: .milliseconds(1800))
            let referenceFrame = try XCTUnwrap(model.subtitleLayout.frame(for: .trackControls))
            XCTAssertEqual(model.trackControlCategories, [.playback])
            try assertFocus(window, controls: referenceFrame, menuOpen: menuOpen)
            let reference = try buttonSnapshot(window, frame: referenceFrame, name: "vod-menu-\(menuOpen)-\(backdrop)")

            LiveChannelScreenshotHook.pendingSurface = menuOpen ? .playback : nil
            host.rootView = AnyView(
                LiveHLSDesignFixture(
                    input: input, tracks: tracks, showsDiagnostics: false,
                    canGoLive: false, backdrop: backdrop, initialFocus: .playback
                )
                    .tint(ThemePalette.dark.accent)
                    .environment(\.playerCardMetrics, .tv)
                    .environment(\.plozzReducePanelGlass, false)
                    .environment(\.themePalette, .dark)
                    .environment(\.colorScheme, .dark)
                    .environment(\.locale, Locale(identifier: "en_US"))
            )
            try await Task.sleep(for: .milliseconds(1800))
            let row = try XCTUnwrap(tracks.subtitles.controlsLayout.frame(for: .trackControls))
            let liveFrame = CGRect(x: row.maxX - referenceFrame.width, y: row.minY,
                                   width: referenceFrame.width, height: row.height)
            try assertFocus(window, controls: liveFrame, menuOpen: menuOpen)
            let live = try buttonSnapshot(window, frame: liveFrame, name: "live-menu-\(menuOpen)-\(backdrop)")
            XCTAssertEqual(live.darkPixels, reference.darkPixels, accuracy: 100,
                           "The selected Live TV glyph must retain the same contrast as on-demand playback.")
            XCTAssertEqual(live.meanLuminance, reference.meanLuminance, accuracy: 0.08,
                           "The Live TV guide's accent must not recolor native playback buttons.")
        }
    }

    private func assertFocus(_ window: UIWindow, controls: CGRect, menuOpen: Bool) throws {
        let item = try XCTUnwrap(UIFocusSystem.focusSystem(for: window)?.focusedItem)
        var environment: (any UIFocusEnvironment)? = item
        var focusFrame: CGRect?
        while let current = environment {
            if let container = current.focusItemContainer {
                focusFrame = container.coordinateSpace.convert(item.frame, to: window)
                break
            }
            environment = current.parentFocusEnvironment
        }
        let frame = try XCTUnwrap(focusFrame)
        if menuOpen {
            XCTAssertLessThan(frame.maxY, controls.minY, "Native focus must enter the menu above the buttons.")
        } else {
            XCTAssertTrue(controls.contains(CGPoint(x: frame.midX, y: frame.midY)),
                          "Compare the same native focus highlight on both playback buttons.")
        }
    }

    private func buttonSnapshot(
        _ window: UIWindow, frame: CGRect, name: String
    ) throws -> (darkPixels: Double, meanLuminance: Double) {
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let crop = try XCTUnwrap(image.cgImage?.cropping(to: CGRect(
            x: frame.midX - 24, y: frame.midY - 18, width: 48, height: 36
        ).integral))
        var bytes = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: crop.width, height: crop.height,
                bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        }
        let luminance = stride(from: 0, to: bytes.count, by: 4).map {
            (Double(bytes[$0]) * 0.2126 + Double(bytes[$0 + 1]) * 0.7152 + Double(bytes[$0 + 2]) * 0.0722) / 255
        }
        return (
            Double(luminance.filter { $0 < 0.25 }.count),
            luminance.reduce(0, +) / Double(luminance.count)
        )
    }

    func testLiveWindowAndDiagnosticsRemainVisible() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.makeKeyAndVisible()
        let input = LiveChannelInput.stream(url: try XCTUnwrap(URL(string: "https://fixture.invalid/live.m3u8")), httpHeaders: [:])
        let tracks = LiveChannelPlayerModel(engine: try PlozzigenVideoEngine(), input: input)
        defer {
            tracks.stop()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for showsDiagnostics in [false, true] {
            host.rootView = AnyView(
                LiveHLSDesignFixture(input: input, tracks: tracks, showsDiagnostics: showsDiagnostics)
                    .environment(\.playerCardMetrics, .tv)
                    .environment(\.themePalette, .dark)
                    .environment(\.colorScheme, .dark)
                    .environment(\.locale, Locale(identifier: "en_US"))
                    .transaction { $0.disablesAnimations = true }
            )
            window.layoutIfNeeded()
            window.setNeedsFocusUpdate()
            window.updateFocusIfNeeded()
            let deadline = ContinuousClock.now + .seconds(3)
            while UIFocusSystem.focusSystem(for: window)?.focusedItem == nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertNotNil(UIFocusSystem.focusSystem(for: window)?.focusedItem)
            host.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = showsDiagnostics ? "live-hls-playback-info" : "live-hls-rewind-timeline"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}

private struct LiveHLSDesignFixture: View {
    let input: LiveChannelInput
    let tracks: LiveChannelPlayerModel
    let showsDiagnostics: Bool
    var canGoLive = true
    var backdrop = Color(white: 0.08)
    var initialFocus: LiveChannelControl = .timeline
    var phase = LiveChannelPlaybackPhase.playing
    var history: TimeInterval = 3600
    var behind: TimeInterval = 1200
    var onSeek: (TimeInterval) -> Void = { _ in }
    var onTimelineSelectReady: ((@escaping () -> Void) -> Void)?
    private let now = Date()
    @FocusState private var focus: LiveChannelControl?

    var body: some View {
        ZStack(alignment: .topLeading) {
            backdrop
            LiveChannelOverlay(
                title: "Sample Channel", logoURL: nil, plozzChannelID: nil, channelID: "sample",
                input: input,
                program: .init(title: "Evening News", start: now.addingTimeInterval(-900), end: now.addingTimeInterval(900)),
                earlierPrograms: [
                    .init(title: "World Report", start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(-1800)),
                    .init(title: "Weather", start: now.addingTimeInterval(-1800), end: now.addingTimeInterval(-900))
                ],
                libraryItem: nil, openLibraryItem: nil, phase: phase,
                isAtLiveEdge: behind == 0, behindLiveSeconds: behind, canPause: true, canGoLive: canGoLive,
                seekWindowSeconds: history,
                onSeekBy: { _ in }, onSeekBehindLive: onSeek,
                focus: $focus, onClose: {}, onPrevious: {}, onPlayPause: {}, onGoLive: {}, onNext: {},
                onMultiview: {}, guideContent: nil, pendingGuideOpen: false, consumeGuideOpen: {},
                onGuideCardChange: { _ in }, loadOnNow: { [] }, onTuneChannel: nil,
                tracks: tracks, diagnosticsEnabled: showsDiagnostics, toggleDiagnostics: {},
                onTracksPresentationChange: { _ in }, onControlActivity: {}, onDismissControls: {},
                onTimelineSelectReady: onTimelineSelectReady
            )
            if showsDiagnostics {
                PlaybackDiagnosticsOverlay(diagnostics: diagnostics)
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
        .onAppear { focus = .timeline }
        .task {
            guard initialFocus != .timeline else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            focus = initialFocus
        }
    }

    private var diagnostics: PlaybackDiagnostics {
        var result = PlaybackDiagnostics()
        result.mode = .directPlay
        result.engineName = "AetherEngine v7.44.0"
        result.sourceProvider = .iptv
        result.serverName = "Sample IPTV"
        result.resolution = .init(width: 1920, height: 1080)
        result.videoCodec = "H.264"
        result.frameRate = 25
        result.audioCodec = "AAC"
        result.audioChannels = 2
        result.liveStream = .init(
            route: "Native HLS (AVPlayer)", playlistType: "LIVE",
            behindLiveSeconds: 1200, windowSeconds: 3600, programDate: now.addingTimeInterval(-1200),
            startupSeconds: 1.2, tuneToFirstFrameSeconds: 1.8,
            variantSwitches: 1, segmentRequests: 42, bytesTransferred: 32_000_000, overdueSegments: 0
        )
        result.liveStream?.variantWidth = 1920
        result.liveStream?.variantHeight = 1080
        result.liveStream?.variantBitrate = 5_000_000
        return result
    }
}
