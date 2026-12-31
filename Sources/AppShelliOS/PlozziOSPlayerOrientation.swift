#if os(iOS)
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import FeaturePlayback
import Observation
import SwiftUI
import UIKit

@MainActor
public enum PlozziOSWindowOrientation {
    private static let owners = NSMapTable<UIWindow, PlozziOSOrientationHostingController>.weakToWeakObjects()

    public static func supportedOrientations(for window: UIWindow?) -> UIInterfaceOrientationMask {
        guard let window else { return .all }
        return owner(for: window)?.supportedInterfaceOrientations
            ?? browsingMask(for: window.traitCollection.userInterfaceIdiom, windowSize: window.bounds.size)
    }

    static func owner(for window: UIWindow) -> PlozziOSOrientationHostingController? {
        var controller = window.rootViewController
        var presentedPlayer: PlozziOSOrientationHostingController?
        while let current = controller {
            if let player = current as? PlozziOSOrientationHostingController, !player.isBeingDismissed {
                presentedPlayer = player
            }
            controller = current.presentedViewController
        }
        return presentedPlayer ?? owners.object(forKey: window)
    }

    static func browsingMask(for idiom: UIUserInterfaceIdiom, windowSize: CGSize = .zero) -> UIInterfaceOrientationMask {
        usesCompactPhonePolicy(idiom: idiom, windowSize: windowSize) ? .portrait : .all
    }

    static func usesCompactPhonePolicy(idiom: UIUserInterfaceIdiom, windowSize: CGSize) -> Bool {
        idiom == .phone && min(windowSize.width, windowSize.height) < 600
    }

    static func restoreOrientation(for window: UIWindow?) {
        guard let window, window.isKeyWindow,
              window.rootViewController?.presentedViewController == nil,
              let scene = window.windowScene, scene.activationState == .foregroundActive else { return }
        window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        let mask = supportedOrientations(for: window)
        guard let current = PlozziOSPlayerOrientation.mask(for: scene.effectiveGeometry.interfaceOrientation),
              mask.intersection(current).isEmpty else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
            PlozzLog.playback.error("Restoring browsing orientation failed: \(error.localizedDescription)")
        }
    }

    static func acquire(_ owner: PlozziOSOrientationHostingController, for window: UIWindow) {
        owners.setObject(owner, forKey: window)
    }

    @discardableResult
    static func release(_ owner: PlozziOSOrientationHostingController, for window: UIWindow) -> Bool {
        guard owners.object(forKey: window) === owner else { return false }
        owners.removeObject(forKey: window)
        return true
    }
}

@MainActor
@Observable
final class PlozziOSPlayerOrientation {
    private var savedPreference: PlaybackOrientation
    private var playerOverride: PlaybackOrientation?
    private var lockedMask: UIInterfaceOrientationMask?
    var isLocked: Bool { lockedMask != nil }
    var preference: PlaybackOrientation { playerOverride ?? savedPreference }
    private(set) var isPlaybackActive: Bool
    private(set) var hasGeometryRequestFailed = false
    private(set) var isAvailable = false
    private(set) var isRotatingIntoPlayback = false
    @ObservationIgnored weak var host: PlozziOSOrientationHostingController?
    @ObservationIgnored var close: () -> Void = {}
    fileprivate let slideTransition = PlozziOSPlayerSlideTransition()

    init(preference: PlaybackOrientation, isPlaybackActive: Bool = true) {
        self.savedPreference = preference
        self.isPlaybackActive = isPlaybackActive
    }

    var requestedMask: UIInterfaceOrientationMask {
        isPlaybackActive ? (lockedMask ?? Self.mask(for: preference)) : .portrait
    }

    var supportedMask: UIInterfaceOrientationMask { isAvailable ? requestedMask : .all }

    static func mask(for preference: PlaybackOrientation) -> UIInterfaceOrientationMask {
        switch preference {
        case .auto: .all
        case .landscape: .landscape
        case .portrait: .portrait
        case .landscapeLeft: .landscapeRight
        case .landscapeRight: .landscapeLeft
        }
    }

