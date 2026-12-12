#if os(tvOS)
import CoreModels
import CoreUI
import FeatureHomeCore
import FeaturePlayback
import FeatureSettings
import SwiftUI
import UIKit

struct NavigationRailFocusHost<Content: View>: UIViewControllerRepresentable {
    @Environment(\.self) private var environment
    @Environment(\.isEnabled) private var isEnabled
    var contentExitHeading: UIFocusHeading = .right
    var contentTopInset: CGFloat = 0
    let content: (NavigationRailFocusHostController) -> Content

    init(
        contentExitHeading: UIFocusHeading = .right,
        contentTopInset: CGFloat = 0,
        @ViewBuilder content: @escaping (NavigationRailFocusHostController) -> Content
    ) {
        self.contentExitHeading = contentExitHeading
        self.contentTopInset = contentTopInset
        self.content = content
    }

    func makeUIViewController(context: Context) -> NavigationRailFocusHostController {
        let controller = NavigationRailFocusHostController()
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: NavigationRailFocusHostController, context: Context) {
        let source = environment
        controller.contentExitHeading = contentExitHeading
        controller.contentTopInset = contentTopInset
        #if DEBUG
        controller.rootUpdateCount += 1
        #endif
        controller.rootView = AnyView(content(controller).transformEnvironment(\.self) { target in
            target.copyHostedPresentation(from: source)
            target.plozzNativeControlFocusRequest = { [weak controller] marker in
                guard let controller, let window = marker.window,
                      NavigationRailFocusHostController.containing(marker) === controller,
                      let system = UIFocusSystem.focusSystem(for: window),
                      let item = NavigationRowFocusRequester.target(for: marker, in: window) else { return false }
                return controller.requestFocus(to: item, using: system)
            }
            target.isEnabled = isEnabled
            target.plozzReducePanelGlass = source.plozzReducePanelGlass
            target.plozzHardwareTier = source.plozzHardwareTier
            target.plozzHDRDisplayActive = source.plozzHDRDisplayActive
            target.themeMusicController = source.themeMusicController
            target.themeMusicSettings = source.themeMusicSettings
            target.themeMusicAuthenticatedHTTPResolver = source.themeMusicAuthenticatedHTTPResolver
            target.themeMusicPreviewResolver = source.themeMusicPreviewResolver
            target.themeMusicPreviewController = source.themeMusicPreviewController
            target.themeMusicDetailAllowed = source.themeMusicDetailAllowed
            target.themeMusicAuthorization = source.themeMusicAuthorization
            target.detailPlaybackPreparation = source.detailPlaybackPreparation
            target.detailPlaybackPreparationAllowed = source.detailPlaybackPreparationAllowed
            target.seasonRequestContextID = source.seasonRequestContextID
            target.libraryPresentationLoader = source.libraryPresentationLoader
            target.profileSourceDestination = source.profileSourceDestination
            target.profileSourcePlaylists = source.profileSourcePlaylists
            target.profileSourceGuideStore = source.profileSourceGuideStore
            target.managedProviderSetupRouter = source.managedProviderSetupRouter
            target.profileUnlockAccount = source.profileUnlockAccount
            target[NavigationChromeModel.self] = source[NavigationChromeModel.self]
            target[ProfilesModel.self] = source[ProfilesModel.self]
            target[HeroTrailerController.self] = source[HeroTrailerController.self]
            target.heroTrailerPlayerFactory = source.heroTrailerPlayerFactory
            target[HeroBackgroundSettingsModel.self] = source[HeroBackgroundSettingsModel.self]
            target[HeroSettingsModel.self] = source[HeroSettingsModel.self]
            target[LibraryPresentationSettingsModel.self] = source[LibraryPresentationSettingsModel.self]
            target[ShareScanStatusModel.self] = source[ShareScanStatusModel.self]
            target[MusicPlayerSettingsModel.self] = source[MusicPlayerSettingsModel.self]
            target[UIDensitySettingsModel.self] = source[UIDensitySettingsModel.self]
            target[CardStyleSettingsModel.self] = source[CardStyleSettingsModel.self]
            target[WatchStatusIndicatorSettingsModel.self] = source[WatchStatusIndicatorSettingsModel.self]
            target[NavigationStyleSettingsModel.self] = source[NavigationStyleSettingsModel.self]
            target[TransparencyPreferenceModel.self] = source[TransparencyPreferenceModel.self]
            target[AppLanguageSettingsModel.self] = source[AppLanguageSettingsModel.self]
            target[LiveTVSettingsSources.self] = source[LiveTVSettingsSources.self]
            target[SubtitleStyleSettingsDestination.self] = source[SubtitleStyleSettingsDestination.self]
            target[GlassPerformanceModel.self] = source[GlassPerformanceModel.self]
            target[DisplayVeilModel.self] = source[DisplayVeilModel.self]
        })
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize, uiViewController: NavigationRailFocusHostController,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    static func dismantleUIViewController(
        _ controller: NavigationRailFocusHostController, coordinator: ()
    ) {
        controller.rootView = AnyView(EmptyView())
    }
}

final class NavigationRailFocusHostController: UIHostingController<AnyView> {
    var isNavigationFocused = false
    var contentExitHeading: UIFocusHeading = .right
    var contentTopInset: CGFloat = 0 {
        didSet { if oldValue != contentTopInset { updateContentSafeArea() } }
    }
    #if DEBUG
    var rootUpdateCount = 0
    #endif
    private weak var requestedFocus: (any UIFocusItem)?
    weak var directionalContentEntry: NavigationContentFocusRequester.RequestView?

