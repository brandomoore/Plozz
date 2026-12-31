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
#endif

/// Once the player takes the server grant, no copy of the resolved source may reuse it or extend
/// its lifetime.
@MainActor
final class HeroTrailerSession: Equatable {
    private var cleanup: (@Sendable () async -> Void)?

    init(_ cleanup: @escaping @Sendable () async -> Void) { self.cleanup = cleanup }

    func transfer() -> HeroTrailerSession? {
        guard let cleanup else { return nil }
        self.cleanup = nil
        return HeroTrailerSession(cleanup)
    }

    func release() async {
        guard let cleanup else { return }
        self.cleanup = nil
        // Even a cancelled lookup must finish releasing its grant before the next source is
        // tried.
        await Task { await cleanup() }.value
    }

    deinit {
        if let cleanup { Task { await cleanup() } }
    }

    nonisolated static func == (lhs: HeroTrailerSession, rhs: HeroTrailerSession) -> Bool { lhs === rhs }
}

public struct HeroTrailerSource: Sendable, Equatable {
    public let ownerItemID: String
    public let trailerItemID: String
    fileprivate let url: URL
    public let duration: TimeInterval
    fileprivate let session: HeroTrailerSession?
    public var isCacheable: Bool { session == nil }

    public init(
        ownerItemID: String,
        trailerItemID: String,
        url: URL,
        duration: TimeInterval
    ) {
        self.init(ownerItemID: ownerItemID, trailerItemID: trailerItemID, url: url, duration: duration, session: nil)
    }

    init(ownerItemID: String, trailerItemID: String, url: URL, duration: TimeInterval, session: HeroTrailerSession?) {
        self.ownerItemID = ownerItemID
        self.trailerItemID = trailerItemID
        self.url = url
        self.duration = duration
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
    public private(set) var activeSurfaceRole: HeroTrailerSurfaceRole? {
        didSet { player.preventsDisplaySleepDuringVideoPlayback = activeSurfaceRole == .fullScreen }
    }
    public private(set) var featuredOwnerID: UUID?
    public var isFeaturedReserved: Bool { featuredOwnerID != nil }
    public var isFullScreen: Bool { activeSurfaceRole == .fullScreen }
    @ObservationIgnored private var fullScreenSession: (id: UUID, role: HeroTrailerSurfaceRole, muted: Bool, returning: Bool)?
    public private(set) var duration: TimeInterval = 0
    #if canImport(UIKit)
    public private(set) var handoffImage: UIImage?
    #endif

    public let player = AVPlayer()
    #if canImport(UIKit)
    @ObservationIgnored fileprivate let surfaceView = HeroTrailerPlayerSurfaceView()
    @ObservationIgnored private weak var homeHost: HeroTrailerVideoLayer.HostView?
    @ObservationIgnored private weak var detailHost: HeroTrailerVideoLayer.HostView?
    @ObservationIgnored private weak var featuredHost: HeroTrailerVideoLayer.HostView?
    @ObservationIgnored private weak var fullScreenReturnHost: HeroTrailerVideoLayer.HostView?
    #endif

    private var endHandlerOwnerID: String?
    private var endHandler: (@MainActor () -> Void)?

    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    @ObservationIgnored private var currentSession: HeroTrailerSession?
    private var statusObservation: NSKeyValueObservation?
    private var hasStartedPlayback = false
    private var autoplayWhenReady = false
    private var requestedPaused = false
    @ObservationIgnored private var suspendedHeroPause: Bool?
    private var playbackOwners = Set<UUID>()
    public var isPlaybackSuppressed: Bool { !playbackOwners.isEmpty }
    private var captionSelectionTask: Task<Void, Never>?
    @ObservationIgnored private var videoOutput: AVPlayerItemVideoOutput?
    @ObservationIgnored let handoffRenderer = HeroTrailerFrameRenderer()
    @ObservationIgnored private var imageContext: CIContext?

    public init() {
        player.actionAtItemEnd = .pause
        player.volume = HeroBackgroundSettings.default.trailerVolume.gain
        player.appliesMediaSelectionCriteriaAutomatically = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        #if canImport(UIKit)
        surfaceView.playerLayer.player = player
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

    public static func resolvedDuration(of url: URL) async -> TimeInterval? {
        let asset = AVURLAsset(url: url)
        do {
            let seconds = try await asset.load(.duration).seconds
            return seconds.isFinite && seconds > 0 ? seconds : nil
        } catch {
            let failure = error as NSError
            let underlying = failure.userInfo[NSUnderlyingErrorKey] as? NSError
            HandoffDiagnostics.emit("trailer DURATION_FAILED code=\(failure.code) underlying=\(underlying?.code ?? 0)")
            return nil
        }
    }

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
        if currentItemID == itemID, player.currentItem != nil {
            player.isMuted = muted
            isMuted = muted
            return true
        }
        guard source.isCacheable || session != nil else { return false }

        stopPlayback(resetItem: false)
        activateSession()

        let item = AVPlayerItem(url: source.url)
        #if canImport(UIKit)
        let output = AVPlayerItemVideoOutput(
            pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String:
                    Int(kCVPixelFormatType_32BGRA)
            ]
        )
        item.add(output)
        videoOutput = output
        #endif
        player.isMuted = muted
        isMuted = muted
        hasStartedPlayback = false
        autoplayWhenReady = false
        requestedPaused = isPaused
        isReady = false
        duration = 0
        observeEnd(of: item)
        observeStatus(of: item)
        player.replaceCurrentItem(with: item)
        currentSession = session
        disableCaptions(on: item)

        playbackIdentity = (itemID, nil)
        HandoffDiagnostics.emit("trailer QUEUED item=\(HandoffDiagnostics.correlationID(itemID)) owner=\(HandoffDiagnostics.correlationID(endHandlerOwnerID))")
        PlozzLog.app.info("Hero trailer: queued item=\(itemID) muted=\(muted)")
        return true
    }