    static func mask(for orientation: UIInterfaceOrientation) -> UIInterfaceOrientationMask? {
        switch orientation {
        case .portrait: .portrait
        case .portraitUpsideDown: .portraitUpsideDown
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        default: nil
        }
    }

    static func supportsPreference(
        idiom: UIUserInterfaceIdiom,
        windowSize: CGSize, screenSize: CGSize
    ) -> Bool {
        guard PlozziOSWindowOrientation.usesCompactPhonePolicy(idiom: idiom, windowSize: windowSize) else { return false }
        guard windowSize.width > 0, windowSize.height > 0 else { return false }
        return abs(min(windowSize.width, windowSize.height) - min(screenSize.width, screenSize.height)) < 1
            && abs(max(windowSize.width, windowSize.height) - max(screenSize.width, screenSize.height)) < 1
    }

    static func opensForVersionChoice(
        _ request: PlozziOSPlaybackRequest,
        preference: PlaybackOrientation,
        versionSelectionMode: PlaybackVersionSelectionMode?,
        deviceOrientation: UIDeviceOrientation
    ) -> Bool {
        let item = request.item
        return !request.hasResolvedLinkSource
            && (versionSelectionMode == nil || versionSelectionMode == .askEveryTime)
            && !mask(for: preference).contains(.portrait)
            && !deviceOrientation.isLandscape
            && [.movie, .episode].contains(item.kind) && item.youTubeTrailerVideoID == nil
            && PlayerVersionSelection.versions(for: item).count != 1
    }

    func updatePreference(_ value: PlaybackOrientation) {
        guard savedPreference != value else { return }
        savedPreference = value
        playerOverride = nil
        host?.applyOrientation()
    }

    func toggleOrientationLock() {
        if isLocked {
            lockedMask = nil
            host?.applyOrientation()
            return
        }
        guard isPlaybackActive, isAvailable, let host,
              let current = host.viewIfLoaded?.window?.windowScene?.effectiveGeometry.interfaceOrientation,
              let mask = Self.mask(for: current) else { return }
        lockedMask = mask
        host.applyOrientation()
    }

    func rotateOrUnlock() {
        if isLocked {
            toggleOrientationLock()
            return
        }
        guard isPlaybackActive, isAvailable, let host,
              let current = host.viewIfLoaded?.window?.windowScene?.effectiveGeometry.interfaceOrientation,
              current.isPortrait || current.isLandscape else { return }
        if savedPreference == .auto {
            host.turnOnce(to: current.isLandscape ? .portrait : .landscape)
            return
        }
        if current.isLandscape {
            playerOverride = .portrait
        } else {
            playerOverride = savedPreference == .portrait ? .landscape : savedPreference
        }
        host.applyOrientation()
    }

    func beginPlayback() {
        guard !isPlaybackActive else { return }
        isPlaybackActive = true
        if isAvailable, !requestedMask.contains(.portrait),
           host?.viewIfLoaded?.window?.windowScene?.effectiveGeometry.interfaceOrientation.isPortrait == true {
            prepareLandscapeEntrance()
        }
        host?.applyOrientation()
    }

    fileprivate func prepareLandscapeEntrance() {
        isRotatingIntoPlayback = true
    }

    fileprivate func finishLandscapeEntrance() {
        isRotatingIntoPlayback = false
    }

    func updateAvailability(_ value: Bool) {
        guard isAvailable != value else { return }
        isAvailable = value
        if !value { finishLandscapeEntrance() }
        host?.applyOrientation()
    }

    func geometryRequestFailed(_ error: Error) {
        PlozzLog.playback.error("Player orientation request failed: \(error.localizedDescription)")
        hasGeometryRequestFailed = true
    }

    func clearGeometryFailure() {
        hasGeometryRequestFailed = false
    }
}

final class PlozziOSOrientationHostingController: UIHostingController<AnyView> {
    typealias GeometryRequest = @MainActor (
        UIWindowScene, UIInterfaceOrientationMask, @escaping @MainActor (Error) -> Void
    ) -> Void

