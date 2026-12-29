#if canImport(UIKit)
import Observation
import UIKit
import CoreUI

/// Keeps the live renderer above a dismissing controller until its next host is laid out.
final class VideoPresentationHandoff: UIView {
    private weak var output: UIView?
    private weak var originalHost: UIView?
    private var originalBounds: CGRect = .zero
    private var originalCenter: CGPoint = .zero
    private var originalTransform: CGAffineTransform = .identity
    private var completion: (() -> Void)?
    private weak var receiver: VideoPresentationView?
    private var displayLink: CADisplayLink?
    private var beforeDismissal: (() -> Void)?
    private let retainedPicture: CGRect?
    private let retainedViewportSize: CGSize

    private final class PresentationClock: NSObject {
        weak var owner: VideoPresentationHandoff?
        init(owner: VideoPresentationHandoff) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.receivePresentedOutput()
        }
    }

    init?(engine: any VideoEngine, pictureCornerRadius: CGFloat? = nil, beforeDismissal: (() -> Void)? = nil,
          completion: @escaping () -> Void) {
        let output = engine.makeVideoOutputView()
        guard let window = output.window, !output.bounds.isEmpty else { return nil }
        let windowLayer = window.layer
        let outputLayer = output.layer
        let picture = outputLayer.convert(outputLayer.bounds, to: windowLayer)
        let viewport = output.superview.map {
            let layer = $0.layer
            return layer.convert(layer.bounds, to: windowLayer)
        } ?? picture
        let center = CGPoint(x: picture.midX, y: picture.midY)
        retainedPicture = pictureCornerRadius.map { _ in
            picture.offsetBy(dx: -viewport.minX, dy: -viewport.minY)
        }
        retainedViewportSize = viewport.size
        super.init(frame: pictureCornerRadius == nil ? window.bounds : viewport)
        self.output = output
        originalHost = output.superview
        originalBounds = output.bounds
        originalCenter = output.center
        originalTransform = output.transform
        self.completion = completion
        self.beforeDismissal = beforeDismissal
        backgroundColor = pictureCornerRadius == nil && beforeDismissal == nil ? .black : .clear
        layer.cornerRadius = pictureCornerRadius ?? 0
        isUserInteractionEnabled = false
        clipsToBounds = true
        window.addSubview(self)
        if beforeDismissal != nil {
            startPresentationClock()
            return
        }
        addSubview(output)
        if pictureCornerRadius != nil {
            output.transform = CGAffineTransform(
                scaleX: picture.width / output.bounds.width, y: picture.height / output.bounds.height)
            output.center = CGPoint(x: picture.midX - viewport.minX, y: picture.midY - viewport.minY)
        } else {
            output.center = center
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func canReceiveOutput(in view: VideoPresentationView) -> Bool {
        guard beforeDismissal == nil, let window, view.window === window, !view.bounds.isEmpty,
              view.layer.presentation() != nil else { return false }
        var ancestor: UIView? = view
        while let current = ancestor {
            if current.isHidden || current.alpha < 1 || current.layer.presentation()?.opacity == 0 { return false }
            ancestor = current.superview
        }
        return true
    }

    func waitForPresentation(of view: VideoPresentationView) {
        receiver = view
        startPresentationClock()
    }

    private func startPresentationClock() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: PresentationClock(owner: self), selector: #selector(PresentationClock.tick(_:)))
        displayLink = link
        link.add(to: .main, forMode: .common)
    }

    private func receivePresentedOutput() {
        if let beforeDismissal {
            guard let window, let output, output.window === window else {
                self.beforeDismissal = nil
                beforeDismissal()
                complete()
                return
            }
            // Keep the native cover on screen until the renderer has a presented window host.
            guard layer.presentation()?.superlayer?.model() === window.layer else { return }
            if output.superview !== self {
                let center = convert(output.center, from: output.superview)
                UIView.performWithoutAnimation {
                    addSubview(output)
                    output.center = center
                }
                return
            }
            guard output.layer.presentation()?.superlayer?.model() === layer else { return }
            self.beforeDismissal = nil
            beforeDismissal()
        }
        guard let receiver else { return }
        if let retainedPicture, let output, output.superview === self,
           let window, receiver.window === window,
           let presented = receiver.layer.presentation(), !presented.bounds.isEmpty,
           retainedViewportSize.width > 0, retainedViewportSize.height > 0 {
            // Follow the receiving controller's geometry until it is fully visible.
            let target = presented.convert(presented.bounds, to: window.layer.presentation() ?? window.layer)
            let scaleX = target.width / retainedViewportSize.width
            let scaleY = target.height / retainedViewportSize.height
            UIView.performWithoutAnimation {
                frame = target
                output.transform = CGAffineTransform(
                    scaleX: retainedPicture.width * scaleX / output.bounds.width,
                    y: retainedPicture.height * scaleY / output.bounds.height)
                output.center = CGPoint(x: retainedPicture.midX * scaleX, y: retainedPicture.midY * scaleY)
            }
        }
        guard canReceiveOutput(in: receiver) else { return }
        receiver.setNeedsLayout()
        receiver.layoutIfNeeded()
    }

    func complete() {
        displayLink?.invalidate()
        displayLink = nil
        receiver = nil
        removeFromSuperview()
        // The receiving UIView has laid out; leave SwiftUI's update before changing its state.
        Task { @MainActor [weak self] in
            let completion = self?.completion
            self?.completion = nil
            completion?()
        }
    }

    func cancel(restoringOutput: Bool = false) {
        displayLink?.invalidate()
        displayLink = nil
        receiver = nil
        beforeDismissal = nil
        completion = nil
        if let output, output.superview === self {
            if restoringOutput, let originalHost, originalHost.window != nil {
                UIView.performWithoutAnimation {
                    output.transform = .identity
                    output.bounds = originalBounds
                    output.center = originalCenter
                    output.transform = originalTransform
                    originalHost.addSubview(output)
                }
            } else {
                output.removeFromSuperview()
            }
        }
        removeFromSuperview()
    }
}

