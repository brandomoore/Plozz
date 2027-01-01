#if os(tvOS)
import CoreModels
import CoreUI
import FeatureHome
import FeatureProfiles
import SwiftUI
import UIKit

enum NavigationChromeMotion {
    static let distance: CGFloat = 12
    static let animation: Animation = .easeInOut(duration: 0.22)
}

enum TopBarNavigationMetrics {
    static let maximumWidthFraction: CGFloat = 0.75
    static let topMargin: CGFloat = 40
    static let contentHeight: CGFloat = 36
    static let itemPadding: CGFloat = 8
    static let panelInset: CGFloat = 8
    static let itemSpacing: CGFloat = 8
    static let itemHeight = contentHeight + 2 * itemPadding
    static let panelHeight = itemHeight + 2 * panelInset
    static let panelRadius = panelHeight / 2
    static let foregroundTop = topMargin + panelHeight + 16
}

struct TopBarNavigation: View {
    let destinations: [NavigationRailDestination]
    @Binding var selection: NavigationRailDestination
    let preventsAccidentalExit: Bool
    let content: (NavigationRailDestination, Bool) -> AnyView
    let label: (NavigationRailDestination) -> AnyView
    var profile: Profile?
    var onOpenProfileSwitcher: (() -> Void)?
    var chrome: NavigationChromeModel?
    var pinsSettings = true
    var preloadsLiveTV = false
    var waitForLiveTVPreload: @MainActor () async throws -> Void = {}
    @State private var fallbackChrome = NavigationChromeModel()
    @Environment(\.navigationStartupFocusAllowed) private var startupFocusAllowed

    var body: some View {
        let chrome = chrome ?? fallbackChrome
        return GeometryReader { geometry in
            NavigationRailFocusHost(
                contentExitHeading: .down,
                contentTopInset: TopBarNavigationMetrics.foregroundTop
            ) { owner in
                TopBarNavigationContent(
                    destinations: destinations, selection: $selection,
                    preventsAccidentalExit: preventsAccidentalExit,
                    content: content, label: label,
                    profile: profile, onOpenProfileSwitcher: onOpenProfileSwitcher,
                    chrome: chrome, safeAreaInsets: geometry.safeAreaInsets,
                    maximumBarWidth: geometry.size.width * TopBarNavigationMetrics.maximumWidthFraction,
                    pinsSettings: pinsSettings,
                    preloadsLiveTV: preloadsLiveTV,
                    waitForLiveTVPreload: waitForLiveTVPreload,
                    startupFocusAllowed: startupFocusAllowed,
                    onNavigationFocusChanged: { [weak owner] in owner?.isNavigationFocused = $0 }
                )
            }
            .ignoresSafeArea()
        }
        .accessibilityElement(children: .contain)
        .environment(chrome)
    }
}

private struct TopBarNavigationContent: View {
    let destinations: [NavigationRailDestination]
    @Binding var selection: NavigationRailDestination
    let preventsAccidentalExit: Bool
    let content: (NavigationRailDestination, Bool) -> AnyView
    let label: (NavigationRailDestination) -> AnyView
    let profile: Profile?
    let onOpenProfileSwitcher: (() -> Void)?
    let chrome: NavigationChromeModel
    let safeAreaInsets: EdgeInsets
    let maximumBarWidth: CGFloat
    let pinsSettings: Bool
    let preloadsLiveTV: Bool
    let waitForLiveTVPreload: @MainActor () async throws -> Void
    let startupFocusAllowed: Bool
    let onNavigationFocusChanged: (Bool) -> Void