    public func startPrepared(featuredOwner: UUID? = nil) {
        guard !isPlaybackSuppressed, featuredOwnerID == featuredOwner else { return }
        autoplayWhenReady = true
        beginPlaybackIfReady()
    }

    public func waitUntilReady(itemID: String, timeout: Duration = .seconds(8)) async throws -> Bool {
        guard let item = player.currentItem else { return false }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while isShowing(itemID), player.currentItem === item {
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
        player.volume = volume.gain
    }

    public func setMuted(_ muted: Bool, featuredOwner: UUID? = nil) {
        guard featuredOwnerID == featuredOwner else { return }
        player.isMuted = muted
        isMuted = muted
    }

    public func toggleMuted() {
        setMuted(!isMuted)
    }

    #if canImport(UIKit)
    public func captureHandoffFrame() async {
        let capturedItem = player.currentItem
        let itemTime = player.currentTime()
        if let videoOutput,
           let pixelBuffer = videoOutput.copyPixelBuffer(
               forItemTime: itemTime,
               itemTimeForDisplay: nil
           ) {
            let image = CIImage(cvPixelBuffer: pixelBuffer)
            if let cgImage = await handoffRenderer.render(image) {
                guard player.currentItem === capturedItem else { return }
                handoffImage = UIImage(cgImage: cgImage)
                return
            }
        }

        guard let asset = capturedItem?.asset else {
            handoffImage = nil
            return
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(
            seconds: 0.05,
            preferredTimescale: 600
        )
        generator.requestedTimeToleranceAfter = CMTime(
            seconds: 0.05,
            preferredTimescale: 600
        )
        do {
            let generated = try await generator.image(at: itemTime)
            guard player.currentItem === capturedItem else { return }
            handoffImage = UIImage(cgImage: generated.image)
        } catch {
            guard player.currentItem === capturedItem else { return }
            PlozzLog.app.debug("Hero trailer handoff frame unavailable: \(String(describing: error))")
            handoffImage = nil
        }
    }

    private func decodedFrame() -> UIImage? {
        guard let videoOutput,
              let buffer = videoOutput.copyPixelBuffer(
                forItemTime: player.currentTime(), itemTimeForDisplay: nil
              ) else { return nil }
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
            player.pause()
        } else if hasStartedPlayback {
            player.play()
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
              !isPlaybackSuppressed, !isFeaturedReserved else { return nil }
        let id = UUID()
        #if canImport(UIKit)
        fullScreenReturnHost = surfaceView.superview as? HeroTrailerVideoLayer.HostView
        #endif
        fullScreenSession = (id, role, isMuted, false)
        activeSurfaceRole = .fullScreen
        #if canImport(UIKit)
        let frame = decodedFrame() ?? handoffImage
        handoffImage = frame
        (surfaceView.superview as? HeroTrailerVideoLayer.HostView)?.holdFrame(frame)
        #endif
        setMuted(false)
        requestedPaused = false
        applyPauseState()
        return id
    }

    #if canImport(UIKit)
    public func fullScreenSurface(id: UUID) -> UIView? {
        guard fullScreenSession?.id == id else { return nil }
        surfaceView.playerLayer.videoGravity = .resizeAspect
        return surfaceView
    }

    @discardableResult
    public func prepareFullScreenReturn(id: UUID) -> UIView? {
        guard fullScreenSession?.id == id, fullScreenSession?.returning == false else { return nil }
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
        surfaceView.playerLayer.videoGravity = .resizeAspectFill
        moveSurfaceToActiveHost()
        surfaceView.superview?.layoutIfNeeded()
        return cover
    }
    #endif

    public func endFullScreen(id: UUID) {
        guard let session = fullScreenSession, session.id == id else { return }
        fullScreenSession = nil
        activeSurfaceRole = session.role
        setMuted(session.muted)
        #if canImport(UIKit)
        surfaceView.transform = .identity
        surfaceView.playerLayer.videoGravity = .resizeAspectFill
        moveSurfaceToActiveHost()
        fullScreenReturnHost = nil
        #endif
        let position = player.currentTime().seconds
        if duration > 0, position.isFinite, position >= duration - 0.1 {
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
        guard let host, host.window != nil, host.controller === self,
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
        player.pause()
        captionSelectionTask?.cancel()
        captionSelectionTask = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failureObserver {
            NotificationCenter.default.removeObserver(failureObserver)
            self.failureObserver = nil
        }
        statusObservation?.invalidate()
        statusObservation = nil
        if resetItem {
            player.replaceCurrentItem(with: nil)
            currentSession = nil
            #if canImport(UIKit)
            surfaceView.playerLayer.player = player
            videoOutput = nil
            handoffImage = nil
            #endif
            isPlaying = false
            isReady = false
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
                  self?.player.currentItem === item else {
                return
            }
            item.select(nil, in: group)
        }
    }

    private func beginPlaybackIfReady() {
        guard autoplayWhenReady, isReady, !requestedPaused, !isPlaybackSuppressed, !hasStartedPlayback else { return }
        hasStartedPlayback = true
        isPlaying = true
        player.seek(to: .zero)
        player.play()
        HandoffDiagnostics.emit("trailer PLAY_REQUESTED item=\(HandoffDiagnostics.correlationID(currentItemID))")
    }

    private func finishAmbientPlayback() {
        let finishedItem = player.currentItem
        isPlaying = false
        endHandler?()
        // The end handler can replace the player item synchronously, so release only the
        // finished item’s grant.
        if currentSession != nil, player.currentItem === finishedItem {
            stopPlayback(resetItem: true)
        }
    }

    private func observeEnd(of item: AVPlayerItem) {
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self, weak item] _ in
            MainActor.assumeIsolated {
                guard let self, let item, self.player.currentItem === item else { return }
                guard !self.isFullScreen else { return }
                self.finishAmbientPlayback()
            }
        }
        failureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self, weak item] _ in
            MainActor.assumeIsolated {
                guard let self, let item, self.player.currentItem === item else { return }
                self.stop()
            }
        }
    }

    private func observeStatus(of item: AVPlayerItem) {
        statusObservation?.invalidate()
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    let seconds = item.duration.seconds
                    if seconds.isFinite, seconds > 0 { self.duration = seconds }
                    self.isReady = true
                    self.beginPlaybackIfReady()
                case .failed:
                    // Log only the error code because AVFoundation errors can
                    // contain the signed playback URL.
                    PlozzLog.app.error("Hero trailer: failed code=\((item.error as NSError?)?.code ?? 0)")
                    HandoffDiagnostics.emit("trailer FAILED item=\(HandoffDiagnostics.correlationID(self.currentItemID)) code=\((item.error as NSError?)?.code ?? 0)")
                    self.stop()
                default:
                    break
                }
            }
        }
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
fileprivate final class HeroTrailerPlayerSurfaceView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspectFill
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { nil }
}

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