/// Crops only the engine's surface. AVKit's external/PiP presentation keeps
/// owning its own sizing. Light preview colors use a separately bounded sampler.
final class VideoPresentationView: UIView {
    private var engine: (any VideoEngine)?
    private var surface: UIView?
    private var defersOffscreenAttachment = false
    private var presentationHandoff: VideoPresentationHandoff?
    private weak var pendingHandoffOutput: UIView?
    private var zoom = PlayerVideoZoom()
    private var aspectRatio: Double?
    private var fitsInsideSafeArea = false
    private var needsPictureSubtitles = false
    private var picture = VideoActivePicturePresentation()
    private var activePicture: CGRect? { picture.normalizedRect }
    private var pictureTask: Task<Void, Never>?
    private var pictureToken = UUID()
    private var pictureSuspended = false
    private(set) var ambientLighting: PlayerAmbientLighting?
    private var ambientFrameAvailable = false
    var ambientMode = false {
        didSet {
            guard ambientMode != oldValue else { return }
            refreshAmbientMode()
        }
    }
    private var pictureObservers: [NSObjectProtocol] = []
    private final class PictureOwner {
        weak var view: VideoPresentationView?
        let token: UUID
        init(_ view: VideoPresentationView, token: UUID) { self.view = view; self.token = token }
    }
    private static var pictureOwners: [ObjectIdentifier: PictureOwner] = [:]
    #if os(iOS)
    private let reflection = VideoPreviewReflectionView()
    private var colorSampler: VideoPreviewColorSampler?
    private var mirrorSampler: VideoPreviewColorSampler?
    private var activationObservers: [NSObjectProtocol] = []
    private var permitsColorSampling = true
    private var reflectionIsActive = true
    var previewColorSampleCount: Int { colorSampler?.sampleCount ?? 0 }
    var isPreviewColorSampling: Bool { colorSampler?.isRunning ?? false }
    #endif
    private(set) var fitBounds: CGRect?
    weak var subtitleViewport: VideoSubtitleViewport? {
        didSet { subtitleViewport?.attachVideoView(self) }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        isUserInteractionEnabled = false
        pictureObservers = [
            NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pictureSuspended = true
                    self?.stopPictureSampling()
                    self?.updateAmbientLighting()
                }
            },
            NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pictureSuspended = false
                    self?.updatePictureSampling()
                    self?.updateAmbientLighting()
                }
            },
            NotificationCenter.default.addObserver(
                forName: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshAmbientMode()
                    #if os(iOS)
                    self?.updateColorSampling()
                    #endif
                }
            }
        ]
        #if os(tvOS)
        pictureObservers.append(NotificationCenter.default.addObserver(
            forName: SceneForeground.cameToFrontUnannounced, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pictureSuspended = false
                self?.updatePictureSampling()
                self?.updateAmbientLighting()
            }
        })
        #endif
        #if os(iOS)
        addSubview(reflection)
        reflection.onMirrorActivityChange = { [weak self] in self?.updateColorSampling() }
        activationObservers = [
            NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.permitsColorSampling = false
                    self?.colorSampler?.stop()
                    self?.mirrorSampler?.stop()
                    self?.reflection.updateColors([], animated: false)
                    self?.reflection.updateDarkReflection(isActive: false, animated: false)
                }
            },
            NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.permitsColorSampling = true
                    self?.updateColorSampling()
                }
            }
        ]
        #endif
    }

    deinit {
        pictureTask?.cancel()
        for observer in pictureObservers { NotificationCenter.default.removeObserver(observer) }
        #if os(iOS)
        for observer in activationObservers { NotificationCenter.default.removeObserver(observer) }
        #endif
        // Avoid isolated-deinit back deployment without releasing another view's analysis.
        let cleanup: @MainActor @Sendable () -> Void = {
            [engine, pictureToken, activePicture, weak subtitleViewport] in
            if let engine, Self.pictureOwners[ObjectIdentifier(engine)]?.token == pictureToken {
                Self.pictureOwners.removeValue(forKey: ObjectIdentifier(engine))
                engine.stopActivePictureAnalysis()
            }
            if activePicture != nil { subtitleViewport?.scheduleUpdate() }
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { cleanup() }
        } else {
            Task { @MainActor in cleanup() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func attach(_ engine: any VideoEngine, deferringOffscreenAttachment: Bool = false) {
        defersOffscreenAttachment = deferringOffscreenAttachment
        let changesEngine = self.engine !== engine
        if changesEngine { stopPictureSampling() }
        let output = engine.makeVideoOutputView()
        self.engine = engine
        #if os(iOS)
        updateColorSampling()
        #endif
        guard output.superview !== surfaceHost else { return }
        // Native card styles can prepare an offscreen label while the previous
        // label is still presenting this same live output.
        if deferringOffscreenAttachment, output.window != nil {
            guard window != nil else { return }
            // An outgoing label can still receive updates during its removal
            // animation. It must not reclaim a renderer its replacement owns.
            if !changesEngine, surface === output { return }
        }
        attachOutput(output)
    }

    private func attachOutput(_ output: UIView) {
        guard output.superview !== surfaceHost else { return }
        if let handoff = output.superview as? VideoPresentationHandoff, !handoff.canReceiveOutput(in: self) {
            pendingHandoffOutput = output
            handoff.waitForPresentation(of: self)
            return
        }
        pendingHandoffOutput = nil
        presentationHandoff = output.superview as? VideoPresentationHandoff
        if surface?.superview === surfaceHost { surface?.removeFromSuperview() }
        output.removeFromSuperview()
        output.autoresizingMask = []
        output.isUserInteractionEnabled = false
        surface = output
        UIView.performWithoutAnimation {
            if presentationHandoff != nil {
                prepareHandoffOutput(output)
            }
            surfaceHost.addSubview(output)
        }
        setNeedsLayout()
    }

    private var surfaceHost: UIView {
        #if os(iOS)
        reflection.source
        #else
        self
        #endif
    }

    func updateReflection(
        height: CGFloat, topHeight: CGFloat = 0, leftWidth: CGFloat = 0, rightWidth: CGFloat = 0,
        previewCornerRadius: CGFloat = 0, lightAppearance: Bool = false, isActive: Bool = true,
        tabletop: Bool = false, horizontalFoldY: CGFloat? = nil
    ) {
        #if os(iOS)
        let insets = UIEdgeInsets(top: topHeight, left: leftWidth, bottom: height, right: rightWidth)
        guard reflection.tabletop != tabletop || reflection.horizontalFoldY != horizontalFoldY
            || reflection.insets != insets || reflection.previewCornerRadius != previewCornerRadius
            || reflection.lightAppearance != lightAppearance || reflectionIsActive != isActive else { return }
        reflectionIsActive = isActive
        reflection.tabletop = tabletop
        reflection.insets = insets
        reflection.previewCornerRadius = previewCornerRadius
        reflection.lightAppearance = lightAppearance
        reflection.horizontalFoldY = horizontalFoldY
        updateColorSampling()
        clipsToBounds = insets == .zero
        backgroundColor = previewCornerRadius > 0 || insets != .zero ? .clear : .black
        setNeedsLayout()
        #endif
    }

    func update(zoom: PlayerVideoZoom, aspectRatio: Double? = nil, fitsInsideSafeArea: Bool = false,
                needsPictureSubtitles: Bool = false) {
        let previousPicture = activePicture
        let reportedRatio = aspectRatio ?? engine?.videoAspectRatio
        picture.reconcile(sourceID: engine?.activePictureSourceID,
                          aspectRatio: engine?.isPlaybackPositionReady == true ? reportedRatio : nil)
        let ratio = picture.displayAspectRatio ?? reportedRatio
        let needsUpdate = self.fitsInsideSafeArea != fitsInsideSafeArea
            || self.aspectRatio != ratio || self.zoom != zoom || previousPicture != activePicture
        self.zoom = zoom
        self.aspectRatio = ratio
        self.fitsInsideSafeArea = fitsInsideSafeArea
        self.needsPictureSubtitles = needsPictureSubtitles
        updatePictureSampling()
        if ambientMode, ambientFrameAvailable != canLightCurrentFrame { updateAmbientLighting() }
        guard needsUpdate || fitBounds != resolvedFitBounds else { return }
        setNeedsLayout()
        layoutIfNeeded()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Another offscreen label may have claimed the output before this host
        // entered the window, even if its initial attachment was not deferred.
        if window != nil, defersOffscreenAttachment, let engine {
            attachOutput(engine.makeVideoOutputView())
        }
        updatePictureSampling()
        updateAmbientLighting()
        #if os(iOS)
        updateColorSampling()
        #endif
        setNeedsLayout()
        subtitleViewport?.scheduleUpdate()
    }

    private var shouldSamplePicture: Bool {
        guard window != nil, !pictureSuspended, let engine, engine.supportsActivePictureAnalysis,
              surface?.superview === surfaceHost,
              needsPictureSubtitles || zoom.mode == .picture || permitsAmbientMode
        else { return false }
        #if os(iOS)
        if (engine as? any PictureInPicturePresentingEngine)?.continuesPlaybackInBackground == true { return false }
        #endif
        return engine.nowPlayingPlayer?.isExternalPlaybackActive != true
    }

    private func updatePictureSampling() {
        guard shouldSamplePicture, let engine else { stopPictureSampling(); return }
        guard pictureTask == nil else { return }
        let id = ObjectIdentifier(engine)
        Self.pictureOwners[id]?.view?.stopPictureSampling()
        let token = UUID()
        Self.pictureOwners[id] = PictureOwner(self, token: token)
        pictureToken = token
        pictureTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard await self?.samplePicture(token: token) == true else { return }
                do { try await Task.sleep(for: .milliseconds(500)) }
                catch { return }
            }
        }
    }

    private var permitsAmbientMode: Bool {
        guard ambientMode, !pictureSuspended, window?.windowScene?.isInFront == true,
              !UIAccessibility.isReduceTransparencyEnabled, let engine, surface?.superview === surfaceHost,
              engine.nowPlayingPlayer?.isExternalPlaybackActive != true else { return false }
        #if os(iOS)
        if (engine as? any PictureInPicturePresentingEngine)?.continuesPlaybackInBackground == true { return false }
        #endif
        return true
    }

    private var canLightCurrentFrame: Bool { permitsAmbientMode && engine?.hasPresentedVideoFrame == true }

    private func refreshAmbientMode() {
        updatePictureSampling()
        updateAmbientLighting()
    }

    private func updateAmbientLighting() {
        guard ambientMode || ambientLighting != nil else { return }
        ambientFrameAvailable = canLightCurrentFrame
        guard ambientFrameAvailable, let engine,
              let rect = activePictureRect, !rect.isEmpty,
              rect.width < bounds.width - 1 || rect.height < bounds.height - 1 else {
            ambientLighting?.stop()
            ambientLighting = nil
            return
        }
        let lighting = ambientLighting ?? PlayerAmbientLighting()
        ambientLighting = lighting
        lighting.update(in: layer, picture: rect, engine: engine)
    }

    private func samplePicture(token: UUID) async -> Bool {
        guard shouldSamplePicture, let engine else { stopPictureSampling(); return false }
        updatePicturePresentation()
        // Keep the host and framing alive without sampling transitional seek/buffer output.
        guard engine.isPlaybackPositionReady else { return true }
        let sourceID = engine.activePictureSourceID
        let result = await engine.sampleActivePicture()
        guard !Task.isCancelled, pictureToken == token, self.engine === engine else { return false }
        guard shouldSamplePicture else { stopPictureSampling(); return false }
        guard sourceID == engine.activePictureSourceID, engine.isPlaybackPositionReady else {
            updatePicturePresentation()
            return true
        }
        updatePicturePresentation(result)
        return true
    }

    private func updatePicturePresentation(_ result: VideoActivePictureState? = nil) {
        let previous = activePicture
        let sourceID = engine?.activePictureSourceID
        let ratio = engine?.isPlaybackPositionReady == true ? engine?.videoAspectRatio : nil
        if let result {
            picture.receive(result, sourceID: sourceID, aspectRatio: ratio)
        } else {
            picture.reconcile(sourceID: sourceID, aspectRatio: ratio)
        }
        if activePicture != previous {
            setNeedsLayout()
            layoutIfNeeded()
        }
    }

    private func stopPictureSampling() {
        guard pictureTask != nil || activePicture != nil else { return }
        let ownershipToken = pictureToken
        pictureToken = UUID()
        pictureTask?.cancel()
        pictureTask = nil
        if let engine, Self.pictureOwners[ObjectIdentifier(engine)]?.token == ownershipToken {
            Self.pictureOwners.removeValue(forKey: ObjectIdentifier(engine))
            engine.stopActivePictureAnalysis()
        }
        if activePicture != nil {
            picture = VideoActivePicturePresentation()
            setNeedsLayout()
            subtitleViewport?.scheduleUpdate()
        }
    }

    #if os(iOS)
    private func updateColorSampling() {
        let visible = permitsColorSampling && (reflection.insets != .zero || reflection.showsMirror)
            && window?.windowScene?.activationState == .foregroundActive
            && !UIAccessibility.isReduceTransparencyEnabled
        reflection.updateDarkReflection(
            isActive: visible && reflectionIsActive && !reflection.lightAppearance,
            animated: visible && !reflection.lightAppearance
        )
        if visible && reflection.showsMirror && reflectionIsActive, let engine {
            if mirrorSampler == nil {
                mirrorSampler = VideoPreviewColorSampler(mirror: { [weak reflection] in reflection?.updateMirror($0) })
            }
            mirrorSampler?.update(engine: engine, enabled: true)
        } else {
            mirrorSampler?.stop()
            mirrorSampler = nil
        }
        let enabled = visible && reflection.lightAppearance
        guard let engine, enabled, reflectionIsActive else {
            colorSampler?.stop()
            if !enabled { reflection.updateColors([], animated: false) }
            return
        }
        if colorSampler == nil {
            colorSampler = VideoPreviewColorSampler { [weak self] colors in
                self?.reflection.updateColors(colors)
            }
        }
        colorSampler?.update(engine: engine, enabled: true)
    }
    #endif

    private var resolvedFitBounds: CGRect? {
        #if os(iOS)
        guard fitsInsideSafeArea,
              (engine as? any PictureInPicturePresentingEngine)?.continuesPlaybackInBackground != true
        else { return nil }
        var safe = bounds.inset(by: safeAreaInsets)
        if let window {
            // SwiftUI's ignoresSafeArea can zero the view's insets; the current
            // window still describes the physical cutout and home-indicator area.
            let windowSafe = convert(window.bounds.inset(by: window.safeAreaInsets), from: window)
            safe = safe.intersection(windowSafe)
        }
        if bounds.width > bounds.height {
            // Landscape video can extend behind the home indicator; only the
            // horizontal cutout insets should constrain the fitted picture.
            safe = CGRect(x: safe.minX, y: bounds.minY, width: safe.width, height: bounds.height)
        }
        return safe
        #else
        return nil
        #endif
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let output = pendingHandoffOutput, output.superview is VideoPresentationHandoff {
            attachOutput(output)
        } else {
            pendingHandoffOutput = nil
        }
        picture.reconcile(sourceID: engine?.activePictureSourceID,
                          aspectRatio: engine?.isPlaybackPositionReady == true ? engine?.videoAspectRatio : nil)
        aspectRatio = picture.displayAspectRatio ?? engine?.videoAspectRatio
        fitBounds = resolvedFitBounds
        updateAmbientLighting()
        #if os(iOS)
        reflection.videoSize = bounds.size
        let fullPicture = videoRect ?? bounds
        reflection.picture = fullPicture.intersection(bounds)
        if reflection.horizontalFoldY != nil || reflection.tabletop, !fullPicture.isEmpty, !reflection.picture.isEmpty {
            let visible = reflection.picture
            reflection.mirrorCrop = CGRect(
                x: (visible.minX - fullPicture.minX) / fullPicture.width,
                y: (visible.minY - fullPicture.minY) / fullPicture.height,
                width: visible.width / fullPicture.width, height: visible.height / fullPicture.height
            )
        }
        reflection.frame = CGRect(
            x: bounds.minX - reflection.insets.left, y: bounds.minY - reflection.insets.top,
            width: bounds.width + reflection.insets.left + reflection.insets.right,
            height: bounds.height + reflection.insets.top + reflection.insets.bottom
        )
        reflection.layoutIfNeeded()
        #endif
        guard let surface, surface.superview === surfaceHost else { return }
        layoutSurface(surface)
        subtitleViewport?.scheduleUpdate()
        if window != nil, !bounds.isEmpty, let handoff = presentationHandoff {
            presentationHandoff = nil
            handoff.complete()
        }
    }

    private func layoutSurface(_ surface: UIView) {
        let contentBounds = CGRect(origin: .zero, size: bounds.size)
        let center = zoom.surfaceCenter(in: bounds, fitBounds: fitBounds, aspectRatio: aspectRatio, activePicture: activePicture)
        let scale = zoom.scaleFactors(in: bounds, aspectRatio: aspectRatio, fitBounds: fitBounds,
                                      activePicture: activePicture)
        let transform = CGAffineTransform(scaleX: scale.dx, y: scale.dy)
        if surface.bounds != contentBounds || surface.center != center || surface.transform != transform {
            UIView.performWithoutAnimation {
                surface.transform = .identity
                surface.bounds = contentBounds
                surface.center = center
                surface.transform = transform
                surface.layoutIfNeeded()
            }
        }
    }

    fileprivate func prepareHandoffOutput(_ output: UIView) {
        aspectRatio = engine?.videoAspectRatio
        fitBounds = resolvedFitBounds
        layoutSurface(output)
    }

    #if os(iOS)
    /// Inline previews replicate the compositor surface. Tabletop uses a small, untinted mirror.
    final class VideoPreviewReflectionView: UIView {
        var tabletop = false {
            didSet { if oldValue != tabletop { setNeedsLayout() } }
        }
        var horizontalFoldY: CGFloat? {
            didSet {
                guard oldValue != horizontalFoldY else { return }
                #if canImport(SwiftUI, _version: 8.0.85)
                if #available(iOS 27.1, *) {
                    if horizontalFoldY != nil, hingeInteraction == nil {
                        let interaction = UIHingeInteraction { [weak self] _, update in
                            self?.hingeAngle = update.hinge?.angle
                        }
                        hingeInteraction = interaction
                        addInteraction(interaction)
                    } else if horizontalFoldY == nil, let hingeInteraction {
                        removeInteraction(hingeInteraction)
                        self.hingeInteraction = nil
                        hingeAngle = nil
                    }
                }
                #endif
                setNeedsLayout()
            }
        }
        private var hingeInteraction: UIInteraction?
        var onMirrorActivityChange: (() -> Void)?
        private func showsMirror(at angle: CGFloat?) -> Bool {
            tabletop || (horizontalFoldY != nil && (angle ?? .pi) < .pi - 0.001)
        }
        var showsMirror: Bool { showsMirror(at: hingeAngle) }
        var hingeAngle: CGFloat? {
            didSet {
                guard oldValue != hingeAngle else { return }
                if showsMirror(at: oldValue) != showsMirror { onMirrorActivityChange?() }
                setNeedsLayout()
            }
        }
        let source = UIView()
        var videoSize: CGSize = .zero {
            didSet { if oldValue != videoSize { setNeedsLayout() } }
        }
        var picture: CGRect = .zero {
            didSet { if oldValue != picture { setNeedsLayout() } }
        }
        var insets: UIEdgeInsets = .zero {
            didSet { if oldValue != insets { setNeedsLayout() } }
        }
        var previewCornerRadius: CGFloat = 0 {
            didSet { if oldValue != previewCornerRadius { setNeedsLayout() } }
        }
        var lightAppearance = false {
            didSet {
                guard oldValue != lightAppearance else { return }
                blur.effect = UIBlurEffect(style: lightAppearance
                    ? .systemThinMaterialLight : .systemUltraThinMaterialDark)
                setNeedsLayout()
            }
        }
        private static let fadeSteps: [CGFloat] = [0, 0.2, 0.4, 0.6, 0.8, 1]
        private let topReplicas = VideoPreviewReplicaView()
        private let replicas = VideoPreviewReplicaView()
        private let leftReplicas = VideoPreviewReplicaView()
        private let rightReplicas = VideoPreviewReplicaView()
        private let pictureCrop = CAShapeLayer()
        private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        private let blurMask = CAShapeLayer()
        let mirror = CALayer()
        var mirrorCrop = CGRect(x: 0, y: 0, width: 1, height: 1) {
            didSet { if oldValue != mirrorCrop { setNeedsLayout() } }
        }
        private let distantBlur = CALayer()
        private lazy var mirrorEdges: CAGradientLayer = {
            let edges = CAGradientLayer()
            edges.startPoint = CGPoint(x: 0, y: 0.5)
            edges.endPoint = CGPoint(x: 1, y: 0.5)
            edges.locations = [0, 0.1, 0.9, 1]
            edges.colors = [UIColor.clear, .white, .white, .clear].map(\.cgColor)
            return edges
        }()
        private lazy var blurRamp: CAGradientLayer = {
            let ramp = CAGradientLayer()
            ramp.locations = [0, 0.06, 0.14, 0.24, 0.36, 0.54, 0.76, 1]
            ramp.startPoint = CGPoint(x: 0.5, y: 1)
            ramp.endPoint = CGPoint(x: 0.5, y: 0)
            return ramp
        }()
        private let fade = CAGradientLayer()
        private let horizontalFade = CAGradientLayer()
        private let glow = CAGradientLayer()
        private let reflectionVisibility = CALayer()
        private let surroundingVisibility = CALayer()
        private lazy var tabletopFade: CAGradientLayer = {
            let fade = CAGradientLayer()
            fade.colors = [CGFloat(0), 0.055, 0.29, 0.58, 0.77, 0.84, 0.77, 0.63, 0.43, 0.22, 0.06, 0]
                .map { UIColor.white.withAlphaComponent($0).cgColor }
            return fade
        }()
        private let pictureVisibility = CAShapeLayer()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            source.backgroundColor = .black
            source.clipsToBounds = true
            addSubview(topReplicas)
            layer.insertSublayer(glow, at: 0)
            glow.opacity = 0
            glow.startPoint = CGPoint(x: 0, y: 0.5)
            glow.endPoint = CGPoint(x: 1, y: 0.5)
            topReplicas.addSubview(replicas)
            replicas.addSubview(leftReplicas)
            leftReplicas.addSubview(rightReplicas)
            rightReplicas.addSubview(source)
            pictureCrop.fillColor = UIColor.white.cgColor
            blurMask.fillColor = UIColor.white.cgColor
            blurMask.fillRule = .evenOdd
            blur.layer.mask = blurMask
            addSubview(blur)
            mirror.setAffineTransform(CGAffineTransform(scaleX: 1, y: -1))
            mirror.opacity = 0
            mirror.addSublayer(distantBlur)
            distantBlur.mask = blurRamp
            fade.startPoint = CGPoint(x: 0.5, y: 0)
            fade.endPoint = CGPoint(x: 0.5, y: 1)
            horizontalFade.startPoint = CGPoint(x: 0, y: 0.5)
            horizontalFade.endPoint = CGPoint(x: 1, y: 0.5)
            fade.mask = horizontalFade
            horizontalFade.mask = reflectionVisibility
            surroundingVisibility.backgroundColor = UIColor.white.cgColor
            surroundingVisibility.opacity = 0
            pictureVisibility.fillColor = UIColor.white.cgColor
            reflectionVisibility.addSublayer(surroundingVisibility)
            reflectionVisibility.addSublayer(pictureVisibility)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func updateDarkReflection(isActive: Bool, animated: Bool = true) {
            let target: Float = isActive || lightAppearance ? 1 : 0
            surroundingVisibility.setVideoGlowOpacity(
                target, animated: animated && !showsMirror && !UIAccessibility.isReduceMotionEnabled
            )
        }

        func updateColors(_ samples: [SIMD4<Float>], animated: Bool = true) {
            glow.updateVideoColors(samples, animated: animated)
        }

        func updateMirror(_ frame: VideoPreviewColorWorker.Mirror?) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            mirror.contents = frame?.near
            distantBlur.contents = frame?.far
            CATransaction.commit()
            mirror.setVideoGlowOpacity(frame == nil ? 0 : 1,
                                       animated: frame != nil && !UIAccessibility.isReduceMotionEnabled, fadeIn: 0.5)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            topReplicas.frame = CGRect(origin: CGPoint(x: insets.left, y: insets.top), size: videoSize)
            replicas.frame = topReplicas.bounds
            leftReplicas.frame = replicas.bounds
            rightReplicas.frame = leftReplicas.bounds
            source.frame = rightReplicas.bounds
            let mirrors = showsMirror
            let reflects = insets != .zero || mirrors
            let decorates = reflects || previewCornerRadius > 0
            // During the fold, use only the letterbox below both the hinge and the live picture.
            var visiblePicture = decorates && !mirrors ? picture : source.bounds
            if mirrors, let horizontalFoldY {
                visiblePicture.size.height = min(videoSize.height, max(horizontalFoldY, picture.maxY))
            }
            isHidden = visiblePicture.isEmpty || visiblePicture.isNull || visiblePicture.isInfinite
            guard !isHidden else { return }
            let translatedPicture = visiblePicture.offsetBy(dx: insets.left, dy: insets.top)
            let left = max(0, translatedPicture.minX)
            let right = max(0, bounds.width - translatedPicture.maxX)
            let top = max(0, translatedPicture.minY)
            let bottom = max(0, bounds.height - translatedPicture.maxY)
            let radius = left > 1 && right > 1 ? previewCornerRadius : 0
            pictureCrop.frame = source.bounds
            let sample = mirrors && !picture.isEmpty ? picture : visiblePicture
            pictureCrop.path = UIBezierPath(roundedRect: sample, cornerRadius: radius).cgPath
            source.layer.mask = decorates ? pictureCrop : nil
            configureReplica(rightReplicas, horizontal: true, edge: visiblePicture.maxX,
                             extent: right, pictureLength: visiblePicture.width, enabled: reflects && !lightAppearance)
            configureReplica(leftReplicas, horizontal: true, edge: visiblePicture.minX,
                             extent: left, pictureLength: visiblePicture.width, enabled: reflects && !lightAppearance)
            configureReplica(replicas, horizontal: false, edge: visiblePicture.maxY,
                             extent: bottom, pictureLength: visiblePicture.height,
                             enabled: reflects && !lightAppearance && !mirrors)
            configureReplica(topReplicas, horizontal: false, edge: visiblePicture.minY,
                             extent: top, pictureLength: visiblePicture.height, enabled: reflects && !lightAppearance)
            blur.isHidden = !reflects || lightAppearance || mirrors
            glow.frame = bounds
            glow.isHidden = !reflects || !lightAppearance
            let blurScale: CGFloat = 4
            blur.bounds = CGRect(x: 0, y: 0, width: bounds.width / blurScale, height: bounds.height / blurScale)
            blur.center = CGPoint(x: bounds.midX, y: bounds.midY)
            blur.transform = CGAffineTransform(scaleX: blurScale, y: blurScale)
            let blurPath = UIBezierPath(rect: blur.bounds)
            let sharpPicture = CGRect(
                x: translatedPicture.minX / blurScale, y: translatedPicture.minY / blurScale,
                width: translatedPicture.width / blurScale, height: translatedPicture.height / blurScale
            )
            blurPath.append(UIBezierPath(roundedRect: sharpPicture, cornerRadius: radius / blurScale))
            blurMask.frame = blur.bounds
            blurMask.path = blurPath.cgPath
            fade.frame = bounds
            horizontalFade.frame = fade.bounds
            reflectionVisibility.frame = fade.bounds
            surroundingVisibility.frame = reflectionVisibility.bounds
            pictureVisibility.frame = reflectionVisibility.bounds
            pictureVisibility.path = UIBezierPath(roundedRect: translatedPicture, cornerRadius: radius).cgPath
            // Feather only the reflection. The separate picture mask stays fully opaque.
            if mirrors {
                let angle = min(CGFloat.pi, max(0, hingeAngle ?? .pi / 2))
                let projection = angle >= .pi ? 0 : sin(max(.pi / 2, angle))
                let closing = max(0, 1 - angle / (.pi / 2))
                let depth = 0.28 + 0.72 * projection
                // Once the mirror fills the pane, shorten only its trailing feather.
                let tail = 0.7 - 0.15 * projection - 0.23 * closing
                tabletopFade.locations = [0, 0.025, 0.065, 0.11, 0.16, 0.2, 1 - tail,
                                           1 - tail * 0.8, 1 - tail * 0.6, 1 - tail * 0.4, 1 - tail * 0.16, 1]
                    .map { NSNumber(value: Double($0)) }
                tabletopFade.frame = CGRect(x: 0, y: translatedPicture.maxY, width: bounds.width, height: bottom * depth)
                tabletopFade.opacity = Float(projection * projection * (3 - 2 * projection))
                layoutMirror(height: bottom * (0.28 + 1.22 * projection + 0.7 * closing),
                             openness: 1 - projection, sample: sample)
            } else {
                mirror.removeFromSuperlayer()
            }
            surroundingVisibility.mask = mirrors ? tabletopFade : nil
            configureFade(fade, before: top, pictureLength: visiblePicture.height, after: mirrors ? 0 : bottom)
            configureFade(horizontalFade, before: left, pictureLength: visiblePicture.width, after: right)
            layer.mask = reflects ? fade : nil
        }

        // Diffuse both ends of the mirror without washing out motion in the middle.
        private func layoutMirror(height: CGFloat, openness: CGFloat, sample: CGRect) {
            if mirror.superlayer == nil { layer.addSublayer(mirror) }
            mirror.frame = CGRect(x: sample.minX, y: tabletopFade.frame.minY, width: sample.width, height: height)
            mirror.contentsRect = mirrorCrop
            if sample.width < videoSize.width {
                mirrorEdges.frame = mirror.bounds
                mirror.mask = mirrorEdges
            } else {
                mirror.mask = nil
            }
            distantBlur.contentsRect = mirrorCrop
            distantBlur.frame = mirror.bounds
            let reach = tabletopFade.frame.height
            blurRamp.frame = CGRect(x: 0, y: height - reach, width: sample.width, height: reach)
            let softness = openness * 0.5
            blurRamp.colors = [CGFloat(1), 0.9, 0.38, 0, 0.12, 0.62, 1, 1]
                .map { UIColor.white.withAlphaComponent($0 + (1 - $0) * softness).cgColor }
        }

        private func configureReplica(
            _ view: VideoPreviewReplicaView, horizontal: Bool, edge: CGFloat,
            extent: CGFloat, pictureLength: CGFloat, enabled: Bool
        ) {
            view.replicaLayer.instanceCount = enabled && extent > 0 ? 2 : 1
            view.replicaLayer.instanceAlphaOffset = 0
            // Stretch only the reflected tile when a narrow picture has wider gutters.
            let scale = max(1, extent / max(1, pictureLength))
            let anchor = (horizontal ? videoSize.width : videoSize.height) / 2
            let translation = (1 + scale) * (edge - anchor)
            view.replicaLayer.instanceTransform = CATransform3DConcat(
                CATransform3DMakeScale(horizontal ? -scale : 1, horizontal ? 1 : -scale, 1),
                CATransform3DMakeTranslation(horizontal ? translation : 0, horizontal ? 0 : translation, 0)
            )
        }

        private func configureFade(_ gradient: CAGradientLayer, before: CGFloat, pictureLength: CGFloat, after: CGFloat) {
            let total = max(1, before + pictureLength + after)
            var locations: [CGFloat] = [0]
            var alphas: [CGFloat] = [before > 0 ? 0 : 1]
            for step in Self.fadeSteps.dropFirst() where before > 0 {
                locations.append(before * step / total)
                alphas.append(lightAppearance ? step : step * step)
            }
            locations.append((before + pictureLength) / total)
            alphas.append(1)
            for step in Self.fadeSteps.dropFirst() where after > 0 {
                locations.append((before + pictureLength + after * step) / total)
                alphas.append(lightAppearance ? 1 - step : (1 - step) * (1 - step))
            }
            gradient.locations = locations.map { NSNumber(value: Double($0)) }
            gradient.colors = alphas.map { UIColor.white.withAlphaComponent($0).cgColor }
        }
    }

    private final class VideoPreviewReplicaView: UIView {
        override class var layerClass: AnyClass { CAReplicatorLayer.self }
        var replicaLayer: CAReplicatorLayer { layer as! CAReplicatorLayer }
    }
    #endif

    var videoRect: CGRect? {
        zoom.videoRect(in: bounds, aspectRatio: aspectRatio, fitBounds: fitBounds,
                       activePicture: activePicture)
    }
    var activePictureRect: CGRect? {
        videoRect.map { VideoActivePictureGeometry.map(activePicture, into: $0).intersection(bounds) }
    }
    var sourceAspectRatio: Double? { aspectRatio }
}