    @Namespace private var focusScope
    @State private var isNavigating = true
    @State private var navigationHasFocus = false
    @State private var hasEnteredContent = false
    @State private var navigationRequest: Int? = 0
    @State private var navigationGeneration = 0
    @State private var contentRequest: UInt64?
    @State private var contentGeneration: UInt64 = 0
    @State private var hasStarted = false
    @State private var isStartupEntry = true
    @State private var returnFocus = NavigationContentFocusRequester.ReturnFocus()
    @State private var destinationFocus = NavigationDestinationFocusHandoff()
    @State private var scroll = TopNavigationScroll()
    @Environment(\.isEnabled) private var isEnabled
    private var contentInsets: EdgeInsets {
        EdgeInsets(
            top: chrome.isChromeHidden && current != .settings
                ? 0 : TopBarNavigationMetrics.topMargin + TopBarNavigationMetrics.panelHeight,
            leading: safeAreaInsets.leading + PlozzTheme.Metrics.screenPadding,
            bottom: 0,
            trailing: safeAreaInsets.trailing + PlozzTheme.Metrics.screenPadding
        )
    }

    private var current: NavigationRailDestination {
        selection == .settings ? .settings : NavigationRailPlan.resolvedSelection(selection, destinations: destinations)
    }

    private var isShellActive: Bool {
        isEnabled && (selection == .settings || destinations.contains(selection))
    }