    let orientation: PlozziOSPlayerOrientation
    private let ownsWindowOrientation: Bool
    private let requestGeometry: GeometryRequest
    private let currentInterfaceOrientation: @MainActor (UIWindowScene) -> UIInterfaceOrientation
    private weak var orientationWindow: UIWindow?
    var onInterfaceOrientationChange: ((UIInterfaceOrientation) -> Void)?
    private var reportedInterfaceOrientation: UIInterfaceOrientation?
    private var requestGeneration = 0
    private var hasAppeared = false
    private var geometryTask: Task<Void, Error>?
    private var landscapeDirection = PlozziOSLandscapeDirection()
    private var landscapeTarget: UIInterfaceOrientation?
    private var motionSuspended = false

    var tracksLandscapeMotion: Bool {
        guard let window = viewIfLoaded?.window else { return false }
        return hasAppeared && !motionSuspended && orientation.host === self
            && orientation.isAvailable && orientation.requestedMask == .landscape
            && window.isKeyWindow && PlozziOSWindowOrientation.owner(for: window) === self
            && window.windowScene?.activationState == .foregroundActive
    }

    init(
        rootView: AnyView, orientation: PlozziOSPlayerOrientation,
        ownsWindowOrientation: Bool = false,
        currentInterfaceOrientation: @escaping @MainActor (UIWindowScene) -> UIInterfaceOrientation = {
            $0.effectiveGeometry.interfaceOrientation
        },
        requestGeometry: @escaping GeometryRequest = { scene, mask, onError in
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask), errorHandler: onError)
        }
    ) {
        self.orientation = orientation
        self.ownsWindowOrientation = ownsWindowOrientation
        self.requestGeometry = requestGeometry
        self.currentInterfaceOrientation = currentInterfaceOrientation
        super.init(rootView: rootView)
        modalPresentationStyle = .fullScreen
        orientation.host = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(suspendLandscapeMotion),
            name: UIApplication.willResignActiveNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(resumeLandscapeMotion),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )
    }

    @MainActor required dynamic init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    #if canImport(SwiftUI, _version: 8.0.85)
    @available(iOS 27.1, *)
    override var preferredVerticalBarBehavior: UIVerticalBarBehavior {
        ownsWindowOrientation ? super.preferredVerticalBarBehavior : .disabled
    }
    #endif

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        if isBeingPresented, orientation.isPlaybackActive { return orientation.supportedMask }
        let requested = orientation.supportedMask
        guard !ownsWindowOrientation, !isBeingDismissed, hasPendingPresentation,
              let scene = (viewIfLoaded?.window ?? presentingViewController?.viewIfLoaded?.window)?.windowScene,
              let current = PlozziOSPlayerOrientation.mask(for: currentInterfaceOrientation(scene)) else {
            return requested
        }
        return requested.union(current)
    }

    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        if orientation.supportedMask == .landscapeLeft { return .landscapeLeft }
        if orientation.supportedMask == .landscapeRight { return .landscapeRight }
        if orientation.supportedMask == .landscape {
            switch UIDevice.current.orientation {
            case .landscapeLeft: return .landscapeRight
            case .landscapeRight: return .landscapeLeft
            default: break
            }
        }
        let current = presentingViewController?.view.window?.windowScene?.effectiveGeometry.interfaceOrientation
        if let current, let mask = PlozziOSPlayerOrientation.mask(for: current),
           !mask.intersection(orientation.supportedMask).isEmpty { return current }
        return orientation.supportedMask == .landscape ? .landscapeRight : .portrait
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        orientation.host = self
        hasAppeared = true
        refreshAvailability()
        applyOrientation()
        reportInterfaceOrientation()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        refreshAvailability()
        updateLandscapeMotion()
        reportInterfaceOrientation()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            self?.reportInterfaceOrientation()
        }
    }

    var acceptsLiveRotation: Bool {
        hasAppeared && orientation.isAvailable && !hasPendingPresentation && viewIfLoaded?.window?.isKeyWindow == true
            && viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive
    }

    private func reportInterfaceOrientation() {
        guard acceptsLiveRotation, let scene = view.window?.windowScene else { return }
        let current = scene.effectiveGeometry.interfaceOrientation
        guard current != reportedInterfaceOrientation else { return }
        reportedInterfaceOrientation = current
        Task { @MainActor [weak self, weak scene] in
            guard let self, self.hasAppeared, let scene,
                  scene.activationState == .foregroundActive,
                  scene.effectiveGeometry.interfaceOrientation == current else { return }
            self.onInterfaceOrientationChange?(current)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        PlozziOSLandscapeMotion.shared.stop(for: self)
        if isBeingDismissed || (!ownsWindowOrientation && presentingViewController == nil) { tearDown() }
    }

    func tearDown() {
        hasAppeared = false
        stopLandscapeMotion()
        requestGeneration += 1
        geometryTask?.cancel()
        geometryTask = nil
        if orientation.host === self {
            orientation.host = nil
        }
        releaseWindowOrientation()
    }

    func prepareForDismissal() {
        hasAppeared = false
        stopLandscapeMotion()
        requestGeneration += 1
        geometryTask?.cancel()
        geometryTask = nil
        if orientation.isAvailable, let window = viewIfLoaded?.window,
           view.bounds.width > view.bounds.height,
           PlozziOSWindowOrientation.browsingMask(
               for: window.traitCollection.userInterfaceIdiom, windowSize: window.bounds.size
           ) == .portrait {
            if !UIAccessibility.isReduceMotionEnabled, orientation.slideTransition.prepare(view) {
                transitioningDelegate = orientation.slideTransition
            } else {
                modalTransitionStyle = .crossDissolve
            }
        }
        invalidateOrientationPreferences()
    }

    private func releaseWindowOrientation() {
        guard let window = orientationWindow else { return }
        orientationWindow = nil
        guard PlozziOSWindowOrientation.release(self, for: window) else { return }
        window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        PlozziOSWindowOrientation.restoreOrientation(for: window)
    }

    private func refreshAvailability() {
        guard let window = view.window, window.windowScene != nil else { return }
        orientation.updateAvailability(PlozziOSPlayerOrientation.supportsPreference(
            idiom: traitCollection.userInterfaceIdiom,
            windowSize: window.bounds.size, screenSize: window.screen.bounds.size
        ))
    }

    func invalidateOrientationPreferences() {
        setNeedsUpdateOfSupportedInterfaceOrientations()
        presentingViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        if ownsWindowOrientation {
            viewIfLoaded?.window?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }

    fileprivate func turnOnce(to mask: UIInterfaceOrientationMask) {
        guard let scene = viewIfLoaded?.window?.windowScene else { return }
        orientation.clearGeometryFailure()
        requestGeometry(scene, mask) { [weak self] error in
            guard let self, self.orientation.host === self else { return }
            self.orientation.geometryRequestFailed(error)
        }
    }

    func applyOrientation() {
        requestGeneration += 1
        geometryTask?.cancel()
        geometryTask = nil
        if ownsWindowOrientation {
            if hasAppeared, orientation.isAvailable, let window = viewIfLoaded?.window {
                if orientationWindow !== window {
                    releaseWindowOrientation()
                    orientationWindow = window
                    PlozziOSWindowOrientation.acquire(self, for: window)
                }
            } else {
                releaseWindowOrientation()
            }
        }
        updateLandscapeMotion()
        invalidateOrientationPreferences()
        guard hasAppeared, orientation.isAvailable, let scene = view.window?.windowScene,
              scene.activationState == .foregroundActive else { return }
        let generation = requestGeneration
        geometryTask = Task { @MainActor [weak self] in
            let deadline = ContinuousClock.now + .seconds(3)
            var requests = 0
            var nextRequest = ContinuousClock.now
            defer {
                if self?.requestGeneration == generation { self?.geometryTask = nil }
            }
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
                guard let self, self.requestGeneration == generation, self.orientation.host === self,
                      self.hasAppeared, self.orientation.isAvailable,
                      self.viewIfLoaded?.window?.windowScene === scene,
                      scene.activationState == .foregroundActive else { return }
                let mask = self.geometryMask
                if let current = PlozziOSPlayerOrientation.mask(for: self.currentInterfaceOrientation(scene)),
                   !mask.intersection(current).isEmpty {
                    if self.orientation.isRotatingIntoPlayback {
                        // During rotation the host can have landscape
                        // bounds before its window does. Wait for both to
                        // agree.
                        guard self.transitionCoordinator == nil,
                              self.view.window?.bounds.size == self.view.bounds.size else { continue }
                        self.orientation.finishLandscapeEntrance()
                    }
                    self.orientation.clearGeometryFailure()
                    return
                }
                if let transition = self.transitionCoordinator ?? self.presentedViewController?.transitionCoordinator,
                   transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
                       guard let self, self.requestGeneration == generation, self.orientation.host === self else { return }
                       self.applyOrientation()
                   }) {
                    return
                }
                guard self.canRequestGeometry else { continue }
                guard requests == 0 || self.orientation.hasGeometryRequestFailed else { continue }
                guard requests < 3 else {
                    self.orientation.finishLandscapeEntrance()
                    return
                }
                guard ContinuousClock.now >= nextRequest else { continue }
                requests += 1
                nextRequest = .now + .milliseconds(200)
                self.orientation.clearGeometryFailure()
                self.invalidateOrientationPreferences()
                self.requestGeometry(scene, mask) { [weak self] error in
                    guard let self, self.requestGeneration == generation, self.orientation.host === self else { return }
                    self.orientation.geometryRequestFailed(error)
                }
            }
            PlozzLog.playback.error("Player orientation did not settle before the presentation deadline.")
            self?.orientation.finishLandscapeEntrance()
        }
    }

    private var canRequestGeometry: Bool {
        !hasPendingPresentation && transitionCoordinator == nil && viewIfLoaded?.window?.isKeyWindow == true
    }

    private var geometryMask: UIInterfaceOrientationMask {
        if orientation.supportedMask == .landscape,
           let landscapeTarget, let mask = PlozziOSPlayerOrientation.mask(for: landscapeTarget) {
            return mask
        }
        return orientation.supportedMask
    }

    func receiveLandscapeGravity(x: Double, y: Double, z: Double) {
        guard tracksLandscapeMotion, !hasPendingPresentation else {
            landscapeDirection = .init()
            return
        }
        guard let direction = landscapeDirection.update(x: x, y: y, z: z),
              landscapeTarget != direction else { return }
        landscapeTarget = direction
        applyOrientation()
    }

    private func updateLandscapeMotion() {
        if tracksLandscapeMotion {
            PlozziOSLandscapeMotion.shared.start(for: self)
        } else {
            stopLandscapeMotion()
        }
    }

    private func stopLandscapeMotion() {
        PlozziOSLandscapeMotion.shared.stop(for: self)
        landscapeDirection = .init()
        landscapeTarget = nil
    }

    @objc private func suspendLandscapeMotion() {
        motionSuspended = true
        stopLandscapeMotion()
        requestGeneration += 1
        geometryTask?.cancel()
        geometryTask = nil
    }

    @objc private func resumeLandscapeMotion() {
        motionSuspended = false
        applyOrientation()
    }

    private var hasPendingPresentation: Bool {
        var controller: UIViewController? = self
        while let current = controller {
            guard !current.isBeingPresented, !current.isBeingDismissed,
                  current.presentedViewController == nil else { return true }
            if let transition = current.transitionCoordinator,
               let from = transition.viewController(forKey: .from),
               let to = transition.viewController(forKey: .to), from !== to {
                return true
            }
            controller = current.parent
        }
        return false
    }

}

