#if canImport(AVFoundation)
import AVFoundation
import CoreImage
import CoreModels
import CoreNetworking
import Foundation
import Observation
#if canImport(UIKit)
import UIKit
import SwiftUI
#else
import AppKit
#endif

/// Once the player takes the server grant, no copy of the resolved source may reuse it or extend
/// its lifetime.
@MainActor
package final class HeroTrailerSession {
    private var cleanup: (@Sendable () async -> Void)?

    package init(_ cleanup: @escaping @Sendable () async -> Void) { self.cleanup = cleanup }

    func transfer() -> HeroTrailerSession? {
        guard let cleanup else { return nil }
        self.cleanup = nil
        return HeroTrailerSession(cleanup)
    }

    package func release() async {
        guard let cleanup else { return }
        self.cleanup = nil
        // Even a cancelled lookup must finish releasing its grant before the next source is
        // tried.
        await Task { await cleanup() }.value
    }

    deinit {
        if let cleanup { Task { await cleanup() } }
    }
}

@MainActor
public protocol HeroTrailerPlayback: AnyObject {
    #if canImport(UIKit)
    var surface: UIView { get }
    func softwareFrame() -> CVPixelBuffer?
    func captureFrame() async -> CGImage?
    #else
    var surface: NSView { get }
    #endif
    var nativePlayer: AVPlayer? { get }
    var currentTime: TimeInterval { get }
    var duration: TimeInterval { get }
    var bufferedPosition: TimeInterval { get }
    var videoAspectRatio: Double? { get }
    var maximumSpeed: Double { get }
    var volume: Float { get set }
    var isFullScreen: Bool { get set }
    var isPaused: Bool { get }
    var isDrivingPostSeekPlayback: Bool { get }
    var hasFrame: Bool { get }
    var ended: Bool { get }
    var onChange: (@MainActor () -> Void)? { get set }
    var onFailure: (@MainActor () -> Void)? { get set }
    func prepare() async throws
    func play()
    func pause()
    func seek(to seconds: TimeInterval) async
    func setSpeed(_ speed: Double)
    func stop()
}

public struct HeroTrailerSource: Sendable {
    public let ownerItemID: String
    public let trailerItemID: String
    fileprivate let makePlayer: @MainActor @Sendable () -> any HeroTrailerPlayback
    public let duration: TimeInterval
    fileprivate let session: HeroTrailerSession?
    package var fallback: (@MainActor @Sendable () async -> HeroTrailerSource?)?
    public var isCacheable: Bool { session == nil && fallback == nil }

    package init(ownerItemID: String, trailerItemID: String, duration: TimeInterval, session: HeroTrailerSession?,
                 makePlayer: @escaping @MainActor @Sendable () -> any HeroTrailerPlayback) {
        self.ownerItemID = ownerItemID
        self.trailerItemID = trailerItemID
        self.makePlayer = makePlayer
        self.duration = duration.isFinite ? max(0, duration) : 0
        self.session = session
    }
}

public typealias HeroTrailerResolving = @Sendable (MediaItem) async -> HeroTrailerSource?

actor HeroTrailerFrameRenderer {
    private var context: CIContext?
    var contextIdentity: ObjectIdentifier? { context.map(ObjectIdentifier.init) }

    func render(_ image: CIImage) -> CGImage? {
        let context = context ?? CIContext(options: nil)
        self.context = context
        return context.createCGImage(image, from: image.extent)
    }
}

public enum HeroTrailerSurfaceRole: Sendable, Equatable {
    case home
    case detail
    case featured
    case fullScreen
}

@MainActor
@Observable
public final class HeroTrailerController {
    public var currentItemID: String? { playbackIdentity?.itemID }
    private var playbackIdentity: (itemID: String, detailItemID: String?)?
    public private(set) var isPlaying = false
    public private(set) var isReady = false
    public private(set) var isPaused = false
    #if canImport(UIKit)
    private var backgroundObserver: (any NSObjectProtocol)?
    #endif
    public private(set) var isMuted = true
    public private(set) var pauseStartedAt: Date?
    public private(set) var activeSurfaceRole: HeroTrailerSurfaceRole?
    public private(set) var featuredOwnerID: UUID?
    public var isFeaturedReserved: Bool { featuredOwnerID != nil }
    public var isFullScreen: Bool { activeSurfaceRole == .fullScreen }
    @ObservationIgnored private var fullScreenSession: (id: UUID, role: HeroTrailerSurfaceRole, muted: Bool, returning: Bool)?
    public private(set) var duration: TimeInterval = 0
    #if canImport(UIKit)
    public private(set) var handoffImage: UIImage?
    #endif