    var body: some View {
        let holdsPageFocus = destinationFocus.isWaiting || (isNavigating && contentRequest == nil && !hasEnteredContent)
        ZStack(alignment: .top) {
            pages
                .allowsHitTesting(current != .liveTV || !holdsPageFocus)
                .accessibilityHidden(current == .liveTV && holdsPageFocus)
                .background {
                    NavigationContentFocusRequester(
                        request: contentRequest, onCompleted: contentFocused,
                        returnFocus: returnFocus, restoresPreviousFocus: true,
                        onDirectionalEntry: isShellActive && isNavigating
                            && !chrome.isChromeHidden && !chrome.transitionSuppressesFocus
                            ? { enterContent(current) } : nil,
                        isStartupRequest: isStartupEntry && startupFocusAllowed,
                        onStartupCancelled: {
                            isStartupEntry = false
                            destinationFocus.cancel()
                        }
                    )
                    .padding(.top, TopBarNavigationMetrics.foregroundTop)
                }
                .background {
                    NavigationDestinationPresentationAnchor(
                        destination: current, request: destinationFocus.request,
                        onPresented: destinationPresented
                    )
                }
                .disabled(current != .liveTV && holdsPageFocus)
                .environment(\.plozzTopNavigationContentInsets, contentInsets)
                .environment(\.plozzTopNavigationScroll, scroll)
            TopBarNavigationBar(
                destinations: destinations, current: current,
                profile: profile, onOpenProfileSwitcher: onOpenProfileSwitcher,
                pinsSettings: pinsSettings,
                isNavigating: isNavigating, isShellActive: isShellActive,
                focusScope: focusScope,
                navigationRequest: navigationRequest,
                onEnter: enterContent,
                onFocusPresenceChanged: navigationFocusChanged,
                onNavigationFocused: { request in
                    if navigationRequest == request { navigationRequest = nil }
                },
                label: label
            )
                .frame(maxWidth: maximumBarWidth)
                .padding(.leading, contentInsets.leading)
                .padding(.trailing, contentInsets.trailing)
                .padding(.top, TopBarNavigationMetrics.topMargin)
                .focusScope(focusScope)
                .disabled(!isShellActive || chrome.isChromeHidden || chrome.transitionSuppressesFocus)
                .modifier(TopBarScrollPosition(
                    scroll: scroll, chromeHidden: chrome.isChromeHidden,
                    suppressesFocus: chrome.transitionSuppressesFocus,
                    onDown: { enterContent(current) }
                ))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .focusScope(focusScope)
        .background { NavigationChromeTransitionAnchor(chrome: chrome) }
        #if DEBUG
        .background {
            if ProcessInfo.processInfo.arguments.contains("--top-bar-entry-probe") {
                TopBarEntryProbe { enterContent(current) }
            }
        }
        #endif
        .tvNavigationExitProtection(
            isEnabled: preventsAccidentalExit,
            navigationHasFocus: isNavigating && !chrome.isChromeHidden
        )
        .onExitCommand(perform: !isNavigating && !chrome.isChromeHidden ? openNavigation : nil)
        .onAppear {
            guard !hasStarted else { return }
            hasStarted = true
            navigationRequest = nil
            if startupFocusAllowed { destinationFocus.begin(current) }
        }
        .onChange(of: startupFocusAllowed) { _, allowed in
            guard hasStarted, isStartupEntry else { return }
            navigationRequest = nil
            contentRequest = nil
            destinationFocus.cancel()
            if allowed { destinationFocus.begin(current) }
        }
        .onChange(of: isNavigating && isShellActive, initial: true) { _, value in
            onNavigationFocusChanged(value)
        }
        .onChange(of: isShellActive) { _, active in
            if active {
                openNavigation()
            } else {
                isStartupEntry = false
                navigationRequest = nil
                contentRequest = nil
                destinationFocus.cancel()
            }
        }
        .onChange(of: current) { _, _ in
            isStartupEntry = false
            chrome.resetForDestinationChange()
            hasEnteredContent = false
            if destinationFocus.request?.destination != current { destinationFocus.cancel() }
            contentRequest = nil
            returnFocus.clear()
            if destinationFocus.request == nil {
                navigationRequest = nil
                isNavigating = true
                destinationFocus.begin(current)
            }
        }
        .onChange(of: profile?.id) { _, _ in
            isStartupEntry = false
            hasEnteredContent = false
            returnFocus.clear()
            destinationFocus.cancel()
            contentRequest = nil
        }
        .onChange(of: chrome.isChromeHidden) { _, hidden in
            if hidden {
                isStartupEntry = false
                navigationRequest = nil
                contentRequest = nil
                destinationFocus.cancel()
                isNavigating = false
            }
        }
        .onDisappear {
            if startupFocusAllowed { isStartupEntry = false }
            navigationRequest = nil
            contentRequest = nil
            destinationFocus.cancel()
            onNavigationFocusChanged(false)
        }
    }

    private var pages: some View {
        ZStack {
            if current != .liveTV {
                content(current, selection == current)
                    .id(current)
                    .transition(.identity)
            }
            RetainedLiveTVDestination(
                isActive: current == .liveTV,
                preloads: preloadsLiveTV,
                waitForPreload: waitForLiveTVPreload
            ) {
                content(.liveTV, selection == .liveTV)
            }
            .opacity(current == .liveTV ? 1 : 0)
            .disabled(current != .liveTV)
            .allowsHitTesting(current == .liveTV)
            .accessibilityElement(children: .contain)
            .accessibilityHidden(current != .liveTV)
        }
    }

    private func navigationFocusChanged(_ hasFocus: Bool) {
        navigationHasFocus = hasFocus
        guard hasFocus, isShellActive, !destinationFocus.isWaiting, !isStartupEntry else { return }
        isNavigating = true
        contentRequest = nil
        destinationFocus.cancel()
    }

    private func openNavigation() {
        guard isShellActive, !chrome.isChromeHidden, !chrome.transitionSuppressesFocus else { return }
        isStartupEntry = false
        contentRequest = nil
        destinationFocus.cancel()
        isNavigating = true
        if scroll.scrollToTop() {
            returnFocus.clear()
        } else {
            returnFocus.capture()
        }
        navigationGeneration &+= 1
        navigationRequest = navigationGeneration
    }

    private func enterContent(_ destination: NavigationRailDestination) {
        HeroFocusDiagnostics.entry("topbar-intent")
        guard isShellActive, isNavigating, !chrome.transitionSuppressesFocus else {
            HeroFocusDiagnostics.entry("topbar-intent-rejected")
            return
        }
        HeroFocusDiagnostics.emit("topbar.entry begin")
        navigationRequest = nil
        if destination == current, !destinationFocus.isWaiting {
            if destination == .home, scroll.scrollToTop() { returnFocus.clear() }
            requestContentFocus()
        } else {
            if destination != current { selection = destination }
            destinationFocus.begin(destination)
        }
    }

    private func destinationPresented(_ request: NavigationDestinationFocusHandoff.Request) {
        guard !isStartupEntry || startupFocusAllowed,
              isShellActive, destinationFocus.complete(request), request.destination == current,
              isNavigating, !chrome.isChromeHidden else { return }
        HeroFocusDiagnostics.emit("topbar.entry presented")
        requestContentFocus()
    }

    private func requestContentFocus() {
        HeroFocusDiagnostics.entry("content-requested")
        isNavigating = false
        contentGeneration &+= 1
        contentRequest = contentGeneration
    }

    private func contentFocused(_ request: UInt64, didFocus: Bool) {
        guard isShellActive, contentRequest == request else { return }
        let wasStartup = isStartupEntry
        isStartupEntry = false
        if didFocus { hasEnteredContent = true }
        contentRequest = nil
        if !didFocus, navigationHasFocus {
            if wasStartup {
                isNavigating = true
            } else {
                openNavigation()
            }
        }
    }
}

#if DEBUG
struct TopBarEntryProbe: UIViewRepresentable {
    let enter: () -> Void
    func makeUIView(context: Context) -> Marker {
        let view = Marker()
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ uiView: Marker, context: Context) { uiView.enter = enter }
    final class Marker: UIView {
        var enter: (() -> Void)?
    }
}
#endif

private struct TopBarScrollPosition: ViewModifier {
    let scroll: TopNavigationScroll
    let chromeHidden: Bool
    let suppressesFocus: Bool
    let onDown: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        TopBarNativeScrollSurface(content: AnyView(content
            .opacity(chromeHidden ? 0 : 1)
            .offset(y: chromeHidden && !reduceMotion ? -NavigationChromeMotion.distance : 0)
            .animation(
                suppressesFocus || scroll.offset >= TopBarNavigationMetrics.topMargin + TopBarNavigationMetrics.panelHeight
                    ? nil : NavigationChromeMotion.animation,
                value: chromeHidden
            )
            .disabled(scroll.offset >= TopBarNavigationMetrics.foregroundTop)
            .accessibilityHidden(chromeHidden || scroll.offset >= TopBarNavigationMetrics.foregroundTop)
        ), scroll: scroll, onDown: chromeHidden || suppressesFocus ? nil : onDown)
    }
}

