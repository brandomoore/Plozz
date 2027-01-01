#if os(tvOS)
import AVFoundation
import CoreNetworking
import UIKit

/// On tvOS the player layer and a timed caption layer can choose different refreshes for the
/// same PTS. During animation, present AVPlayer's own decoded buffers on the same kind of
/// layer as the captions. Leave the player underneath for startup, stalls and unavailable frames.
@MainActor
final class TimedSubtitlePicture {
    let item: AVPlayerItem
    let timebase: CMTimebase
    private let output = AVPlayerItemVideoOutput(outputSettings: nil)
    private let layer = AVSampleBufferDisplayLayer()
    private var format: CMVideoFormatDescription?
    private var through: Double?
    private var first: Double?
    private var previous: Double?
    private var detached = false
    var isPresenting: Bool { !detached && !layer.isHidden }

    init(item: AVPlayerItem, timebase: CMTimebase, host: UIView) {
        self.item = item
        self.timebase = timebase
        if #available(tvOS 26, *) { layer.preferredDynamicRange = .standard }
        layer.controlTimebase = timebase
        layer.isHidden = true
        layer.isOpaque = true
        host.layer.addSublayer(layer)
        item.add(output)
    }

    func detach() {
        guard !detached else { return }
        detached = true
        item.remove(output)
        layer.removeFromSuperlayer()
        layer.sampleBufferRenderer.flush()
    }

    func present(_ pictures: [SubtitlePicture], in rect: CGRect) {
        guard !detached else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let renderer = layer.sampleBufferRenderer
        guard renderer.status != .failed, !renderer.requiresFlushToResumeDecoding else {
            fail("video renderer unavailable")
            return
        }
        guard let current = pictures.first?.presentation else {
            layer.isHidden = true
            return
        }
        if layer.frame != rect { layer.frame = rect }
        if let previous, current < previous || current > (through ?? previous) + ScheduledASSArtworkView.sampleLead {
            renderer.flush()
            through = nil
            first = nil
        }
        previous = current
        for (picture, next) in zip(pictures, pictures.dropFirst()) {
            guard picture.presentation > (through ?? -.infinity) else { continue }
            let time = CMTime(seconds: (picture.presentation + next.presentation) / 2, preferredTimescale: 90_000)
            guard renderer.isReadyForMoreMediaData, output.hasNewPixelBuffer(forItemTime: time) else { break }
            var pts = CMTime.invalid
            guard let pixels = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &pts),
                  pts.isNumeric, abs(pts.seconds - picture.presentation) <= 1.0 / 90_000 else { break }
            if format.map({ CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: pixels) }) != true {
                guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels,
                    formatDescriptionOut: &format) == noErr else {
                    fail("missing video format")
                    return
                }
            }
            guard let format else { fail("missing video format"); return }
            do {
                let sample = try SubtitleSampleCanvas.timedSample(pixels, format: format, time: picture.presentation)
                renderer.enqueue(sample)
            } catch {
                fail("sample creation failed: \(error)")
                return
            }
            if first == nil { first = picture.presentation }
            through = picture.presentation
        }
        layer.isHidden = !layer.isReadyForDisplay
            || current < (first ?? .infinity) || current >= (through ?? -.infinity)
    }

    private func fail(_ reason: String) {
        PlozzLog.playback.error("Falling back to the player layer for animated subtitles: \(reason)")
        detach()
    }
}
#endif
