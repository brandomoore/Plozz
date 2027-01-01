import CoreModels
import CoreUI
@testable import FeaturePlayback
import SwiftUI
import Synchronization
import UIKit
import XCTest

@MainActor
final class PlayerControlsRevealRenderingHostedTests: XCTestCase {
    private func foregroundScene() async throws -> UIWindowScene {
        let deadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        return try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
    }

    func testCardStageMountsOnFirstOpenAndRetainsContentWhileParked() async throws {
        let scene = try await foregroundScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let probe = InfoCardMountProbe()
        window.rootViewController = UIHostingController(rootView: InfoCardMountHost(probe: probe))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(probe.mounts, 0)
        for _ in 0..<2 {
            probe.presented = true
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(probe.mounts, 1)
            probe.presented = false
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(probe.mounts, 1)
            XCTAssertEqual(probe.unmounts, 0)
        }
    }

    func testFirstInfoRevealKeepsArtworkBelowTheMovingTab() async throws {
        let scene = try await foregroundScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.backgroundColor = .black
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }

        for session in 0..<2 {
            let model = PlayerControlsModel()
            model.title = "Info reveal"
            model.duration = 7_200
            model.infoCard.headline = "Info reveal"
            let input = playerInput(model)
            window.rootViewController = input
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(350))