extension View {
    func plozziOSLivePlayerOrientation(
        isPresented: Bool, orientation: PlaybackOrientation, isActive: Bool = true
    ) -> some View {
        modifier(PlozziOSLiveOrientationModifier(
            isPresented: isPresented, preference: orientation, isActive: isActive
        ))
    }

    func plozziOSPlayerCover<Content: View>(
        item: Binding<PlozziOSPlaybackRequest?>,
        orientation: PlaybackOrientation,
        versionSelectionMode: PlaybackVersionSelectionMode?,
        @ViewBuilder content: @escaping (PlozziOSPlaybackRequest, PlozziOSPlayerOrientation) -> Content
    ) -> some View {
        background {
            PlozziOSPlayerPresentation(
                item: item,
                preference: UIDevice.current.userInterfaceIdiom == .phone ? orientation : .auto,
                versionSelectionMode: versionSelectionMode,
                content: content
            )
                .frame(width: 0, height: 0)
        }
    }
}

struct PlozziOSLiveRotationPolicy {
    enum Action: Equatable { case expand, returnToGuide }
    private(set) var automaticallyExpanded = false
    private(set) var awaitsUpright = false

    func effectivePreference(_ preference: PlaybackOrientation, isPresented: Bool, canExpand: Bool) -> PlaybackOrientation {
        if isPresented { return preference }
        return preference == .auto && canExpand && !awaitsUpright ? .auto : .portrait
    }

