import AVFoundation
import CoreModels
import EnginePlozzigen
@testable import FeaturePlayback
import SwiftUI
import UIKit

/// A credential-free direct stream supplied by a short-lived lab relay.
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
        let player = PlayerInputViewController(engine: engine, model: PlayerControlsModel(), actions: PlayerActions())
        let model = LiveSubtitleModel()
        model.beginLiveFeed()
        player.loadViewIfNeeded()
        player.attachVideoSurface()
        player.attachSubtitleOverlay(model)
        engine.onSubtitleCues = { [weak engine] cues in
            guard let engine else { return }
            model.tick(engine.subtitlePresentationTime)
            model.updateLiveCues(cues)
        }
        guard let overlay = player.children.first(where: { $0 is UIHostingController<LiveSubtitleOverlay> })?.view else {
            print("SYNC failed missing overlay")
            return player
        }
        context.coordinator.task = Task {
            defer {
                engine.onSubtitleCues = nil
                engine.stop()
            }
            let request = PlaybackRequest(item: MediaItem(id: "probe", title: "Probe", kind: .movie), streamURL: url)
            await engine.load(request: request, startPosition: 600)
            let deadline = ContinuousClock.now + .seconds(40)
            while !engine.isPlaybackPositionReady || engine.subtitleTracks.isEmpty {
                guard ContinuousClock.now < deadline else {
                    print("SYNC failed readiness tracks=\(engine.subtitleTracks.count)")
                    return
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            guard let track = engine.subtitleTracks.first(where: { !$0.isForced }) else {
                print("SYNC failed no full track")
                return
            }
            engine.selectSubtitleTrack(track)
            engine.play()
            print("SYNC selected codec=\(track.codec ?? "unknown")")
            let frames = FrameClock()
            defer { frames.detach() }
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
                guard let pixels = Self.inkCount(overlay) else {
                    print("SYNC failed overlay sample")
                    return
                }
                if elapsed >= nextFrame {
                    frames.sample(engine.nowPlayingPlayer?.currentItem)
                    nextFrame = elapsed + 0.2
                }
                sawSubtitle = sawSubtitle || (!ids.isEmpty && pixels > 0)
                if ids != previous || pixels != ink || elapsed >= nextReport {
                    let position = engine.subtitlePresentationTime
                    let starts = model.primary.map(\.start)
                    let ends = model.primary.map(\.end)
                    print("SYNC wall=\(elapsed) pts=\(position) ids=\(ids) starts=\(starts) ends=\(ends) pixels=\(pixels)")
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

    // Sample just the transparent subtitle host, never the movie or controls.
    private static func inkCount(_ view: UIView) -> Int? {
        guard !view.bounds.isEmpty else { return nil }
        let width = 240, height = 135
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        return pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Int? in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.scaleBy(x: CGFloat(width) / view.bounds.width, y: CGFloat(height) / view.bounds.height)
            (view.layer.presentation() ?? view.layer).render(in: context)
            return stride(from: 3, to: bytes.count, by: 4).count { bytes[$0] > 32 }
        }
    }

    /// Video frame PTS relative to the item's presentation clock, not HDMI audio latency.
    @MainActor
    private final class FrameClock {
        private weak var item: AVPlayerItem?
        private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)

        func detach() {
            item?.remove(output)
            item = nil
        }

        func sample(_ current: AVPlayerItem?) {
            if current !== item {
                detach()
                item = current
                current?.add(output)
            }
            guard item != nil else { return }
            let time = output.itemTime(forHostTime: CACurrentMediaTime())
            guard time.isNumeric, output.hasNewPixelBuffer(forItemTime: time) else { return }
            var pts = CMTime.invalid
            guard output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &pts) != nil, pts.isNumeric else { return }
            print("SYNC frameMS=\((time - pts).seconds * 1000)")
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
