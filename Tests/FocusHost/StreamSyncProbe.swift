import AVFoundation
import CoreModels
import CoreNetworking
import EnginePlozzigen
@testable import FeaturePlayback
import SwiftUI
import UIKit

struct StreamSyncProbe: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        guard let address = ProcessInfo.processInfo.environment["PLOZZ_SYNC_STREAM"],
              let url = URL(string: address), url.scheme == "http", url.host != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              let engine = try? PlozzigenVideoEngine() else {
            print("SYNC failed configuration")
            return UIViewController()
        }
        engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true))
        let environment = ProcessInfo.processInfo.environment
        let controls = PlayerControlsModel()
        if environment["PLOZZ_SYNC_AUTO_CROP"] == "1" {
            controls.videoZoom.settings = .init(mode: .picture)
        }
        let player = PlayerInputViewController(engine: engine, model: controls, actions: PlayerActions())
        let model = LiveSubtitleModel()
        model.isHDR = environment["PLOZZ_SYNC_HDR"] == "1"
        model.style.followsSystemStyle = environment["PLOZZ_SYNC_SYSTEM_STYLE"] == "1"
        model.beginLiveFeed()
        player.loadViewIfNeeded()
        player.attachVideoSurface()
        player.attachSubtitleOverlay(model)
        engine.onSubtitleCues = { [weak engine] cues in
            guard let engine else { return }
            model.tick(engine: engine)
            model.updateLiveCues(cues)
        }
        guard let overlay = player.children.first(where: { $0 is UIHostingController<LiveSubtitleOverlay> })?.view else {
            print("SYNC failed missing overlay")
            return player
        }
        context.coordinator.task = Task {
            defer {
                engine.onTracksChanged = nil
                engine.onSubtitleCues = nil
                engine.stop()
            }
            let request = PlaybackRequest(item: MediaItem(id: "probe", title: "Probe", kind: .movie), streamURL: url)
            let captureScreens = environment["PLOZZ_SYNC_SCREENS"] == "1"
            let captureFrames = environment["PLOZZ_SYNC_FRAMES"] == "1"
            let activation = ContinuousClock.now + .seconds(10)
            while overlay.window?.windowScene?.activationState != .foregroundActive {
                guard ContinuousClock.now < activation else {
                    print("SYNC failed foreground activation")
                    return
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            let sidecar = environment["PLOZZ_SYNC_SIDECAR"] == "1"
            let off = environment["PLOZZ_SYNC_OFF"] == "1"
            if !off && !sidecar {
                engine.onTracksChanged = { [weak engine] in
                    guard let engine, let track = engine.subtitleTracks.first(where: { !$0.isForced }) else { return }
                    engine.onTracksChanged = nil
                    engine.selectSubtitleTrack(track)
                    print("SYNC selected codec=\(track.codec ?? "unknown")")
                }
            }
            await engine.load(request: request, startPosition: captureFrames || captureScreens ? 0 : 600)
            let deadline = ContinuousClock.now + .seconds(40)
            while !engine.isPlaybackPositionReady || (!sidecar && engine.subtitleTracks.isEmpty) {
                guard ContinuousClock.now < deadline else {
                    print("SYNC failed readiness tracks=\(engine.subtitleTracks.count)")
                    return
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            if off {
                engine.selectSubtitleTrack(nil)
                model.clear()
                print("SYNC selected off")
            } else if sidecar {
                engine.selectSubtitleTrack(nil)
                do {
                    let data = try await SubtitleFileLoader().load(
                        url.deletingPathExtension().appendingPathExtension("srt"),
                        maximumBytes: 4 * 1024 * 1024, allowsCellular: false, allowsConstrained: false
                    )
                    guard let text = SubtitleCueParser.decodeText(data) else {
                        print("SYNC failed sidecar encoding")
                        return
                    }
                    let stream = SubtitleCueParser.parse(text)
                    guard !stream.isEmpty else {
                        print("SYNC failed empty sidecar")
                        return
                    }
                    model.loadPrimary(stream)
                    print("SYNC selected sidecar cues=\(stream.cues.count)")
                } catch {
                    print("SYNC failed sidecar request")
                    return
                }
            } else if engine.onTracksChanged != nil {
                print("SYNC failed no full track")
                return
            }
            if let value = environment["PLOZZ_SYNC_DELAY"] {
                guard let delay = Double(value), (-10...10).contains(delay) else {
                    print("SYNC failed invalid delay")
                    return
                }
                engine.setSubtitleDelay(delay)
                model.offset = delay
                print("SYNC delay=\(delay)")
            }
            if let speed = environment["PLOZZ_SYNC_RATE"] {
                guard let rate = Double(speed), (0.25...engine.maximumPlaybackSpeed).contains(rate) else {
                    print("SYNC failed invalid speed")
                    return
                }
                engine.setPlaybackSpeed(rate)
            }
            engine.play()
            print("SYNC path=\(String(describing: engine.diagnosticRoute))")
            let frames = FrameClock()
            defer { frames.detach() }
            if captureFrames || captureScreens {
                if captureFrames { frames.record(engine: engine, player: player, overlay: overlay, model: model) }
                let deadline = ContinuousClock.now + .seconds(90)
                var announcedPlayback = false
                var samples = 0, paired = 0
                while engine.currentTime < 75 && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(250))
                    guard overlay.window?.windowScene?.activationState == .foregroundActive else {
                        print("SYNC failed background")
                        return
                    }
                    if case .failed = engine.status {
                        print("SYNC failed playback")
                        return
                    }
                    if captureScreens, !announcedPlayback, engine.currentTime > 0.1,
                       await engine.hasRenderedVideoFrame() {
                        player.view.accessibilityIdentifier = "subtitle-probe-playing"
                        player.view.accessibilityValue = engine.diagnosticRoute?.rawValue
                        player.view.isAccessibilityElement = true
                        announcedPlayback = true
                    }
                    if captureScreens, announcedPlayback, engine.currentTime >= 1 {
                        samples += 1
                        if player.isPresentingTimedPicture { paired += 1 }
                        player.view.accessibilityLabel = "paired \(paired)/\(samples)"
                    }
                    if engine.duration > 0, engine.currentTime >= engine.duration - 0.05 { break }
                }
                guard ContinuousClock.now < deadline, !captureFrames || frames.count > 0 else {
                    print("SYNC failed incomplete capture")
                    return
                }
                print("SYNC capture samples=\(frames.count) route=\(String(describing: engine.diagnosticRoute)) "
                      + "drops=\(String(describing: engine.liveTelemetry?.droppedFrameCount))")
                return
            }
            let start = CACurrentMediaTime()
            var sought = false
            var nextReport = 0.0
            var nextFrame = 0.0
            var previous: [Int] = []
            var ink = 0
            var renderedBeforeSeek = false
            var renderedAfterSeek = false
            var sawSubtitle = false
            while CACurrentMediaTime() - start < 65 {
                try await Task.sleep(for: .milliseconds(40))
                guard overlay.window?.windowScene?.activationState == .foregroundActive else {
                    print("SYNC failed background")
                    return
                }
                let elapsed = CACurrentMediaTime() - start
                if !sought && elapsed >= 35 {
                    sought = true
                    print("SYNC seeking")
                    await engine.seek(to: 1200)
                    engine.play()
                    continue
                }
                let ids = model.primary.map(\.id)
                var marker = -1
                var peakAlpha: UInt8 = 0
                guard let pixels = Self.inkCount(overlay, marker: &marker, peakAlpha: &peakAlpha) else {
                    print("SYNC failed overlay sample")
                    return
                }
                if elapsed >= nextFrame {
                    frames.sample(engine.nowPlayingPlayer?.currentItem)
                    nextFrame = elapsed + 0.2
                }
                sawSubtitle = sawSubtitle || pixels > 0
                if ids != previous || pixels != ink || elapsed >= nextReport {
                    let position = engine.subtitlePresentationTime
                    let starts = model.primary.map(\.start)
                    let ends = model.primary.map(\.end)
                    print("SYNC wall=\(elapsed) pts=\(position) ids=\(ids) starts=\(starts) ends=\(ends) pixels=\(pixels) peakAlpha=\(peakAlpha)")
                    previous = ids
                    ink = pixels
                }
                if elapsed >= nextReport {
                    nextReport = elapsed + 1
                    let info = engine.liveTelemetry
                    let rendered = await engine.hasRenderedVideoFrame()
                    if rendered && sought && engine.currentTime > 1201 { renderedAfterSeek = true }
                    if rendered && !sought && engine.currentTime > 601 { renderedBeforeSeek = true }
                    print("SYNC video=\(rendered) route=\(String(describing: engine.diagnosticRoute)) "
                          + "audio=\(String(describing: info?.audioDelivery)) muxMS=\(String(describing: info?.statistics?.muxAVGapMilliseconds)) "
                          + "ahead=\(String(describing: info?.bufferedSecondsAhead)) drops=\(String(describing: info?.droppedFrameCount))")
                }
            }
            guard renderedBeforeSeek, renderedAfterSeek, sawSubtitle else {
                print("SYNC failed before=\(renderedBeforeSeek) after=\(renderedAfterSeek) subtitles=\(sawSubtitle)")
                return
            }
            print("SYNC finished")
        }
        return player
    }

    private static func inkCount(_ view: UIView, marker: inout Int, peakAlpha: inout UInt8) -> Int? {
        guard !view.bounds.isEmpty else { return nil }
        if let output = sampleLayer(in: view.layer) {
            guard let buffer = output.sampleBufferRenderer.displayedPixelBuffer() else { return 0 }
            guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let bytes = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
            let row = CVPixelBufferGetBytesPerRow(buffer)
            var ink = 0
            for y in 0..<135 {
                let start = ((2 * y + 1) * height / 270) * row
                for x in 0..<240 {
                    let i = start + ((2 * x + 1) * width / 480) * 4
                    peakAlpha = max(peakAlpha, bytes[i + 3])
                    if bytes[i + 3] > 32 { ink += 1 }
                    if y == 4, marker == -1, bytes[i + 1] > 160, bytes[i] < 80, bytes[i + 2] < 80 {
                        marker = x
                    }
                }
            }
            return ink
        }
        let width = 240, height = 135
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        return pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Int? in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.scaleBy(x: CGFloat(width) / view.bounds.width, y: CGFloat(height) / view.bounds.height)
            context.translateBy(x: 0, y: view.bounds.height)
            context.scaleBy(x: 1, y: -1)
            (view.layer.presentation() ?? view.layer).render(in: context)
            marker = (0..<width).first {
                let i = (4 * width + $0) * 4
                return bytes[i + 1] > 160 && bytes[i] < 80 && bytes[i + 2] < 80
            } ?? -1
            return stride(from: 3, to: bytes.count, by: 4).count {
                peakAlpha = max(peakAlpha, bytes[$0])
                return bytes[$0] > 32
            }
        }
    }

    private static func sampleLayer(in layer: CALayer) -> AVSampleBufferDisplayLayer? {
        if let output = layer as? AVSampleBufferDisplayLayer { return output }
        for child in layer.sublayers ?? [] {
            if let output = sampleLayer(in: child) { return output }
        }
        return nil
    }

    @MainActor
    private final class FrameClock {
        private weak var item: AVPlayerItem?
        private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        private var link: CADisplayLink?
        private weak var engine: PlozzigenVideoEngine?
        private weak var player: PlayerInputViewController?
        private weak var overlay: UIView?
        private weak var model: LiveSubtitleModel?
        private(set) var count = 0

        func record(engine: PlozzigenVideoEngine, player: PlayerInputViewController, overlay: UIView, model: LiveSubtitleModel) {
            self.engine = engine
            self.player = player
            self.overlay = overlay
            self.model = model
            let link = CADisplayLink(target: self, selector: #selector(refresh(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
            let screen = overlay.window?.windowScene?.screen
            print("SYNC route=\(String(describing: engine.diagnosticRoute)) size=\(overlay.bounds.size) "
                  + "scale=\(overlay.traitCollection.displayScale) native=\(screen?.nativeScale ?? 0) "
                  + "mode=\(screen?.currentMode?.size ?? .zero)")
        }

        @objc private func refresh(_ link: CADisplayLink) {
            guard let engine, let overlay, let model else { return }
            var marker = -1
            var peakAlpha: UInt8 = 0
            guard let pixels = StreamSyncProbe.inkCount(overlay, marker: &marker, peakAlpha: &peakAlpha) else { return }
            let current = engine.nowPlayingPlayer?.currentItem
            let pts = sample(current, hostTime: link.timestamp)
            count += 1
            let cue = model.primary.first
            print("SYNC refresh=\(link.timestamp) frame=\(pts ?? -1) source=\(engine.subtitlePresentationTime) pixels=\(pixels) marker=\(marker)"
                  + " elapsed=\(engine.currentTime) start=\(cue?.start ?? -1) end=\(cue?.end ?? -1) plane=\(model.primaryInVideoFrame)"
                  + " peakAlpha=\(peakAlpha) paired=\(player?.isPresentingTimedPicture == true)")
        }

        func detach() {
            link?.invalidate()
            link = nil
            item?.remove(output)
            item = nil
        }

        @discardableResult
        func sample(_ current: AVPlayerItem?, hostTime: Double = CACurrentMediaTime()) -> Double? {
            if current !== item {
                item?.remove(output)
                item = current
                current?.add(output)
            }
            guard item != nil else { return nil }
            let time = output.itemTime(forHostTime: hostTime)
            guard time.isNumeric, output.hasNewPixelBuffer(forItemTime: time) else { return nil }
            var pts = CMTime.invalid
            guard output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &pts) != nil, pts.isNumeric else { return nil }
            if link == nil { print("SYNC frameMS=\((time - pts).seconds * 1000)") }
            return pts.seconds
        }
    }

    final class Coordinator {
        var task: Task<Void, Error>?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) {
        coordinator.task?.cancel()
    }
}