    mutating func interfaceChanged(
        _ interface: UIInterfaceOrientation, preference: PlaybackOrientation,
        isPresented: Bool, canExpand: Bool
    ) -> Action? {
        guard preference == .auto else { automaticallyExpanded = false; return nil }
        if interface.isLandscape, !isPresented, canExpand, !awaitsUpright {
            automaticallyExpanded = true
            return .expand
        }
        if interface == .portrait, isPresented, automaticallyExpanded {
            automaticallyExpanded = false
            return .returnToGuide
        }
        return nil
    }

    mutating func closed(interface: UIInterfaceOrientation, device: UIDeviceOrientation) {
        automaticallyExpanded = false
        awaitsUpright = device.isLandscape || (interface.isLandscape && device != .portrait)
    }

    mutating func deviceChanged(_ device: UIDeviceOrientation) {
        if device == .portrait { awaitsUpright = false }
    }

    mutating func cancelAutomaticReturn() {
        automaticallyExpanded = false
    }
}

private struct PlozziOSLiveOrientationModifier: ViewModifier {
    let isPresented: Bool
    let preference: PlaybackOrientation
    let isActive: Bool
    @State private var target: LiveChannelRotationTarget?

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(LiveChannelRotationTargetKey.self) { target = $0 }
            .overlay(alignment: .top) {
                if isActive, UIDevice.current.userInterfaceIdiom == .phone {
                    PlozziOSLiveOrientationOwner(isPresented: isPresented, preference: preference, target: target)
                        .allowsHitTesting(false)
                }
            }
    }
}