            do {
                input.perform(NSSelectorFromString("handleDown"))
                var samples: [(tabTop: Int, tabBottom: Int, artworkTop: Int)] = []
                var images: [UIImage] = []
                for _ in 0..<12 {
                    try await Task.sleep(for: .milliseconds(20))
                    let image = try presentationFrame(window)
                    if let geometry = try infoGeometry(image) {
                        samples.append(geometry)
                        images.append(image)
                    }
                }
                let settled = try XCTUnwrap(samples.last, "The real Info card and native tab must render.")
                let moving = samples.filter { $0.tabTop > settled.tabTop + 8 }
                print("PLAYER_INFO_MOTION session=\(session) samples=\(samples.count) moving=\(moving.count) minGap=\(samples.map { $0.artworkTop - $0.tabBottom }.min() ?? -1) first=\(String(describing: samples.first)) last=\(settled)")
                XCTAssertFalse(moving.isEmpty, "The assertion must observe in-flight frames, not only the endpoint.")
                for (index, sample) in samples.enumerated() where sample.artworkTop < sample.tabBottom {
                    let attachment = XCTAttachment(image: images[index])
                    attachment.name = "Info overlap session \(session) sample \(index)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                    XCTFail("Info artwork y=\(sample.artworkTop) overtook its moving tab bottom y=\(sample.tabBottom).")
                }
            }
        }
    }

    func testLegacyTransportMatchesRestingTabsToTimeline() async throws {
        try await checkTransport(tier: .legacy, reduceTransparency: false)
    }

    func testGlassOffTransportMatchesRestingTabsToTimeline() async throws {
        try await checkTransport(tier: .standard, reduceTransparency: true)
    }

    private func checkTransport(tier: HardwarePerformanceTier, reduceTransparency: Bool) async throws {
        let scene = try await foregroundScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.backgroundColor = .black
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let model = PlayerControlsModel()
        model.title = "Northern Lights"
        model.duration = 7_200
        model.currentSeconds = 1_800
        model.infoCard.headline = model.title
        model.infoCard.overview = "A winter journey north of the Arctic Circle."
        model.infoCard.cast = [.init(id: "cast", name: "Alex")]
        model.audioOptions = [.init(id: 0, title: Text("English"), isSelected: true)]
        model.subtitleOptions = [.init(id: 1, title: Text("English"), isSelected: true)]
        model.engineCapabilities = [.playbackSpeed]
        let input = playerInput(model, tier: tier, reduceTransparency: reduceTransparency)
        window.rootViewController = input
        window.makeKeyAndVisible()
        model.controlsVisible = true
        try await Task.sleep(for: .milliseconds(500))
        let tab = try XCTUnwrap(model.subtitleLayout.frame(for: .tab("info")))
        let timeline = try XCTUnwrap(model.subtitleLayout.frame(for: .timeline))
        let image = render(window)
        let attachment = XCTAttachment(image: image)
        attachment.name = reduceTransparency ? "TV transport without glass" : "Legacy TV transport"
        attachment.lifetime = .keepAlways
        add(attachment)
        let cg = try XCTUnwrap(image.cgImage)
        func sample(_ x: CGFloat, _ y: CGFloat) throws -> Int {
            let crop = try XCTUnwrap(cg.cropping(to: CGRect(x: x, y: y, width: 4, height: 4)))
            return try brightness(crop) / (192 * 108 * 3)
        }
        let fill = try sample(tab.minX + 12, tab.midY)
        XCTAssertGreaterThan(fill, 30)
        let icons = try XCTUnwrap(model.subtitleLayout.frame(for: .trackControls))
        XCTAssertEqual(fill, try sample(timeline.maxX - 100, timeline.minY + 22), accuracy: 4)
        XCTAssertEqual(fill, try sample(icons.maxX - 32, icons.minY + 8), accuracy: 4)
    }

    private func playerInput(
        _ model: PlayerControlsModel, tier: HardwarePerformanceTier = .standard, reduceTransparency: Bool = false
    ) -> PlayerInputViewController {
        let input = PlayerInputViewController(engine: DiscHandoffEngine(), model: model, actions: .init())
        input.loadViewIfNeeded()
        input.attachVideoSurface()
        input.attachControls(themePalette: ThemePaletteBox(
            makeControls: { model, actions, exit in
                AnyView(PlayerControls(model: model, palette: .dark, actions: actions, onExitToSurface: exit)
                    .environment(\.scenePhase, .active)
                    .environment(\.locale, Locale(identifier: "en_US")))
            },
            makeSkipButton: { _, _, _, _ in AnyView(EmptyView()) },
            makeUpNextCard: { _, _, _, _ in AnyView(EmptyView()) }
        ), hardwareTier: tier, reduceTransparency: reduceTransparency)
        return input
    }

    func testJumpFadesOnlyTheTimelineInAndOut() async throws {
        let scene = try await foregroundScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.backgroundColor = .black
        let model = PlayerControlsModel()
        model.title = "Visible only with full controls"
        model.duration = 7_200
        model.currentSeconds = 1_800
        let input = playerInput(model)
        window.rootViewController = input
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }

        model.controlsVisible = true
        try await Task.sleep(for: .milliseconds(500))
        let timeline = try XCTUnwrap(model.subtitleLayout.frame(for: .timeline))
        let track = CGRect(x: timeline.midX - 100, y: timeline.minY + 12, width: 200, height: 20)
        let above = CGRect(x: 0, y: 0, width: window.bounds.width, height: timeline.minY - 8)
        let below = CGRect(x: 0, y: timeline.maxY + 8, width: window.bounds.width,
                           height: window.bounds.maxY - timeline.maxY - 8)
        // Keep only the downsampled regions. Summing three RGB buffers on the
        // main thread between captures can miss the short exit spring entirely.
        typealias Regions = (track: [UInt8], above: [UInt8], below: [UInt8])
        let scale: CGFloat = 0.25
        func capture() throws -> Regions {
            let image = try XCTUnwrap(presentationFrame(window, scale: scale).cgImage)
            func pixels(_ rect: CGRect) throws -> [UInt8] {
                try brightnessPixels(XCTUnwrap(image.cropping(to: rect.applying(.init(scaleX: scale, y: scale)))))
            }
            return try (pixels(track), pixels(above), pixels(below))
        }
        func measure(_ regions: Regions) -> (track: Int, chrome: Int) {
            (brightness(regions.track), brightness(regions.above) + brightness(regions.below))
        }
        let full = try measure(capture())
        model.controlsVisible = false
        try await Task.sleep(for: .milliseconds(450))
        let hidden = try measure(capture())
        XCTAssertGreaterThan(full.chrome, hidden.chrome)
        XCTAssertGreaterThan(full.track, hidden.track)
        input.handleRight()
        XCTAssertTrue(model.showsJumpTimeline)
        let end = ContinuousClock.now + .seconds(1)
        var samples: [(entering: Bool, regions: Regions)] = []
        repeat {
            try await Task.sleep(for: .milliseconds(12))
            samples.append((model.skipGesture.hintVisible, try capture()))
        } while ContinuousClock.now < end
        let final = try measure(capture())
        var partialOnEntry = false, partialOnExit = false
        var peakChrome = (entry: 0, exit: 0)
        for (entering, regions) in samples {
            let frame = measure(regions)
            let partial = frame.track > hidden.track + (full.track - hidden.track) / 20
                && frame.track < full.track - (full.track - hidden.track) / 20
            if entering {
                partialOnEntry = partialOnEntry || partial
                peakChrome.entry = max(peakChrome.entry, frame.chrome)
            } else {
                partialOnExit = partialOnExit || partial
                peakChrome.exit = max(peakChrome.exit, frame.chrome)
            }
        }
        XCTAssertTrue(partialOnEntry, "Must sample the timeline fading in.")
        XCTAssertTrue(partialOnExit, "Must sample the timeline fading out.")
        XCTAssertEqual(peakChrome.entry, hidden.chrome, "Full controls flashed on entry.")
        XCTAssertEqual(peakChrome.exit, hidden.chrome, "Full controls flashed on exit.")
        XCTAssertEqual(final.track, hidden.track)
    }

    private func infoGeometry(_ image: UIImage) throws -> (tabTop: Int, tabBottom: Int, artworkTop: Int)? {
        let source = try XCTUnwrap(image.cgImage)
        func band(x: Int, width: Int) throws -> [UInt8] {
            let crop = try XCTUnwrap(source.cropping(to: CGRect(x: x, y: 400, width: width, height: 680)))
            var pixels = [UInt8](repeating: 0, count: 680)
            try pixels.withUnsafeMutableBytes {
                let context = try XCTUnwrap(CGContext(
                    data: $0.baseAddress, width: 1, height: 680,
                    bitsPerComponent: 8, bytesPerRow: 1,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
                ))
                context.interpolationQuality = .high
                context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 680))
            }
            return pixels
        }
        func longestBand(_ pixels: [UInt8], threshold: UInt8, minimum: Int) -> Range<Int>? {
            var best = 0..<0
            var start = 0
            for end in 0...pixels.count {
                if end < pixels.count, pixels[end] > threshold { continue }
                if end - start > best.count { best = start..<end }
                start = end + 1
            }
            return best.count >= minimum ? best : nil
        }
        guard let tab = longestBand(try band(x: 75, width: 70), threshold: 85, minimum: 25),
              let artwork = longestBand(try band(x: 310, width: 90), threshold: 16, minimum: 140)
        else { return nil }
        return (tab.lowerBound + 400, tab.upperBound + 399, artwork.lowerBound + 400)
    }

    func testControlsFadeWhileSystemPreferencesAreStillBlocked() async throws {
        let gate = DispatchSemaphore(value: 0)
        let reads = Mutex((started: 0, completed: 0))
        let audio = SystemPlaybackAudio(backend: SystemPlaybackAudioPreferences(readState: {
            let count = reads.withLock {
                $0.started += 1
                return $0.started
            }
            if count > 1 { _ = gate.wait(timeout: .now() + 3) }
            reads.withLock { $0.completed += 1 }
            return .init(values: [.reduceLoudSounds: false])
        }))
        defer { gate.signal() }
        await audio.refresh().value
        let model = PlayerControlsModel(systemAudio: audio)
        model.title = "Smooth controls reveal"
        model.duration = 7_200
        model.currentSeconds = 1_800
        model.engineCapabilities = [.playbackSpeed]
        let scene = try await foregroundScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView:
            PlayerControls(model: model, palette: .dark, actions: .init(), onExitToSurface: {})
                .environment(\.scenePhase, .active)
                .environment(\.locale, Locale(identifier: "en_US"))
                .background(.black)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await Task.sleep(for: .milliseconds(500))
        let hidden = try brightness(of: window, name: "Hidden controls")
        model.controlsVisible = true
        try await Task.sleep(for: .milliseconds(70))
        let early = try brightness(of: window, name: "Early reveal")
        try await Task.sleep(for: .milliseconds(80))
        let middle = try brightness(of: window, name: "Mid reveal")
        try await Task.sleep(for: .milliseconds(200))
        let visible = try brightness(of: window, name: "Visible controls")
        XCTAssertEqual(reads.withLock { $0.started }, 2)
        XCTAssertEqual(reads.withLock { $0.completed }, 1, "The controls must finish fading before preferences return.")
        XCTAssertGreaterThan(early, hidden)
        XCTAssertGreaterThan(middle, early)
        XCTAssertGreaterThan(visible, early, "The reveal must render intermediate opacity, not snap to its final state.")
        XCTAssertGreaterThanOrEqual(visible, middle, "Capturing the middle frame may finish after the fade.")
        gate.signal()
        await audio.refresh().value
    }

    private func presentationFrame(_ window: UIWindow, scale: CGFloat = 1) throws -> UIImage {
        let layer = try XCTUnwrap(window.layer.presentation())
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image {
            layer.render(in: $0.cgContext)
        }
    }

    private func render(_ window: UIWindow) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return render(window, renderer: UIGraphicsImageRenderer(bounds: window.bounds, format: format))
    }

    private func render(_ window: UIWindow, renderer: UIGraphicsImageRenderer) -> UIImage {
        renderer.image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: false))
        }
    }

    private func brightness(of window: UIWindow, name: String) throws -> Int {
        let image = try presentationFrame(window)
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        return try brightness(XCTUnwrap(image.cgImage))
    }

    private func brightness(_ image: CGImage) throws -> Int {
        try brightness(brightnessPixels(image))
    }

    private func brightnessPixels(_ image: CGImage) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: 192 * 108 * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let bitmap = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: 192, height: 108, bitsPerComponent: 8, bytesPerRow: 192 * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: 192, height: 108))
        }
        return pixels
    }

    private func brightness(_ pixels: [UInt8]) -> Int {
        return stride(from: 0, to: pixels.count, by: 4).reduce(0) {
            $0 + Int(pixels[$1]) + Int(pixels[$1 + 1]) + Int(pixels[$1 + 2])
        }
    }
}

@MainActor
private final class InfoCardMountProbe: ObservableObject {
    @Published var presented = false
    var mounts = 0
    var unmounts = 0
}

private struct InfoCardMountHost: View {
    @ObservedObject var probe: InfoCardMountProbe

    var body: some View {
        PlayerControlsCardStage(isPresented: probe.presented) {
            Text(verbatim: "Retained Info content")
                .onAppear { probe.mounts += 1 }
                .onDisappear { probe.unmounts += 1 }
        }
    }
}