    static func containing(_ view: UIView) -> NavigationRailFocusHostController? {
        var responder = view.next
        while let current = responder {
            if let owner = current as? NavigationRailFocusHostController { return owner }
            responder = current.next
        }
        return nil
    }

    init() {
        super.init(rootView: AnyView(EmptyView()))
    }

    @MainActor required dynamic init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override var preferredFocusEnvironments: [any UIFocusEnvironment] {
        requestedFocus.map { [$0] } ?? super.preferredFocusEnvironments
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateContentSafeArea()
    }

    private func updateContentSafeArea() {
        guard let view = viewIfLoaded else { return }
        let inheritedTop = view.safeAreaInsets.top - additionalSafeAreaInsets.top
        let additionalTop = max(0, contentTopInset - inheritedTop)
        if abs(additionalSafeAreaInsets.top - additionalTop) > 0.5 {
            additionalSafeAreaInsets.top = additionalTop
        }
    }

    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        // Leave content entry unresolved so the navigation handoff requests the
        // intended source, rather than letting geometry choose a different control.
        allowsFocusUpdate(heading: context.focusHeading) && super.shouldUpdateFocus(in: context)
    }

    func allowsFocusUpdate(heading: UIFocusHeading) -> Bool {
        guard isNavigationFocused, !heading.intersection(contentExitHeading).isEmpty else { return true }
        directionalContentEntry?.scheduleDirectionalEntry()
        return false
    }

    @discardableResult
    func requestFocus(to item: any UIFocusItem, using system: any NavigationFocusUpdating) -> Bool {
        // UIKit only honors requests from an environment containing current focus.
        // This owner contains both the rail and the destination's nested hosts.
        requestedFocus = item
        defer { requestedFocus = nil }
        system.requestFocusUpdate(to: self)
        system.updateFocusIfNeeded()
        return system.focusedItem === item
    }
}

@MainActor
protocol NavigationFocusUpdating: AnyObject {
    var focusedItem: (any UIFocusItem)? { get }
    func requestFocusUpdate(to environment: any UIFocusEnvironment)
    func updateFocusIfNeeded()
}

extension UIFocusSystem: NavigationFocusUpdating {}
#endif