private struct PlozziOSLiveOrientationOwner: View {
    let isPresented: Bool
    let preference: PlaybackOrientation
    let target: LiveChannelRotationTarget?
    @State private var orientation: PlozziOSPlayerOrientation
    @State private var policy = PlozziOSLiveRotationPolicy()
    @Environment(\.scenePhase) private var scenePhase

    init(isPresented: Bool, preference: PlaybackOrientation, target: LiveChannelRotationTarget?) {
        self.isPresented = isPresented
        self.preference = preference
        self.target = target
        _orientation = State(initialValue: PlozziOSPlayerOrientation(
            preference: isPresented ? preference : .portrait
        ))
    }

    private var effectivePreference: PlaybackOrientation {
        policy.effectivePreference(preference, isPresented: isPresented, canExpand: target?.canExpand == true)
    }

    private var interfaceOrientation: UIInterfaceOrientation {
        orientation.host?.viewIfLoaded?.window?.windowScene?.effectiveGeometry.interfaceOrientation ?? .unknown
    }

    private func handleRotation(_ value: UIInterfaceOrientation) {
        guard scenePhase == .active, orientation.host?.acceptsLiveRotation == true, let target else { return }
        switch policy.interfaceChanged(value, preference: preference, isPresented: isPresented,
                                       canExpand: target.canExpand) {
        case .expand: target.expand()
        case .returnToGuide: target.returnToGuide()
        case nil: break
        }
    }

