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
    @ObservationIgnored private var liveCues: [SubtitleCue] = [] {
        didSet { decodedStore = nil }
    }
    @ObservationIgnored private var decodedStore: SubtitleCueStore?
    @ObservationIgnored private var isSecondaryLiveFeed = false
    @ObservationIgnored private var secondaryLiveCues: [SubtitleCue] = []
    @ObservationIgnored private var lastTickTime: Double = 0
    @ObservationIgnored private var dialogueFrameDuration: Double = 0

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
        liveCues = []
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

    var canScheduleDecoded: Bool {
        permitsScheduledASSArtwork && liveFeedPermitsTimingOffsets && !hasSecondaryTrack && !liveCues.isEmpty
    }

    private var indexedLiveCues: SubtitleCueStore {
        if let decodedStore { return decodedStore }
        let store = SubtitleCueStore(cues: liveCues)
        decodedStore = store
        return store
    }

    func decodedChanges(for pictures: [SubtitlePicture], frameDuration: Double = 0) -> [DecodedSubtitleChange]? {
        guard canScheduleDecoded else { return nil }
        let store = indexedLiveCues
        var changes: [DecodedSubtitleChange] = []
        for picture in pictures {
            let active = store.active(at: picture.source, offset: storedOffset, dialogueFrameDuration: frameDuration)
            if changes.last?.cues == active { continue }
            for cue in active {
                if case .text(let text) = cue.body,
                   active.count != 1 || text.layout != nil || text.rawASS != nil { return nil }
            }
            changes.append(.init(start: picture.presentation, cues: active))
        }
        return changes
    }

    private func recomputeLiveActive(at time: Double) {
        let active = liveFeedPermitsTimingOffsets && dialogueFrameDuration > 0 && liveCues.first?.text != nil
            ? indexedLiveCues.active(at: time, offset: storedOffset, dialogueFrameDuration: dialogueFrameDuration)
            : liveCues.active(at: time, offset: liveFeedPermitsTimingOffsets ? storedOffset : 0)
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
        dialogueFrameDuration = 0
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
        // A stopped engine reports zero while the overlay can still be mounted.
        if engine.status == .idle {
            primaryTimeline?.clear()
            secondaryTimeline?.clear()
            if !primary.isEmpty { primary = [] }
            if !secondary.isEmpty { secondary = [] }
            return
        }
        dialogueFrameDuration = engine.dialogueFrameDuration
        tick(engine.subtitlePresentationTime, elapsed: engine.currentTime)
    }

    public func tick(_ time: Double, elapsed: Double? = nil) {
        let fileTime = elapsed ?? time
        lastTickTime = time
        if isLiveFeed {
            recomputeLiveActive(at: time)
        } else if let p = primaryTimeline, p.update(to: fileTime, dialogueFrameDuration: dialogueFrameDuration) {
            primary = p.active
        }
        if isSecondaryLiveFeed {
            recomputeSecondaryLiveActive(at: time)
        } else if let s = secondaryTimeline, s.update(to: fileTime, dialogueFrameDuration: dialogueFrameDuration) {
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
        overlay.retainsDialogueView = model.rendersPrimary && !model.primaryInVideoFrame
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

struct DecodedSubtitleChange: Equatable {
    let start: Double
    let cues: [SubtitleCue]
}

final class ScheduledASSArtworkView: UIView, ScheduledASSArtworkSink {
    private struct Frame {
        let start: Double
        let images: [SubtitleImage]
        var rects: [CGRect]
    }
    private var clock: SubtitlePresentationClock?
    private var timeline: CALayer?
    private var sampleLayer: AVSampleBufferDisplayLayer?
    private var canvas = SubtitleSampleCanvas()
    private var drawing: Task<Void, Never>?
    private var enqueuedThrough: Double?
    private var usesFallback = false
    private var decoded: [DecodedSubtitleChange] = []
    private var decodedLayout: SubtitleOverlayGeometry.BitmapLayout?
    private var decodedBounds = CGRect.zero
    private var frames: [Frame] = []
    private var slots: [CALayer] = []
    private static let maximumFrames = 64
    static let sampleLead = 0.16

    #if os(tvOS)
    var animatedPlayerItem: AVPlayerItem? {
        guard case .player(let item) = clock, sampleLayer != nil, frames.count >= 3,
              frames[2].start - frames[0].start <= Self.sampleLead else { return nil }
        return item
    }
    #endif

    var bitmapLayout: SubtitleOverlayGeometry.BitmapLayout? {
        didSet {
            guard oldValue != bitmapLayout else { return }
            alpha = CGFloat(bitmapLayout?.style.opacity ?? 1)
            setNeedsLayout()
        }
    }

    func scheduleDecoded(_ model: LiveSubtitleModel, engine: any VideoEngine) -> Bool {
        guard model.canScheduleDecoded, var layout = bitmapLayout, !bounds.isEmpty,
              let clock = engine.decodedSubtitleClock, clock.timebase != nil else { return stopDecoded() }
        let now = clock.seconds
        let pictures = engine.decodedSubtitlePictures(from: now, through: now + 0.2)
        guard !pictures.isEmpty, let changes = model.decodedChanges(for: pictures, frameDuration: engine.dialogueFrameDuration),
              let first = changes.first else { return stopDecoded() }
        if layout.style.positionReference != .screen, changes.contains(where: { $0.cues.first?.text != nil }) {
            return stopDecoded()
        }
        if layout.style.positionReference == .screen {
            layout.activePictureRect = nil
            if !changes.contains(where: { $0.cues.contains(where: \.isImage) }) {
                layout.videoRect = nil
                layout.sourceAspectRatio = nil
            }
        }
        if decoded.isEmpty, changes.count == 1, first.cues.isEmpty { return false }
        while decoded.count > 1, decoded[1].start <= first.start { decoded.removeFirst() }
        if self.clock != clock || decodedBounds != bounds || decoded.first.map({ $0.start > first.start }) == true {
            reset()
        } else if decodedLayout != layout
            || decoded.first?.cues != first.cues
            || !changes.dropFirst().starts(with: decoded.dropFirst()) {
            flushSamples()
            frames.removeAll(keepingCapacity: true)
            decoded.removeAll(keepingCapacity: true)
        }
        for change in changes.dropFirst(decoded.count) {
            if case .text(let text)? = change.cues.first?.body {
                guard let (image, rect) = SubtitleOverlayView.dialogueImage(text, style: layout.style, in: bounds,
                                                                            scale: traitCollection.displayScale) else {
                    return stopDecoded()
                }
                let lift = SubtitleOverlayGeometry.upwardOffset(for: rect, avoiding: layout.controls, in: bounds)
                display([], at: change.start, clock: clock, line: (image, rect.offsetBy(dx: 0, dy: lift)))
            } else {
                display(change.cues, at: change.start, clock: clock)
            }
            decoded.append(change)
        }
        decodedLayout = layout
        decodedBounds = bounds
        return true
    }

    private func stopDecoded() -> Bool {
        if !decoded.isEmpty { reset() }
        return false
    }

    func display(_ cues: [CoreModels.SubtitleCue], at time: Double, clock: SubtitlePresentationClock) {
        display(cues, at: time, clock: clock, line: nil)
    }

    private func display(_ cues: [CoreModels.SubtitleCue], at itemTime: Double, clock: SubtitlePresentationClock,
                         line: (SubtitleImage, CGRect)?) {
        guard itemTime.isFinite else { reset(); return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if self.clock != clock {
            reset()
            self.clock = clock
        }
        var start = max(AVCoreAnimationBeginTimeAtZero, itemTime)
        if case .software(let timebase) = clock, CMTimebaseGetRate(timebase) == 0 {
            let held = clock.seconds
            if held >= 0, start > held, start - held <= 1 / 90_000.0 + 1e-9 {
                start = max(AVCoreAnimationBeginTimeAtZero, held)
            }
        }
        if let last = frames.last, last.start >= start { flushSamples() }
        while let last = frames.last, last.start >= start {
            frames.removeLast()
        }
        if frames.count == Self.maximumFrames {
            frames.removeLast()
        }
        let images = cues.compactMap { cue -> SubtitleImage? in
            guard case .image(let image) = cue.body else { return nil }
            return image
        }
        if let (image, rect) = line {
            frames.append(Frame(start: start, images: [image], rects: [rect]))
        } else {
            frames.append(Frame(start: start, images: images, rects: bitmapLayout?.frames(for: images, in: bounds) ?? []))
        }
        pruneElapsedFrames()
        if sampleLayer == nil { rebuildSlots() }
    }

    private func flushSamples() {
        drawing?.cancel()
        drawing = nil
        enqueuedThrough = nil
        sampleLayer?.sampleBufferRenderer.flush()
    }

    private func submitNext(at now: Double, clock: CMTimebase) {
        guard !usesFallback, window != nil, !bounds.isEmpty, bitmapLayout != nil else { return }
        if sampleLayer?.controlTimebase !== clock {
            flushSamples()
            sampleLayer?.removeFromSuperlayer()
            slots.forEach { $0.removeFromSuperlayer() }
            slots.removeAll()
            let output = AVSampleBufferDisplayLayer()
            output.isOpaque = false
            output.backgroundColor = UIColor.clear.cgColor
            output.controlTimebase = clock
            output.frame = bounds
            output.videoGravity = .resize
            layer.addSublayer(output)
            sampleLayer = output
        }
        guard let output = sampleLayer else { return }
        if output.sampleBufferRenderer.status == .failed {
            fallBackToAnimations("video renderer failed")
            return
        }
        // Keep the long lookahead as cropped regions, not full 4K surfaces.
        guard drawing == nil, let index = frames.firstIndex(where: { $0.start > (enqueuedThrough ?? -.infinity) }),
              index < 10, frames[index].start <= now + Self.sampleLead else { return }
        let frame = frames[index]
        let size = bounds.size
        let scale = min(traitCollection.displayScale, 3840 / max(size.width, size.height),
                        2160 / min(size.width, size.height))
        drawing = Task(priority: .userInitiated) { [weak self, canvas] in
            do {
                let sample = try await canvas.makeSample(images: frame.images, rects: frame.rects,
                                                         size: size, scale: scale, time: frame.start)
                guard !Task.isCancelled, let self, self.sampleLayer === output else { return }
                output.sampleBufferRenderer.enqueue(sample)
                self.enqueuedThrough = frame.start
                self.drawing = nil
                self.pruneElapsedFrames()
            } catch SubtitleSampleCanvas.Failure.busy {
                guard !Task.isCancelled else { return }
                self?.drawing = nil
            } catch {
                guard !Task.isCancelled else { return }
                self?.fallBackToAnimations(String(describing: error))
            }
        }
    }

    private func fallBackToAnimations(_ reason: String) {
        PlozzLog.playback.error("Subtitle sample presentation unavailable: \(reason)")
        usesFallback = true
        flushSamples()
        sampleLayer?.removeFromSuperlayer()
        sampleLayer = nil
        rebuildSlots()
    }

    private func rebuildSlots() {
        guard let first = frames.first, let last = frames.last, let clock else { return }
        if timeline == nil {
            let fallback: CALayer
            switch clock {
            case .player(let item): fallback = AVSynchronizedLayer(playerItem: item)
            case .software:
                fallback = CALayer()
                fallback.speed = 0
                fallback.timeOffset = clock.seconds
            }
            fallback.frame = bounds
            layer.addSublayer(fallback)
            timeline = fallback
        }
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
        guard !frames.isEmpty, let clock else { return }
        let now = clock.seconds
        guard now.isFinite else { return }
        if case .software = clock { timeline?.timeOffset = now }
        while frames.count > 1, frames[1].start <= now {
            frames.removeFirst()
        }
        if let timebase = clock.timebase { submitNext(at: now, clock: timebase) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard decoded.isEmpty else { return }
        guard clock != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        timeline?.frame = bounds
        var changed = sampleLayer?.frame != bounds
        sampleLayer?.frame = bounds
        for i in frames.indices {
            let rects = bitmapLayout?.frames(for: frames[i].images, in: bounds) ?? []
            if frames[i].rects != rects { changed = true }
            frames[i].rects = rects
        }
        if changed { flushSamples() }
        pruneElapsedFrames()
        if sampleLayer == nil { rebuildSlots() }
        CATransaction.commit()
    }

    func reset() {
        decoded.removeAll()
        decodedLayout = nil
        flushSamples()
        usesFallback = false
        canvas = SubtitleSampleCanvas()
        sampleLayer?.removeFromSuperlayer()
        sampleLayer = nil
        timeline?.removeFromSuperlayer()
        (timeline as? AVSynchronizedLayer)?.playerItem = nil
        timeline = nil
        clock = nil
        frames.removeAll()
        slots.removeAll()
    }
}
#endif