    @ObservationIgnored public private(set) var player: (any HeroTrailerPlayback)?
    public var currentTime: TimeInterval { player?.currentTime ?? 0 }
    @ObservationIgnored public private(set) var volume = HeroBackgroundSettings.default.trailerVolume.gain
    #if canImport(UIKit)
    @ObservationIgnored private weak var homeHost: HeroTrailerVideoLayer.HostView?
    @ObservationIgnored private weak var detailHost: HeroTrailerVideoLayer.HostView?
    @ObservationIgnored private weak var featuredHost: HeroTrailerVideoLayer.HostView?
    @ObservationIgnored private weak var fullScreenReturnHost: HeroTrailerVideoLayer.HostView?
    #endif

    private var endHandlerOwnerID: String?
    private var endHandler: (@MainActor () -> Void)?

    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var currentSession: HeroTrailerSession?
    private var hasStartedPlayback = false
    private var autoplayWhenReady = false
    private var requestedPaused = false
    @ObservationIgnored private var suspendedHeroPause: Bool?
    private var playbackOwners = Set<UUID>()
    public var isPlaybackSuppressed: Bool { !playbackOwners.isEmpty }
    private var captionSelectionTask: Task<Void, Never>?
    @ObservationIgnored private weak var observedItem: AVPlayerItem?
    @ObservationIgnored private var videoOutput: AVPlayerItemVideoOutput?
    @ObservationIgnored let handoffRenderer = HeroTrailerFrameRenderer()
    @ObservationIgnored private var imageContext: CIContext?

    public init() {
        #if canImport(UIKit)
        observeAppLifecycle()
        #endif
    }