    var body: some View {
        PlozziOSLiveOrientationAttachment(orientation: orientation, onInterfaceOrientationChange: handleRotation)
            .frame(width: 0, height: 0)
            .onChange(of: effectivePreference, initial: true) { _, value in orientation.updatePreference(value) }
            .onChange(of: isPresented) { wasPresented, presented in
                if wasPresented, !presented {
                    policy.closed(interface: interfaceOrientation, device: UIDevice.current.orientation)
                }
            }
            .onChange(of: preference) { _, _ in policy.cancelAutomaticReturn() }
            .onChange(of: target) { _, target in
                if target == nil, !isPresented { policy.cancelAutomaticReturn() }
                handleRotation(interfaceOrientation)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
                policy.deviceChanged(UIDevice.current.orientation)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { orientation.host?.applyOrientation() }
            }
            .onAppear { UIDevice.current.beginGeneratingDeviceOrientationNotifications() }
            .onDisappear { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
    }
}

private struct PlozziOSLiveOrientationAttachment: UIViewControllerRepresentable {
    let orientation: PlozziOSPlayerOrientation
    let onInterfaceOrientationChange: (UIInterfaceOrientation) -> Void

    func makeUIViewController(context: Context) -> PlozziOSOrientationHostingController {
        PlozziOSOrientationHostingController(
            rootView: AnyView(Color.clear), orientation: orientation, ownsWindowOrientation: true
        )
    }

    func updateUIViewController(_ controller: PlozziOSOrientationHostingController, context: Context) {
        controller.onInterfaceOrientationChange = onInterfaceOrientationChange
    }

    static func dismantleUIViewController(_ controller: PlozziOSOrientationHostingController, coordinator: ()) {
        controller.tearDown()
    }
}

struct PlozziOSPlayerPresentation<Content: View>: UIViewControllerRepresentable {
    @Environment(PlozziOSAppModel.self) private var appModel: PlozziOSAppModel?
    @Environment(\.self) private var environment
    @Binding var item: PlozziOSPlaybackRequest?
    let preference: PlaybackOrientation
    let versionSelectionMode: PlaybackVersionSelectionMode?
    let content: (PlozziOSPlaybackRequest, PlozziOSPlayerOrientation) -> Content

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.onAppear = { [weak coordinator = context.coordinator] in coordinator?.reconcile() }
        context.coordinator.anchor = anchor
        return anchor
    }

    func updateUIViewController(_ controller: Anchor, context: Context) {
        let coordinator = context.coordinator
        coordinator.request = item
        coordinator.browsingIdentity = { [weak appModel] in
            guard let appModel, appModel.isActiveProfileAuthorized else { return nil }
            return appModel.externalPlaybackContext().identity
        }
        coordinator.preference = preference
        coordinator.versionSelectionMode = versionSelectionMode
        coordinator.makeContent = { request, orientation in
            AnyView(PresentationContent(request: request, orientation: orientation, content: content)
                .environment(\.self, environment))
        }
        coordinator.clearRequest = { id in
            if item?.id == id { item = nil }
        }
        coordinator.reconcile()
    }

    private struct PresentationContent: View {
        @Environment(\.scenePhase) private var scenePhase
        let request: PlozziOSPlaybackRequest
        let orientation: PlozziOSPlayerOrientation
        let content: (PlozziOSPlaybackRequest, PlozziOSPlayerOrientation) -> Content