private struct TopBarNativeScrollSurface: UIViewControllerRepresentable {
    let content: AnyView
    let scroll: TopNavigationScroll
    let onDown: (() -> Void)?
    @Environment(\.isEnabled) private var isEnabled

    func makeUIViewController(context: Context) -> Controller {
        Controller(content: hosted(context), scroll: scroll, onDown: onDown)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        if controller.scroll !== scroll {
            controller.scroll.unbindMotionView(controller.host.view)
            controller.scroll = scroll
            scroll.bindMotionView(controller.host.view, maximumOffset: TopBarNavigationMetrics.foregroundTop)
        }
        controller.host.rootView = hosted(context)
        controller.onDown = onDown
    }

    private func hosted(_ context: Context) -> AnyView {
        AnyView(content.transformEnvironment(\.self) { [isEnabled] target in
            target.copyHostedPresentation(from: context.environment, isEnabled: isEnabled)
            target.plozzReducePanelGlass = context.environment.plozzReducePanelGlass
            target.plozzHardwareTier = context.environment.plozzHardwareTier
            target.plozzHDRDisplayActive = context.environment.plozzHDRDisplayActive
        })
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: Controller, context: Context) -> CGSize? {
        uiViewController.host.sizeThatFits(in: CGSize(
            width: proposal.width ?? UIView.layoutFittingExpandedSize.width,
            height: proposal.height ?? UIView.layoutFittingExpandedSize.height
        ))
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.scroll.unbindMotionView(controller.host.view)
    }

    final class Controller: UIViewController {
        let host: UIHostingController<AnyView>
        var scroll: TopNavigationScroll
        var onDown: (() -> Void)?

