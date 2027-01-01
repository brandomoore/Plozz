#if canImport(SwiftUI)
import SwiftUI
import Observation
#if os(tvOS)
import UIKit
#endif

/// NavigationStack manages its own safe area, so shell insets do not reach the page. Apply the rail
/// inset to page content, not full-bleed art.
private struct PlozzNavigationContentInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct PlozzTopNavigationContentInsetsKey: EnvironmentKey {
    static let defaultValue = EdgeInsets()
}

private struct PlozzTopNavigationScrollKey: EnvironmentKey {
    static let defaultValue: TopNavigationScroll? = nil
}

@MainActor @Observable
public final class TopNavigationScroll {
    public struct StageTransition: Equatable {
        public let offset: CGFloat
        public let progress: CGFloat

        public init(offset: CGFloat, progress: CGFloat) {
            self.offset = offset
            self.progress = min(1, max(0, progress))
        }
    }

    public private(set) var offset: CGFloat = 0
    public private(set) var stageTransition: StageTransition?
    @ObservationIgnored private var source: UUID?
    @ObservationIgnored private var reset: (() -> Void)?
    #if os(tvOS)
    @ObservationIgnored private weak var motionView: UIView?
    @ObservationIgnored private var maximumMotionOffset: CGFloat = 0
    @ObservationIgnored private var motionKeys: [String] = []
    #endif

    public init() {}

    public func register(source: UUID, offset: CGFloat, scrollToTop: @escaping () -> Void) {
        self.source = source
        reset = scrollToTop
        self.offset = max(0, offset)
        stageTransition = nil
        applyMotion(resetAnimations: true)
    }

    public func update(offset: CGFloat, source: UUID, stageTransition: StageTransition? = nil) {
        guard self.source == source else { return }
        self.offset = max(0, offset)
        self.stageTransition = stageTransition
        applyMotion()
    }

    public func visibleOffset(maximum: CGFloat) -> CGFloat {
        guard let stageTransition else { return min(offset, maximum) }
        let rows = max(0, offset - stageTransition.offset)
        return min(maximum, rows + maximum * stageTransition.progress)
    }

    public func unregister(source: UUID) {
        guard self.source == source else { return }
        self.source = nil
        reset = nil
        offset = 0
        stageTransition = nil
        applyMotion(resetAnimations: true)
    }

    @discardableResult
    public func scrollToTop() -> Bool {
        guard offset > 0, let reset else { return false }
        reset()
        offset = 0
        stageTransition = nil
        applyMotion(resetAnimations: true)
        return true
    }

    #if os(tvOS)
    public func bindMotionView(_ view: UIView, maximumOffset: CGFloat) {
        if let previous = motionView, previous !== view { unbindMotionView(previous) }
        motionView = view
        maximumMotionOffset = maximumOffset
        applyMotion()
    }

    public func unbindMotionView(_ view: UIView) {
        guard motionView === view else { return }
        for key in motionKeys { view.layer.removeAnimation(forKey: key) }
        motionKeys.removeAll()
        motionView = nil
    }

    public func animateStage(
        from progress: CGFloat, spring: Spring, key: String, source: UUID
    ) {
        guard self.source == source, let layer = motionView?.layer else { return }
        motionKeys.removeAll { layer.animation(forKey: $0) == nil }
        let animation = CASpringAnimation(keyPath: "transform.translation.y")
        animation.fromValue = -progress * maximumMotionOffset
        animation.toValue = 0
        animation.isAdditive = true
        animation.mass = spring.mass
        animation.stiffness = spring.stiffness
        animation.damping = spring.damping
        animation.duration = spring.settlingDuration
        layer.add(animation, forKey: key)
        motionKeys.append(key)
    }

    public func stopStageAnimations(source: UUID) {
        guard self.source == source else { return }
        applyMotion(resetAnimations: true)
    }
    #endif

    private func applyMotion(resetAnimations: Bool = false) {
        #if os(tvOS)
        guard let layer = motionView?.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.setValue(-visibleOffset(maximum: maximumMotionOffset), forKeyPath: "transform.translation.y")
        if resetAnimations {
            for key in motionKeys { layer.removeAnimation(forKey: key) }
            motionKeys.removeAll()
        }
        CATransaction.commit()
        #endif
    }
}

private struct PlozzPinnedSidebarActiveKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PlozzPinnedSidebarInteractionKey: EnvironmentKey {
    static let defaultValue: PlozzPinnedSidebarInteraction? = nil
}

@Observable
public final class PlozzPinnedSidebarInteraction {
    public private(set) var heroHasFocus = false
    public private(set) var searchResultsHaveFocus = false
    public private(set) var openRequest = 0
    public private(set) var railIsExpanded = false

    public init() {}

    @MainActor
    public func setHeroFocused(_ focused: Bool) {
        guard heroHasFocus != focused else { return }
        heroHasFocus = focused
    }

    @MainActor
    public func setSearchResultsFocused(_ focused: Bool) {
        guard searchResultsHaveFocus != focused else { return }
        searchResultsHaveFocus = focused
    }

    public private(set) var pageHoldsFocus = false
    @ObservationIgnored
    public var pageBackHandler: (@MainActor (_ panelsOnly: Bool) -> Bool)?

    @MainActor
    public func setPageHoldsFocus(_ holds: Bool) {
        guard pageHoldsFocus != holds else { return }
        pageHoldsFocus = holds
    }

    @MainActor
    public func performPageBack(panelsOnly: Bool = false) -> Bool { pageBackHandler?(panelsOnly) ?? false }

    @MainActor
    public func setRailExpanded(_ expanded: Bool) {
        guard railIsExpanded != expanded else { return }
        railIsExpanded = expanded
    }

    @MainActor
    public func requestOpen() {
        #if os(tvOS)
        guard !DetailTransitionNavigation.isNavigationInputSuppressed else { return }
        #endif
        openRequest &+= 1
    }
}

public extension EnvironmentValues {
    @Entry var plozzNavigationRootContentInset: CGFloat? = nil

    var plozzNavigationContentInset: CGFloat {
        get { self[PlozzNavigationContentInsetKey.self] }
        set { self[PlozzNavigationContentInsetKey.self] = newValue }
    }

    var plozzTopNavigationContentInsets: EdgeInsets {
        get { self[PlozzTopNavigationContentInsetsKey.self] }
        set { self[PlozzTopNavigationContentInsetsKey.self] = newValue }
    }

    var plozzTopNavigationScroll: TopNavigationScroll? {
        get { self[PlozzTopNavigationScrollKey.self] }
        set { self[PlozzTopNavigationScrollKey.self] = newValue }
    }

    var plozzPinnedSidebarActive: Bool {
        get { self[PlozzPinnedSidebarActiveKey.self] }
        set { self[PlozzPinnedSidebarActiveKey.self] = newValue }
    }

    var plozzPinnedSidebarInteraction: PlozzPinnedSidebarInteraction? {
        get { self[PlozzPinnedSidebarInteractionKey.self] }
        set { self[PlozzPinnedSidebarInteractionKey.self] = newValue }
    }
}

public extension View {
    func scrollsTopNavigation(onReturnToTop: @escaping () -> Void = {}) -> some View {
        modifier(TopNavigationRootScroll(onReturnToTop: onReturnToTop))
    }
}

private struct TopNavigationRootScroll: ViewModifier {
    let onReturnToTop: () -> Void
    @Environment(\.plozzTopNavigationScroll) private var navigation
    @State private var position = ScrollPosition()
    @State private var source = Source()

    private final class Source {
        let id = UUID()
        var offset: CGFloat = 0
    }

    @ViewBuilder func body(content: Content) -> some View {
        if let navigation {
            content
                .scrollPosition($position)
                .onScrollGeometryChange(for: CGFloat.self) {
                    max(0, $0.contentOffset.y + $0.contentInsets.top)
                } action: { _, offset in
                    source.offset = offset
                    navigation.update(offset: offset, source: source.id)
                }
                .onAppear {
                    let binding = $position
                    navigation.register(source: source.id, offset: source.offset) {
                        onReturnToTop()
                        binding.wrappedValue.scrollTo(edge: .top)
                    }
                }
                .onDisappear {
                    navigation.unregister(source: source.id)
                }
        } else {
            content
        }
    }
}

#endif