/// Shares the rendered picture with a separately laid-out subtitle overlay,
/// without moving ordinary captions or assuming both views have the same origin.
@MainActor
@Observable
final class VideoSubtitleViewport {
    private(set) var videoRect: CGRect?
    private(set) var activePictureRect: CGRect?
    @ObservationIgnored private weak var videoView: VideoPresentationView?
    @ObservationIgnored private weak var subtitleView: UIView?
    @ObservationIgnored private var updateScheduled = false

    func attachVideoView(_ view: VideoPresentationView) {
        videoView = view
        scheduleUpdate()
    }

    func attachSubtitleView(_ view: UIView) {
        subtitleView = view
        scheduleUpdate()
    }

    func scheduleUpdate() {
        guard !updateScheduled else { return }
        updateScheduled = true
        // Representable updates/layout must not synchronously publish into
        // the SwiftUI graph that is currently placing these views.
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.updateScheduled = false
            let rect: CGRect?
            let activeRect: CGRect?
            if let videoView = self.videoView, let subtitleView = self.subtitleView,
               let window = videoView.window, subtitleView.window === window {
                rect = videoView.videoRect.map { videoView.convert($0, to: subtitleView) }
                activeRect = videoView.activePictureRect.map { videoView.convert($0, to: subtitleView) }
            } else {
                rect = nil
                activeRect = nil
            }
            if self.videoRect != rect { self.videoRect = rect }
            if self.activePictureRect != activeRect { self.activePictureRect = activeRect }
        }
    }
}
#endif