        var body: some View {
            content(request, orientation)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { orientation.host?.applyOrientation() }
                }
        }
    }

    static func dismantleUIViewController(_ controller: Anchor, coordinator: Coordinator) {
        coordinator.request = nil
        coordinator.returnFrame?.removeFromSuperview()
        coordinator.browsingIdentity = { nil }
        coordinator.host?.tearDown()
        coordinator.host?.dismiss(animated: false)
        coordinator.host = nil
    }

    final class Anchor: UIViewController {
        var onAppear: (() -> Void)?
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onAppear?()
        }
    }

    @MainActor
    final class Coordinator {
        weak var anchor: Anchor?
        var host: PlozziOSOrientationHostingController?
        var request: PlozziOSPlaybackRequest?
        var presentedID: UUID?
        var preference: PlaybackOrientation = .auto
        var versionSelectionMode: PlaybackVersionSelectionMode? = .automatic
        var deviceOrientation: () -> UIDeviceOrientation = { UIDevice.current.orientation }
        var makeContent: ((PlozziOSPlaybackRequest, PlozziOSPlayerOrientation) -> AnyView)?
        var clearRequest: ((UUID) -> Void)?
        var browsingIdentity: () -> String? = { nil }
        weak var returnFrame: UIView?
        private var transitioning = false

        func close(_ id: UUID) {
            guard presentedID == id else { return }
            if request?.id == id { request = nil }
            clearRequest?(id)
            reconcile()
        }

        func reconcile() {
            guard !transitioning else { return }
            if let host {
                guard request?.id == presentedID else {
                    transitioning = true
                    if let transition = host.transitionCoordinator,
                       transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
                           self?.transitioning = false
                           self?.reconcile()
                       }) {
                        return
                    }
                    let window = host.viewIfLoaded?.window
                    host.prepareForDismissal()
                    host.dismiss(animated: true) { [weak self] in
                        host.tearDown()
                        guard let self else { return }
                        self.host = nil
                        self.presentedID = nil
                        self.transitioning = false
                        PlozziOSWindowOrientation.restoreOrientation(for: window)
                        self.reconcile()
                    }
                    return
                }
                if let request, let makeContent {
                    host.orientation.updatePreference(preference)
                    host.rootView = host.orientation.slideTransition.playerContent(makeContent(request, host.orientation))
                }
                return
            }
            guard let request, let makeContent, let anchor, anchor.view.window != nil else { return }
            var presenter: UIViewController = anchor
            while let parent = presenter.parent { presenter = parent }
            guard presenter.presentedViewController == nil, !presenter.isBeingDismissed else { return }
            returnFrame?.removeFromSuperview()
            let supportsPreference = presenter.view.window.map { window in
                PlozziOSPlayerOrientation.supportsPreference(
                    idiom: presenter.traitCollection.userInterfaceIdiom,
                    windowSize: window.bounds.size, screenSize: window.screen.bounds.size
                )
            } ?? false
            let choosesVersionFirst = supportsPreference && PlozziOSPlayerOrientation.opensForVersionChoice(
                request, preference: preference, versionSelectionMode: versionSelectionMode,
                deviceOrientation: deviceOrientation()
            )
            let orientation = PlozziOSPlayerOrientation(
                preference: preference, isPlaybackActive: !choosesVersionFirst
            )
            orientation.updateAvailability(supportsPreference)
            let rotating = supportsPreference && !orientation.supportedMask.contains(.portrait)
                && presenter.view.bounds.height > presenter.view.bounds.width
            if rotating { orientation.prepareLandscapeEntrance() }
            orientation.close = { [weak self] in self?.close(request.id) }
            let underlay = rotating ? presenter.view.snapshotView(afterScreenUpdates: false) : nil
            if supportsPreference, preference != .portrait, !UIAccessibility.isReduceMotionEnabled {
                returnFrame = orientation.slideTransition.preserveBrowsingFrame(
                    of: presenter.view, underlay: underlay, identity: { [weak self] in self?.browsingIdentity() }
                )
            }
            let host = PlozziOSOrientationHostingController(
                rootView: orientation.slideTransition.playerContent(makeContent(request, orientation)), orientation: orientation
            )
            self.host = host
            presentedID = request.id
            transitioning = true
            if let underlay {
                underlay.frame = presenter.view.bounds
                underlay.isUserInteractionEnabled = false
                underlay.accessibilityElementsHidden = true
                underlay.accessibilityIdentifier = "player-opening-underlay"
                presenter.view.addSubview(underlay)
            } else if rotating {
                PlozzLog.playback.error("Player opening could not preserve the portrait presentation.")
            }
            presenter.present(host, animated: true) { [weak self] in
                underlay?.removeFromSuperview()
                self?.transitioning = false
                self?.reconcile()
            }
        }
    }
}
#endif