        init(content: AnyView, scroll: TopNavigationScroll, onDown: (() -> Void)?) {
            host = UIHostingController(rootView: content)
            host.safeAreaRegions = []
            self.scroll = scroll
            self.onDown = onDown
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func loadView() {
            view = UIView()
            view.backgroundColor = .clear
            addChild(host)
            host.view.backgroundColor = .clear
            view.addSubview(host.view)
            host.didMove(toParent: self)
            scroll.bindMotionView(host.view, maximumOffset: TopBarNavigationMetrics.foregroundTop)
            let down = TopBarDownPressRecognizer()
            down.canEnter = { [weak self] in self?.ownsFocus == true && self?.onDown != nil }
            down.onDown = { [weak self] in self?.onDown?() }
            view.addGestureRecognizer(down)
        }

        private var ownsFocus: Bool {
            guard let item = UIFocusSystem.focusSystem(for: view)?.focusedItem else { return false }
            var owner = NativeFocusRegion.owningController(of: item)
            while let current = owner {
                if current === host { return true }
                owner = current.parent
            }
            return false
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            host.view.bounds = CGRect(origin: .zero, size: view.bounds.size)
            host.view.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        }
    }
}

final class TopBarDownPressRecognizer: UIGestureRecognizer {
    var canEnter: () -> Bool = { false }
    var onDown: (() -> Void)?

    init() {
        super.init(target: nil, action: nil)
        allowedPressTypes = [NSNumber(value: UIPress.PressType.downArrow.rawValue)]
        allowedTouchTypes = []
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard presses.contains(where: { $0.type == .downArrow }), canEnter() else {
            state = .failed
            return
        }
        state = .began
        HeroFocusDiagnostics.emit("topbar.entry native-down")
        HeroFocusDiagnostics.entry("native-down")
        onDown?()
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent) {}
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) { state = .ended }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) { state = .cancelled }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

private struct TopBarNavigationBar: View {
    let destinations: [NavigationRailDestination]
    let current: NavigationRailDestination
    let profile: Profile?
    let onOpenProfileSwitcher: (() -> Void)?
    let pinsSettings: Bool
    let isNavigating: Bool
    let isShellActive: Bool
    let focusScope: Namespace.ID
    let navigationRequest: Int?
    let onEnter: (NavigationRailDestination) -> Void
    let onFocusPresenceChanged: (Bool) -> Void
    let onNavigationFocused: (Int) -> Void
    let label: (NavigationRailDestination) -> AnyView

    private enum Target: Hashable {
        case profile
        case destination(NavigationRailDestination)
    }

    @FocusState private var focused: Target?
    @State private var overflow = HorizontalOverflow()
    @State private var destinationContentWidth: CGFloat?
    @Environment(\.themePalette) private var palette

    private var fixesSettings: Bool { pinsSettings && destinations.contains(.settings) }
    private var focusDestination: NavigationRailDestination {
        NavigationRailPlan.resolvedSelection(current, destinations: destinations)
    }
    private var scrollingDestinations: [NavigationRailDestination] {
        destinations.filter { !fixesSettings || $0 != .settings }
    }

