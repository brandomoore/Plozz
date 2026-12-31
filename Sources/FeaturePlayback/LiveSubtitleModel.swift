#if canImport(SwiftUI)
import SwiftUI
import AVFoundation
import CoreGraphics
import CoreModels
import CoreNetworking

@MainActor
@Observable
public final class LiveSubtitleModel {
    public private(set) var primary: [SubtitleCue] = []
    public private(set) var secondary: [SubtitleCue] = []
    public private(set) var hasSecondaryTrack: Bool = false
    var primaryInVideoFrame = false
    public var style: SubtitleStyle = .default
    public var isHDR: Bool = false
    public var videoRect: CGRect?
    public var activePictureRect: CGRect?
    public var sourceVideoAspectRatio: Double?
    public let controlsLayout = SubtitleControlsLayout()

    @ObservationIgnored private var primaryTimeline: SubtitleCueTimeline?
    @ObservationIgnored private var secondaryTimeline: SubtitleCueTimeline?
    @ObservationIgnored private var storedOffset: Double = 0
    /// Aether pushes decoded cues ahead of playback, not just the visible line. Filter them
    /// against the playhead.
    @ObservationIgnored private var isLiveFeed = false
    @ObservationIgnored private var liveFeedPermitsTimingOffsets = true
    @ObservationIgnored private var liveCues: [SubtitleCue] = []
    @ObservationIgnored private var isSecondaryLiveFeed = false
    @ObservationIgnored private var secondaryLiveCues: [SubtitleCue] = []
    @ObservationIgnored private var lastTickTime: Double = 0

    public init() {}

    public var hasContent: Bool {
        primaryTimeline != nil || secondaryTimeline != nil || isLiveFeed || isSecondaryLiveFeed
    }

    public var rendersPrimary: Bool {
        primaryTimeline != nil || isLiveFeed
    }

    var permitsScheduledASSArtwork: Bool {
        isLiveFeed && (!isHDR || style.hdrLuminanceScale == 1)
    }
    public var supportsPrimaryTimingOffset: Bool {
        primaryTimeline != nil || (isLiveFeed && liveFeedPermitsTimingOffsets)
    }

    /// The offset is in seconds; positive values delay subtitles.
    public var offset: Double {
        get { storedOffset }
        set {
            storedOffset = newValue
            primaryTimeline?.offset = newValue
            secondaryTimeline?.offset = newValue
        }
    }

    public func loadPrimary(_ stream: SubtitleCueStream?) {
        isLiveFeed = false
        if let stream {
            primaryTimeline = SubtitleCueTimeline(stream: stream, offset: storedOffset)
        } else {
            primaryTimeline = nil
        }
        primary = []
    }

    public func beginLiveFeed(permitsTimingOffsets: Bool = true) {
        isLiveFeed = true
        liveFeedPermitsTimingOffsets = permitsTimingOffsets
        primaryTimeline = nil
        liveCues = []
        primary = []
    }

    public func updateLiveCues(_ cues: [SubtitleCue]) {
        guard isLiveFeed else { return }
        liveCues = cues
        recomputeLiveActive(at: lastTickTime)
    }

    private func recomputeLiveActive(at time: Double) {
        let active = liveCues.active(at: time, offset: liveFeedPermitsTimingOffsets ? storedOffset : 0)
        if active != primary {
            primary = active
        }
    }

    public func loadSecondary(_ stream: SubtitleCueStream?) {
        isSecondaryLiveFeed = false
        secondaryLiveCues = []
        if let stream {
            secondaryTimeline = SubtitleCueTimeline(stream: stream, offset: storedOffset)
        } else {
            secondaryTimeline = nil
        }
        hasSecondaryTrack = stream != nil
        secondary = []
    }

    public func beginSecondaryLiveFeed() {
        isSecondaryLiveFeed = true
        secondaryTimeline = nil
        secondaryLiveCues = []
        hasSecondaryTrack = true
        secondary = []
    }

    public func updateSecondaryLiveCues(_ cues: [SubtitleCue]) {
        guard isSecondaryLiveFeed else { return }
        secondaryLiveCues = cues
        recomputeSecondaryLiveActive(at: lastTickTime)
    }

    private func recomputeSecondaryLiveActive(at time: Double) {
        let active = secondaryLiveCues.active(at: time, offset: storedOffset)
        if active != secondary {
            secondary = active
        }
    }

    public func clear() {
        isLiveFeed = false
        isSecondaryLiveFeed = false
        hasSecondaryTrack = false
        primaryTimeline = nil
        secondaryTimeline = nil
        liveCues = []
        secondaryLiveCues = []
        primary = []
        secondary = []
    }

    func tick(engine: any VideoEngine) {
        tick(engine.subtitlePresentationTime, elapsed: engine.currentTime)
    }

    public func tick(_ time: Double, elapsed: Double? = nil) {
        let fileTime = elapsed ?? time
        lastTickTime = time
        if isLiveFeed {
            recomputeLiveActive(at: time)
        } else if let p = primaryTimeline, p.update(to: fileTime) {
            primary = p.active
        }
        if isSecondaryLiveFeed {
            recomputeSecondaryLiveActive(at: time)
        } else if let s = secondaryTimeline, s.update(to: fileTime) {
            secondary = s.active
        }
    }
}

struct LiveSubtitleOverlay: View {
    let model: LiveSubtitleModel
    let controls: PlayerControlsModel
    var scheduledArtwork: ScheduledASSArtworkView? = nil