    #if canImport(UIKit)
    /// `willResignActive` also fires while the hero is still visible under the notification
    /// shade or in the app switcher.
    private func observeAppLifecycle() {
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying || self.currentItemID != nil || self.isFeaturedReserved else {
                    return
                }
                self.stop()
            }
        }
    }
    #endif

    public func isShowing(_ itemID: String) -> Bool {
        currentItemID != nil && (currentItemID == itemID || playbackIdentity?.detailItemID == itemID)
    }

    public func claimSurface(_ role: HeroTrailerSurfaceRole, itemID: String) {
        guard !isFullScreen else { return }
        guard !isFeaturedReserved || role == .featured else { return }
        guard currentItemID == nil || isShowing(itemID) else { return }
        if activeSurfaceRole != role {
            HandoffDiagnostics.emit("trailer CLAIM role=\(role) item=\(HandoffDiagnostics.correlationID(itemID))")
        }
        activeSurfaceRole = role
        #if canImport(UIKit)
        moveSurfaceToActiveHost()
        #endif
    }

    public func isClaimed(by role: HeroTrailerSurfaceRole, itemID: String) -> Bool {
        activeSurfaceRole == role && isShowing(itemID)
    }

    public func showsVideo(on role: HeroTrailerSurfaceRole, itemID: String) -> Bool {
        isPlaying && isShowing(itemID) && (fullScreenSession?.role ?? activeSurfaceRole) == role
    }

    /// Transfer ownership before pushing detail because SwiftUI can run Home’s teardown before
    /// detail appears.
    public func handoffToDetail(itemID: String, destinationItemID: String? = nil) {
        guard isShowing(itemID), !isFeaturedReserved, !isFullScreen else { return }
        playbackIdentity?.detailItemID = destinationItemID
        HandoffDiagnostics.emit("trailer HANDOFF item=\(HandoffDiagnostics.correlationID(itemID)) destination=\(HandoffDiagnostics.correlationID(destinationItemID))")
        claimSurface(.detail, itemID: itemID)
        endHandlerOwnerID = nil
        endHandler = nil
        setPaused(false)
        startPrepared()
    }

    public func releaseSurface(_ role: HeroTrailerSurfaceRole) {
        guard !isFullScreen else { return }
        guard activeSurfaceRole == role else { return }
        activeSurfaceRole = nil
    }

    public func setEndHandler(
        ownerID: String,
        _ handler: @escaping @MainActor () -> Void
    ) {
        guard !isFeaturedReserved, !isFullScreen else { return }
        endHandlerOwnerID = ownerID
        endHandler = handler
    }

    public func clearEndHandler(ownerID: String) {
        guard !isFullScreen else { return }
        guard endHandlerOwnerID == ownerID else { return }
        endHandlerOwnerID = nil
        endHandler = nil
    }

    public func play(itemID: String, source: HeroTrailerSource, muted: Bool, featuredOwner: UUID? = nil) {
        guard prepare(itemID: itemID, source: source, muted: muted, featuredOwner: featuredOwner) else { return }
        autoplayWhenReady = true
        beginPlaybackIfReady()
    }

    @discardableResult
    public func prepare(itemID: String, source: HeroTrailerSource, muted: Bool, featuredOwner: UUID? = nil) -> Bool {
        let session = source.session?.transfer()
        guard !isFullScreen, !isPlaybackSuppressed, featuredOwnerID == featuredOwner else { return false }
        if currentItemID == itemID, player != nil {
            setMuted(muted, featuredOwner: featuredOwner)
            return true
        }
        guard source.session == nil || session != nil else { return false }

        stopPlayback(resetItem: false)
        activateSession()

        setMuted(muted, featuredOwner: featuredOwner)
        requestedPaused = isPaused
        playbackIdentity = (itemID, nil)
        let first = install(source, session: session)
        preparation = Task { [weak self] in
            var candidate = source
            var playback = first
            var grant = session
            while !Task.isCancelled {
                do {
                    try await playback.prepare()
                    guard !Task.isCancelled, let self, self.player === playback else { return }
                    self.isReady = true
                    self.updatePlayback(playback)
                    self.beginPlaybackIfReady()
                    return
                } catch {
                    guard !Task.isCancelled, self?.player === playback else { return }
                    PlozzLog.app.error("Hero trailer: preparation failed code=\((error as NSError).code)")
                    guard let fallback = candidate.fallback else { self?.stop(); return }
                    playback.stop()
                    await grant?.release()
                    guard !Task.isCancelled, self?.player === playback else { return }
                    let next = await fallback()
                    guard !Task.isCancelled, let self, self.player === playback else { return }
                    guard let next else { self.stop(); return }
                    candidate = next
                    grant = next.session?.transfer()
                    playback = self.install(next, session: grant)
                }
            }
        }
        HandoffDiagnostics.emit("trailer QUEUED item=\(HandoffDiagnostics.correlationID(itemID)) owner=\(HandoffDiagnostics.correlationID(endHandlerOwnerID))")
        PlozzLog.app.info("Hero trailer: queued item=\(itemID) muted=\(muted)")
        return true
    }

    private func install(_ source: HeroTrailerSource, session: HeroTrailerSession?) -> any HeroTrailerPlayback {
        let playback = source.makePlayer()
        player = playback
        playback.volume = isMuted ? 0 : volume
        duration = source.duration
        currentSession = session
        playback.onChange = { [weak self, weak playback] in
            guard let self, let playback, self.player === playback, self.isReady else { return }
            self.updatePlayback(playback)
        }
        playback.onFailure = { [weak self, weak playback] in
            guard let self, let playback, self.player === playback, self.isReady else { return }
            PlozzLog.app.error("Hero trailer: engine playback failed")
            self.stop()
        }
        return playback
    }

    public func startPrepared(featuredOwner: UUID? = nil) {
        guard !isPlaybackSuppressed, featuredOwnerID == featuredOwner else { return }
        autoplayWhenReady = true
        beginPlaybackIfReady()
    }

    public func waitUntilReady(itemID: String, timeout: Duration = .seconds(8)) async throws -> Bool {
        guard let pending = preparation else { return false }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while isShowing(itemID), preparation == pending {
            try Task.checkCancellation()
            if isReady { return true }
            if ContinuousClock.now >= deadline {
                HandoffDiagnostics.emit("trailer STARTUP_TIMEOUT item=\(HandoffDiagnostics.correlationID(itemID))")
                PlozzLog.app.error("Hero trailer: preparation timed out")
                stop(ifShowing: itemID)
                return false
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    public func updateVolume(_ volume: AmbientVolume) {
        self.volume = volume.gain
        if !isMuted { player?.volume = volume.gain }
    }

    public func setMuted(_ muted: Bool, featuredOwner: UUID? = nil) {
        guard featuredOwnerID == featuredOwner else { return }
        player?.volume = muted ? 0 : volume
        isMuted = muted
    }

    public func toggleMuted() {
        setMuted(!isMuted)
    }

    #if canImport(UIKit)
    public func captureHandoffFrame() async {
        guard let player else { return }
        let image: CGImage?
        if let buffer = frameBuffer() {
            image = await handoffRenderer.render(CIImage(cvPixelBuffer: buffer))
        } else {
            image = await player.captureFrame()
        }
        guard self.player === player, let image else { return }
        handoffImage = UIImage(cgImage: image)
    }

    private func frameBuffer() -> CVPixelBuffer? {
        if let native = player?.nativePlayer {
            return videoOutput?.copyPixelBuffer(forItemTime: native.currentTime(), itemTimeForDisplay: nil)
        }
        return player?.softwareFrame()
    }

    private func decodedFrame() -> UIImage? {
        guard let buffer = frameBuffer() else { return nil }
        let image = CIImage(cvPixelBuffer: buffer)
        let context = imageContext ?? CIContext(options: nil)
        imageContext = context
        return context.createCGImage(image, from: image.extent).map { UIImage(cgImage: $0) }
    }
    #endif

    public func setPaused(
        _ paused: Bool,
        surfaceRole: HeroTrailerSurfaceRole? = nil,
        featuredOwner: UUID? = nil
    ) {
        guard !isFullScreen else { return }
        if isFeaturedReserved, featuredOwner == nil {
            suspendedHeroPause = paused
            return
        }
        guard featuredOwnerID == featuredOwner else { return }
        if let surfaceRole, let activeSurfaceRole, surfaceRole != activeSurfaceRole { return }
        requestedPaused = paused
        applyPauseState()
    }

    public func suspendForPlayback(owner: UUID) {
        guard playbackOwners.insert(owner).inserted else { return }
        if isFullScreen { stop() }
        applyPauseState()
    }

    public func resumeAfterPlayback(owner: UUID) {
        guard playbackOwners.remove(owner) != nil else { return }
        applyPauseState()
    }

    private func applyPauseState() {
        let paused = requestedPaused || isPlaybackSuppressed
        if paused {
            if !isPaused { pauseStartedAt = .now }
            isPaused = true
        } else {
            isPaused = false
            pauseStartedAt = nil
        }
        guard currentItemID != nil else { return }
        if paused {
            player?.pause()
        } else if hasStartedPlayback {
            player?.play()
        } else {
            beginPlaybackIfReady()
        }
    }

    public func stop() {
        fullScreenSession = nil
        #if canImport(UIKit)
        fullScreenReturnHost = nil
        #endif
        featuredOwnerID = nil
        suspendedHeroPause = nil
        guard isPlaying || currentItemID != nil else { return }
        HandoffDiagnostics.emit("trailer STOP item=\(HandoffDiagnostics.correlationID(currentItemID)) owner=\(HandoffDiagnostics.correlationID(endHandlerOwnerID))")
        stopPlayback(resetItem: true)
        PlozzLog.app.info("Hero trailer: stopped")
    }

    public func stopHero(ifShowing itemID: String? = nil) {
        guard !isFullScreen, !isFeaturedReserved, activeSurfaceRole != .detail else { return }
        if let itemID, !isShowing(itemID) { return }
        stop()
    }

    public func reserveFeaturedSurface(owner: UUID) -> Bool {
        guard !isFullScreen, !isPlaybackSuppressed, activeSurfaceRole != .detail else { return false }
        if featuredOwnerID == owner { return true }
        let heroPause = suspendedHeroPause ?? requestedPaused
        stop()
        endHandlerOwnerID = nil
        endHandler = nil
        featuredOwnerID = owner
        suspendedHeroPause = heroPause
        setPaused(false, featuredOwner: owner)
        return true
    }

    public func releaseFeaturedSurface(owner: UUID) {
        guard featuredOwnerID == owner else { return }
        let heroPause = suspendedHeroPause ?? false
        stop()
        setPaused(heroPause)
    }

    public func stop(ifShowing itemID: String, ownedBy ownerID: String? = nil) {
        guard !isFullScreen else { return }
        guard isShowing(itemID) else { return }
        if let ownerID, ownerID != endHandlerOwnerID { return }
        stop()
    }

    public func beginFullScreen(itemID: String, from role: HeroTrailerSurfaceRole) -> UUID? {
        guard role == .home || role == .detail,
              isClaimed(by: role, itemID: itemID), isPlaying, isReady,
              !isPlaybackSuppressed, !isFeaturedReserved, let player else { return nil }
        let id = UUID()
        #if canImport(UIKit)
        fullScreenReturnHost = player.surface.superview as? HeroTrailerVideoLayer.HostView
        #endif
        fullScreenSession = (id, role, isMuted, false)
        activeSurfaceRole = .fullScreen
        #if canImport(UIKit)
        let frame = decodedFrame() ?? handoffImage
        handoffImage = frame
        fullScreenReturnHost?.holdFrame(frame)
        #endif
        setMuted(false)
        requestedPaused = false
        applyPauseState()
        return id
    }

    #if canImport(UIKit)
    public func fullScreenPlayback(id: UUID) -> (any HeroTrailerPlayback)? {
        guard fullScreenSession?.id == id, let player else { return nil }
        player.isFullScreen = true
        return player
    }

    @discardableResult
    public func prepareFullScreenReturn(id: UUID) -> UIView? {
        guard fullScreenSession?.id == id, fullScreenSession?.returning == false, let player else { return nil }
        let surfaceView = player.surface
        fullScreenSession?.returning = true
        let frame = decodedFrame() ?? handoffImage
        handoffImage = frame
        let cover = UIImageView(image: frame)
        cover.accessibilityIdentifier = "trailer-fullscreen-return-cover"
        cover.isAccessibilityElement = false
        cover.isUserInteractionEnabled = false
        cover.backgroundColor = .black
        cover.contentMode = .scaleAspectFit
        cover.clipsToBounds = true
        cover.bounds = surfaceView.bounds
        cover.center = surfaceView.center
        cover.transform = surfaceView.transform
        cover.autoresizingMask = surfaceView.autoresizingMask
        surfaceView.superview?.insertSubview(cover, aboveSubview: surfaceView)
        surfaceView.transform = .identity
        player.isFullScreen = false
        moveSurfaceToActiveHost()
        surfaceView.superview?.layoutIfNeeded()
        return cover
    }
    #endif

    public func endFullScreen(id: UUID) {
        guard let session = fullScreenSession, session.id == id, let player else { return }
        fullScreenSession = nil
        activeSurfaceRole = session.role
        setMuted(session.muted)
        #if canImport(UIKit)
        player.surface.transform = .identity
        player.isFullScreen = false
        player.setSpeed(1)
        moveSurfaceToActiveHost()
        fullScreenReturnHost = nil
        #endif
        if player.ended || (duration > 0 && currentTime >= duration - 0.1) {
            finishAmbientPlayback()
        } else {
            requestedPaused = false
            applyPauseState()
        }
    }

    #if canImport(UIKit)
    fileprivate func registerHost(_ host: HeroTrailerVideoLayer.HostView, role: HeroTrailerSurfaceRole) {
        guard host.window != nil else { return }
        switch role {
        case .home: homeHost = host
        case .detail: detailHost = host
        case .featured: featuredHost = host
        case .fullScreen: return
        }
        moveSurfaceToActiveHost()
    }

    private func moveSurfaceToActiveHost() {
        let role = fullScreenSession?.returning == true ? fullScreenSession?.role : activeSurfaceRole
        var host: HeroTrailerVideoLayer.HostView?
        switch role {
        case .home: host = homeHost
        case .detail: host = detailHost
        case .featured: host = featuredHost
        case .fullScreen: return
        case nil: host = nil
        }
        // SwiftUI can register a temporary host during fullscreen playback, so return to
        // the original host if it is still mounted.
        if let returnHost = fullScreenReturnHost,
           returnHost.window != nil, returnHost.controller === self, returnHost.role == role {
            host = returnHost
            switch role {
            case .home: homeHost = returnHost
            case .detail: detailHost = returnHost
            default: break
            }
        }
        guard let surfaceView = player?.surface, let host, host.window != nil, host.controller === self,
              host.role == role, surfaceView.superview !== host else { return }
        let frame = decodedFrame() ?? handoffImage
        (surfaceView.superview as? HeroTrailerVideoLayer.HostView)?.holdFrame(frame)
        host.holdFrame(frame)
        HandoffDiagnostics.emit("trailer RENDER role=\(String(describing: role)) item=\(HandoffDiagnostics.correlationID(currentItemID))")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surfaceView.removeFromSuperview()
        host.addSubview(surfaceView)
        surfaceView.frame = host.bounds
        surfaceView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        CATransaction.commit()
    }
    #endif

    private func stopPlayback(resetItem: Bool) {
        hasStartedPlayback = false
        autoplayWhenReady = false
        preparation?.cancel()
        preparation = nil
        captionSelectionTask?.cancel()
        captionSelectionTask = nil
        observedItem = nil
        player?.stop()
        player?.surface.removeFromSuperview()
        player = nil
        currentSession = nil
        videoOutput = nil
        #if canImport(UIKit)
        handoffImage = nil
        #endif
        isPlaying = false
        isReady = false
        if resetItem {
            requestedPaused = false
            isPaused = isPlaybackSuppressed
            pauseStartedAt = isPaused ? (pauseStartedAt ?? .now) : nil
            playbackIdentity = nil
            activeSurfaceRole = nil
            duration = 0
        }
    }

    private func disableCaptions(on item: AVPlayerItem) {
        captionSelectionTask = Task { @MainActor [weak self, weak item] in
            guard let item,
                  let group = try? await item.asset.loadMediaSelectionGroup(
                    for: .legible
                  ),
                  !Task.isCancelled,
                  self?.player?.nativePlayer?.currentItem === item else {
                return
            }
            item.select(nil, in: group)
        }
    }

    private func beginPlaybackIfReady() {
        guard autoplayWhenReady, isReady, !requestedPaused, !isPlaybackSuppressed, !hasStartedPlayback,
              let player else { return }
        hasStartedPlayback = true
        player.play()
        updatePlayback(player)
        HandoffDiagnostics.emit("trailer PLAY_REQUESTED item=\(HandoffDiagnostics.correlationID(currentItemID))")
    }

    private func finishAmbientPlayback() {
        let finishedItem = player
        isPlaying = false
        endHandler?()
        if player === finishedItem {
            stopPlayback(resetItem: true)
        }
    }

    private func updatePlayback(_ playback: any HeroTrailerPlayback) {
        if playback.ended {
            if !isFullScreen { finishAmbientPlayback() }
            return
        }
        if playback.duration.isFinite, playback.duration > 0, duration != playback.duration {
            duration = playback.duration
        }
        if let item = playback.nativePlayer?.currentItem, observedItem !== item {
            observedItem = item
            disableCaptions(on: item)
            #if canImport(UIKit)
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
            item.add(output)
            videoOutput = output
            #endif
        }
        if hasStartedPlayback, playback.hasFrame, !isPlaying { isPlaying = true }
    }

    private func activateSession() {
        #if !os(macOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            PlozzLog.app.error("Hero trailer: audio session activation failed error=\(String(describing: error))")
        }
        #endif
    }
}

#if canImport(UIKit)
public struct HeroTrailerVideoLayer: UIViewRepresentable {
    private let controller: HeroTrailerController
    private let role: HeroTrailerSurfaceRole

    public init(
        controller: HeroTrailerController,
        role: HeroTrailerSurfaceRole
    ) {
        self.controller = controller
        self.role = role
    }

    public func makeUIView(context: Context) -> HostView {
        let host = HostView()
        attach(to: host)
        return host
    }

    public func updateUIView(_ uiView: HostView, context: Context) {
        attach(to: uiView)
    }

    private func attach(to host: HostView) {
        host.controller = controller
        host.role = role
        controller.registerHost(host, role: role)
    }

    public final class HostView: UIView {
        fileprivate weak var controller: HeroTrailerController?
        fileprivate var role: HeroTrailerSurfaceRole = .home
        private let heldFrame = UIImageView()

        public override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            heldFrame.contentMode = .scaleAspectFill
            heldFrame.clipsToBounds = true
            addSubview(heldFrame)
        }

        required init?(coder: NSCoder) { nil }

        fileprivate func holdFrame(_ image: UIImage?) {
            heldFrame.image = image
        }

        public override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { controller?.registerHost(self, role: role) }
        }

        public override func layoutSubviews() {
            super.layoutSubviews()
            subviews.forEach { $0.frame = bounds }
        }
    }
}
#endif
#endif