    var body: some View {
        HStack(spacing: TopBarNavigationMetrics.itemSpacing) {
            if let profile, let onOpenProfileSwitcher {
                Button(action: onOpenProfileSwitcher) {
                    ProfileAvatarView(profile: profile, size: 32)
                        .frame(width: TopBarNavigationMetrics.contentHeight, height: TopBarNavigationMetrics.contentHeight)
                        .background { focusMarker(for: .profile) }
                }
                .buttonStyle(NavigationRailItemStyle(
                    expansionProgress: 0, isSelected: false, accent: palette.accent,
                    horizontalPadding: 8, verticalPadding: TopBarNavigationMetrics.itemPadding
                ))
                .focused($focused, equals: .profile)
                .disabled(!canFocus(.profile))
                .accessibilityLabel(Text("Switch Profile"))
                .accessibilityValue(Text(verbatim: profile.name))
                .accessibilityIdentifier("top-navigation-profile")
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: TopBarNavigationMetrics.itemSpacing) {
                        ForEach(scrollingDestinations, id: \.storageValue) { destination in
                            destinationButton(destination).id(destination)
                        }
                    }
                    .padding(.vertical, TopBarNavigationMetrics.panelInset)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        destinationContentWidth = width
                    }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .white], startPoint: .leading, endPoint: .trailing)
                            .frame(width: overflow.leading)
                        Rectangle()
                        LinearGradient(colors: [.white, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: overflow.trailing)
                    }
                    .padding(.vertical, -40)
                }
                .onScrollGeometryChange(for: HorizontalOverflow.self) { geometry in
                    HorizontalOverflow(
                        leading: min(40, max(0, geometry.contentOffset.x + geometry.contentInsets.leading)),
                        trailing: min(40, max(0, geometry.contentSize.width
                            - geometry.contentOffset.x - geometry.containerSize.width))
                    )
                } action: { _, value in
                    overflow = value
                }
                .onChange(of: navigationRequest) { _, request in
                    guard request != nil else { return }
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { proxy.scrollTo(focusDestination) }
                }
            }
            .frame(maxWidth: destinationContentWidth)
            if fixesSettings {
                destinationButton(.settings, iconOnly: true)
            }
        }
        .padding(.horizontal, TopBarNavigationMetrics.panelInset)
        .frame(height: TopBarNavigationMetrics.panelHeight)
        .plozzGlassPanel(
            cornerRadius: TopBarNavigationMetrics.panelRadius,
            scrimOpacity: 0.08
        )
        .focusSection()
        .onMoveCommand { direction in
            if direction == .down, focused != nil {
                HeroFocusDiagnostics.entry("move-down")
                onEnter(current)
            }
        }
        .onChange(of: focused != nil, initial: true) { _, value in
            onFocusPresenceChanged(value)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("top-navigation")
    }

    private func destinationButton(_ destination: NavigationRailDestination, iconOnly: Bool = false) -> some View {
        Button { onEnter(destination) } label: {
            Group {
                if iconOnly {
                    Image(systemName: "gearshape")
                        .frame(width: TopBarNavigationMetrics.contentHeight)
                        .accessibilityLabel(Text("Settings"))
                } else {
                    label(destination)
                }
            }
                .font(.system(size: 24, weight: .semibold))
                .labelStyle(TopBarNavigationLabelStyle())
                .lineLimit(1)
                .frame(maxWidth: iconOnly ? TopBarNavigationMetrics.contentHeight : 280)
                .frame(height: TopBarNavigationMetrics.contentHeight)
                .background { focusMarker(for: .destination(destination)) }
        }
        .buttonStyle(NavigationRailItemStyle(
            expansionProgress: 0, isSelected: current == destination, accent: palette.accent,
            horizontalPadding: iconOnly ? 8 : 12, verticalPadding: TopBarNavigationMetrics.itemPadding
        ))
        .focused($focused, equals: .destination(destination))
        .prefersDefaultFocus(destination == focusDestination, in: focusScope)
        .disabled(!canFocus(.destination(destination)))
        .accessibilityAddTraits(current == destination ? [.isSelected] : [])
        .accessibilityIdentifier("top-navigation-\(destination.storageValue)")
    }

    private func canFocus(_ target: Target) -> Bool {
        guard isShellActive else { return false }
        if navigationRequest != nil { return target == .destination(focusDestination) }
        return isNavigating || target == .destination(focusDestination)
    }

    private func focusMarker(for target: Target) -> some View {
        NavigationRowFocusRequester(
            request: isShellActive && target == .destination(focusDestination) ? navigationRequest : nil
        ) { request, didFocus in
            guard isShellActive, navigationRequest == request else { return }
            if !didFocus { focused = .destination(focusDestination) }
            onNavigationFocused(request)
        }
    }

    private struct HorizontalOverflow: Equatable {
        var leading: CGFloat = 0
        var trailing: CGFloat = 0
    }
}

private struct TopBarNavigationLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
            configuration.title
                .padding(.trailing, 4)
        }
    }
}
#endif