    var body: some View {
        let style = SystemCaptionStyle.shared.resolved(model.style)
        var overlay = SubtitleOverlayView(
            primary: model.primaryInVideoFrame ? [] : model.primary,
            secondary: model.secondary,
            secondaryActive: model.hasSecondaryTrack,
            style: style,
            isHDR: model.isHDR,
            videoRect: model.videoRect,
            activePictureRect: model.activePictureRect,
            sourceVideoAspectRatio: model.sourceVideoAspectRatio,
            controlsFrames: controls.externalDisplayActive ? [] : controls.subtitleLayout.frames
        )
        #if os(tvOS)
        overlay.retainsDialogueView = model.rendersPrimary && !model.primaryInVideoFrame
            && !(scheduledArtwork != nil && model.permitsScheduledASSArtwork)
        #endif
        return overlay.background {
            if let scheduledArtwork {
                GeometryReader { geo in
                    ScheduledASSArtworkSurface(view: scheduledArtwork, layout: .init(
                        style: style, videoRect: model.videoRect, activePictureRect: model.activePictureRect,
                        sourceAspectRatio: model.sourceVideoAspectRatio.map { CGFloat($0) },
                        controls: SubtitleOverlayGeometry.localControls(
                            controls.externalDisplayActive ? [] : controls.subtitleLayout.frames,
                            style: style, origin: geo.frame(in: .global).origin
                        )
                    ))
                }

                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .ignoresSafeArea()
    }
}

extension SubtitleStyle {
    var permitsFrameSubtitle: Bool {
        !overridesASSStyling && positionReference == .screen && opacity == 1
    }
}

private struct ScheduledASSArtworkSurface: UIViewRepresentable {
    let view: ScheduledASSArtworkView
    let layout: SubtitleOverlayGeometry.BitmapLayout

    func makeUIView(context: Context) -> ScheduledASSArtworkView {
        view.isOpaque = false
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: ScheduledASSArtworkView, context: Context) {
        uiView.bitmapLayout = layout
    }
}

/// Replacing bitmap layers every frame can make even opaque subtitle regions pulse on Apple TV.
final class ScheduledASSArtworkView: UIView, ScheduledASSArtworkSink {
    private struct Frame {
        let start: Double
        let images: [SubtitleImage]
        var rects: [CGRect]
    }
    private var timeline: AVSynchronizedLayer?
    private var frames: [Frame] = []
    private var slots: [CALayer] = []
    private static let maximumFrames = 64

    var bitmapLayout: SubtitleOverlayGeometry.BitmapLayout? {
        didSet {
            guard oldValue != bitmapLayout else { return }
            alpha = CGFloat(bitmapLayout?.style.opacity ?? 1)
            setNeedsLayout()
        }
    }

    func display(_ cues: [CoreModels.SubtitleCue], at itemTime: Double, item: AVPlayerItem) {
        guard itemTime.isFinite else { reset(); return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if timeline?.playerItem !== item {
            reset()
            let timeline = AVSynchronizedLayer(playerItem: item)
            timeline.frame = bounds
            layer.addSublayer(timeline)
            self.timeline = timeline
        }
        let start = max(AVCoreAnimationBeginTimeAtZero, itemTime)
        while let last = frames.last, last.start >= start {
            frames.removeLast()
        }
        pruneElapsedFrames()
        if frames.count == Self.maximumFrames {
            frames.removeLast()
        }
        let images = cues.compactMap { cue -> SubtitleImage? in
            guard case .image(let image) = cue.body else { return nil }
            return image
        }
        frames.append(Frame(start: start, images: images, rects: bitmapLayout?.frames(for: images, in: bounds) ?? []))
        rebuildSlots()
    }

    private func rebuildSlots() {
        guard let first = frames.first, let last = frames.last else { return }
        let duration = last.start - first.start + 1
        let times = frames.map { NSNumber(value: ($0.start - first.start) / duration) }
        let count = frames.map(\.images.count).max() ?? 0
        while slots.count < count {
            let slot = CALayer()
            slot.anchorPoint = .zero
            timeline?.addSublayer(slot)
            slots.append(slot)
        }
        for (index, slot) in slots.enumerated() {
            guard let placeholder = frames.first(where: { $0.images.indices.contains(index) })?.images[index].cgImage else {
                slot.removeAllAnimations()
                continue
            }
            let rects = frames.map { $0.rects.indices.contains(index) ? $0.rects[index] : .zero }
            func schedule(_ key: String, _ values: [Any]) {
                guard let held = values.last else { return }
                let animation = CAKeyframeAnimation(keyPath: key)
                animation.values = values + [held]
                animation.keyTimes = times + [1]
                animation.calculationMode = .discrete
                animation.beginTime = first.start
                animation.duration = duration
                animation.fillMode = .forwards
                animation.isRemovedOnCompletion = false
                slot.add(animation, forKey: key)
            }
            schedule("contents", frames.map { $0.images.indices.contains(index) ? $0.images[index].cgImage : placeholder })
            schedule("bounds", rects.map { NSValue(cgRect: CGRect(origin: .zero, size: $0.size)) })
            schedule("position", rects.map { NSValue(cgPoint: $0.origin) })
        }
    }

    func pruneElapsedFrames() {
        guard frames.count > 1, let now = timeline?.playerItem?.currentTime().seconds, now.isFinite else { return }
        while frames.count > 1, frames[1].start < now - 0.5 {
            frames.removeFirst()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let timeline else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        timeline.frame = bounds
        for i in frames.indices {
            frames[i].rects = bitmapLayout?.frames(for: frames[i].images, in: bounds) ?? []
        }
        rebuildSlots()
        CATransaction.commit()
    }

    func reset() {
        timeline?.removeFromSuperlayer()
        timeline?.playerItem = nil
        timeline = nil
        frames.removeAll()
        slots.removeAll()
    }
}
#endif
