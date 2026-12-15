#if os(tvOS)
import SwiftUI
import UIKit
import FeatureHome
import CoreUI

/// Resolves a directional press that had nowhere else to go: Left opens the
/// navigation rail, Right returns focus to the page.
///
/// ### Why this is not a focusable view
/// Left must reach the navigation from anywhere on the page, and no amount of
/// geometry achieves that. The page's grids and rails are `.focusSection()`s, and
/// so is the rail; moving Left off a poster therefore asks the focus engine to
/// leave one section and enter another, which it frequently declines. That is why
/// Left worked from a page header (whose section has nothing to its left, forcing
/// a clean exit) and did nothing from the grid below it — and why adding a
/// full-height focusable target down the leading edge changed nothing: the target
/// was always there and focusable, the engine simply never moved to it.
///
/// ### What this does instead
/// Passive recognizers observe arrow presses and touchpad swipes. Neither consumes
/// input, so existing Left behaviour is untouched — stepping between hero
/// buttons, paging the carousel, moving along a row. It then checks whether focus
/// actually moved. A short swipe can leave focus unchanged even in the middle
/// of a row, so the rail also checks for content toward the leading edge.
///
/// The same is true leaving the rail. Right out of a rail row only reached the
/// page when something happened to sit level with it — the hero's buttons are far
/// down the screen, so Right from Home or Search did nothing at all. A Right that
/// resolves to nothing hands focus back to the page instead.
///
/// This is deliberately a *fallback* rather than an interception: neither
/// direction can steal a press that had a real use, and a press that dead ends
/// anywhere in the app still does the obvious thing.
struct NavigationRailEdgeCatcher: UIViewRepresentable {
    /// Called when leading input resolved to nothing at the page edge.
    var onOpenNavigation: () -> Void
    /// Called when a Right press inside the rail resolved to nothing, so focus
    /// should return to the page.
    var onLeaveNavigation: () -> Void
    /// Whether the rail currently holds focus. Decides which direction is the
    /// meaningful one: Left into the rail, or Right back out of it.
    var railHasFocus: Bool
    /// Whether the catcher is listening at all — false while the rail is hidden
    /// (a detail page).
    var isEnabled: Bool

    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.recognizer.onOpenNavigation = onOpenNavigation
        view.recognizer.onLeaveNavigation = onLeaveNavigation
        view.recognizer.railHasFocus = railHasFocus
        view.recognizer.isRightToLeft = context.environment.layoutDirection == .rightToLeft
        view.recognizer.isEnabled = isEnabled
        view.swipeRecognizer.isEnabled = isEnabled
        view.swipeRecognizer.railHasFocus = railHasFocus
        view.swipeRecognizer.isRightToLeft = view.recognizer.isRightToLeft
        return view
    }

    func updateUIView(_ uiView: InstallerView, context: Context) {
        if uiView.recognizer.isEnabled != isEnabled || uiView.recognizer.railHasFocus != railHasFocus {
            HeroFocusDiagnostics.emit("sidebar observer enabled=\(isEnabled) rail=\(railHasFocus)")
        }
        uiView.recognizer.onOpenNavigation = onOpenNavigation
        uiView.recognizer.onLeaveNavigation = onLeaveNavigation
        uiView.recognizer.railHasFocus = railHasFocus
        uiView.recognizer.isRightToLeft = context.environment.layoutDirection == .rightToLeft
        uiView.recognizer.isEnabled = isEnabled
        uiView.swipeRecognizer.isEnabled = isEnabled
        uiView.swipeRecognizer.railHasFocus = railHasFocus
        uiView.swipeRecognizer.isRightToLeft = uiView.recognizer.isRightToLeft
    }

    /// Hosts the recognizer on the window.
    ///
    /// The recognizer has to live on the window, not on this view: a press is
    /// delivered to the focused element's responder chain, which a zero-size view
    /// off to one side is never part of.
    final class InstallerView: UIView {
        let recognizer = LeftPressRecognizer()
        let swipeRecognizer = BoundarySwipeRecognizer()

        override init(frame: CGRect) {
            super.init(frame: frame)
            swipeRecognizer.onSwipe = { [weak recognizer] before, wasInRail, epoch in
                recognizer?.checkFocusAfterInput(before: before, wasInRail: wasInRail, inputEpoch: epoch)
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard recognizer.view !== window else { return }
            recognizer.view?.removeGestureRecognizer(recognizer)
            swipeRecognizer.view?.removeGestureRecognizer(swipeRecognizer)
            window?.addGestureRecognizer(recognizer)
            window?.addGestureRecognizer(swipeRecognizer)
        }

        deinit {
            MainActor.assumeIsolated {
                recognizer.view?.removeGestureRecognizer(recognizer)
                swipeRecognizer.view?.removeGestureRecognizer(swipeRecognizer)
            }
        }
    }

    final class BoundarySwipeRecognizer: UIGestureRecognizer {
        var onSwipe: ((UIFocusItem?, Bool, UInt64) -> Void)?
        var railHasFocus = false
        var isRightToLeft = false
        private var before: UIFocusItem?
        private var wasInRail = false
        private var allowsFallback = false
        private var travel = SwipeTravel()
        private var inputEpoch: UInt64?

        override init(target: Any?, action: Selector?) {
            super.init(target: target, action: action)
            allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
            allowedPressTypes = []
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        convenience init() { self.init(target: nil, action: nil) }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            before = NavigationRailEdgeCatcher.focusedItem(in: view)
            wasInRail = railHasFocus
            inputEpoch = DetailTransitionNavigation.navigationInputEpoch(in: view)
            allowsFallback = inputEpoch != nil
                && NavigationRailEdgeCatcher.permitsNavigationFallback(from: before)
            travel = SwipeTravel()
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let touch = touches.first else { return }
            let position = touch.location(in: view)
            travel.moved(to: position)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            HeroFocusDiagnostics.emit("sidebar touch ended travel=\(travel.translation) rail=\(wasInRail)")
            if allowsFallback, let inputEpoch,
               DetailTransitionNavigation.navigationInputEpoch(in: view) == inputEpoch,
               NavigationRailEdgeCatcher.permitsNavigationFallback(from: before),
               travel.direction == (wasInRail != isRightToLeft ? .right : .left) {
                onSwipe?(before, wasInRail, inputEpoch)
            }
            state = .failed
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            state = .failed
        }

        override func reset() {
            super.reset()
            before = nil
            allowsFallback = false
            inputEpoch = nil
            travel = SwipeTravel()
        }

        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    }

    struct SwipeTravel {
        private var origin: CGPoint?
        private(set) var translation = CGPoint.zero

        mutating func moved(to point: CGPoint) {
            // Indirect touch-down can be in a different coordinate frame from
            // the movement samples inside a scrolling row. Anchor on movement.
            guard let origin else {
                self.origin = point
                return
            }
            translation = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        }

        var direction: UISwipeGestureRecognizer.Direction? {
            guard abs(translation.x) >= 40, abs(translation.x) > abs(translation.y) * 1.5 else { return nil }
            return translation.x < 0 ? .left : .right
        }
    }

    /// Observes directional presses and reports the ones that changed nothing.
    final class LeftPressRecognizer: UIGestureRecognizer {
        var onOpenNavigation: (() -> Void)?
        var onLeaveNavigation: (() -> Void)?
        var railHasFocus = false
        var isRightToLeft = false

        /// How long to wait before deciding a press went nowhere.
        ///
        /// This is dead time on the fallback path — the rail cannot open until it
        /// elapses — so it is kept as short as the check allows. A focus update
        /// completes within a frame or two (~16-33ms); 70ms is several frames of
        /// margin while staying under the threshold where a delay reads as lag.
        private static let settleDelay = Duration.milliseconds(70)

        private var pendingCheck: Task<Void, Never>?

        override init(target: Any?, action: Selector?) {
            super.init(target: target, action: action)
            allowedPressTypes = [
                NSNumber(value: UIPress.PressType.leftArrow.rawValue),
                NSNumber(value: UIPress.PressType.rightArrow.rawValue)
            ]
            allowedTouchTypes = []
            // Purely an observer: it must never swallow the press, delay it, or
            // interfere with the gestures that implement normal navigation.
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        convenience init() {
            self.init(target: nil, action: nil)
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
            // Only the direction that would cross the rail boundary is watched:
            // Leading while focus is on the page, trailing while it is in the rail.
            let watched: UIPress.PressType = railHasFocus != isRightToLeft ? .rightArrow : .leftArrow
            guard isEnabled, presses.contains(where: { $0.type == watched }),
                  let epoch = DetailTransitionNavigation.navigationInputEpoch(in: view) else {
                super.pressesBegan(presses, with: event)
                return
            }

            let before = NavigationRailEdgeCatcher.focusedItem(in: view)
            let wasInRail = railHasFocus
            checkFocusAfterInput(before: before, wasInRail: wasInRail, inputEpoch: epoch)

            // Never recognise: the press belongs to whatever the page does with it.
            state = .failed
            super.pressesBegan(presses, with: event)
        }

        func checkFocusAfterInput(before: UIFocusItem?, wasInRail: Bool, inputEpoch: UInt64? = nil) {
            guard let before, let inputView = view,
                  let epoch = inputEpoch ?? DetailTransitionNavigation.navigationInputEpoch(in: view),
                  DetailTransitionNavigation.navigationInputEpoch(in: view) == epoch else { return }
            guard NavigationRailEdgeCatcher.permitsNavigationFallback(from: before) else { return }
            pendingCheck?.cancel()
            pendingCheck = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.settleDelay)
                guard !Task.isCancelled, let self, self.isEnabled,
                      self.view === inputView,
                      self.railHasFocus == wasInRail,
                      DetailTransitionNavigation.navigationInputEpoch(in: self.view) == epoch else { return }
                // Focus moved, so the press had a genuine use and neither the
                // navigation nor the page needs to intervene.
                guard NavigationRailEdgeCatcher.focusedItem(in: self.view) === before else { return }
                guard NavigationRailEdgeCatcher.permitsNavigationFallback(from: before) else { return }
                guard wasInRail || !self.hasLeadingContent(before) else { return }
                HeroFocusDiagnostics.emit("sidebar fallback \(wasInRail ? "leave" : "open")")
                if wasInRail {
                    self.onLeaveNavigation?()
                } else {
                    self.onOpenNavigation?()
                }
            }
        }

        /// Fixed toolbars and separately hosted headers have no enclosing scroll view.
        /// Keep their search inside the native host, not the entire window.
        private func hasLeadingContent(_ item: any UIFocusItem) -> Bool {
            var parent = item.parentFocusEnvironment
            while let current = parent, !(current is UIScrollView) {
                parent = current.parentFocusEnvironment
            }
            let scroll = parent as? UIScrollView
            if let scroll {
                // Earlier lazy items may no longer be mounted.
                let viewport = scroll.bounds.inset(by: scroll.adjustedContentInset)
                let leadingOffset = isRightToLeft ? scroll.contentSize.width - viewport.maxX : viewport.minX
                if scroll.contentSize.width > viewport.width, leadingOffset > 0.5 { return true }
            }
            guard let root = scroll ?? NativeFocusRegion.owningController(of: item)?.viewIfLoaded,
                  let frame = NavigationRowFocusRequester.frame(of: item, relativeTo: root) else { return false }

            // A top-aligned shorter neighbor can end above the focused item's midpoint.
            let start = isRightToLeft ? frame.maxX : root.bounds.minX
            let end = isRightToLeft ? root.bounds.maxX : frame.minX
            guard end > start else { return false }
            let band = CGRect(x: start, y: frame.minY, width: end - start, height: frame.height)
            var containers: [any UIFocusItemContainer] = [root]
            var seen = Set<ObjectIdentifier>()
            while let container = containers.popLast() {
                guard seen.insert(ObjectIdentifier(container)).inserted else { continue }
                let query = container.coordinateSpace.convert(band, from: root)
                for candidate in container.focusItems(in: query) {
                    if let children = candidate.focusItemContainer { containers.append(children) }
                    if let view = candidate as? UIView { containers.append(view) }
                    guard candidate !== item,
                          let other = NavigationContentFocusRequester.eligibleFrame(of: candidate, relativeTo: root),
                          other.intersection(band).height >= min(frame.height, other.height) / 2 else { continue }
                    if isRightToLeft ? other.midX > frame.maxX : other.midX < frame.minX { return true }
                }
            }
            return false
        }

        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    }

    /// Unchanged focus does not mean unused input: steppers, text editing and
    /// presentations own their input independently of the background rail.
    static func permitsNavigationFallback(from item: UIFocusItem?) -> Bool {
        guard let item else { return false }
        var environment: (any UIFocusEnvironment)? = item
        var window: UIWindow?
        while let current = environment {
            if let owner = current as? any HorizontalNavigationInputOwning,
               owner.ownsHorizontalNavigationInput { return false }
            if window == nil {
                window = (current as? UIWindow) ?? (current as? UIView)?.window
            }
            if let input = current as? any UITextInput {
                guard let selection = input.selectedTextRange, selection.isEmpty,
                      input.compare(selection.start, to: input.beginningOfDocument) == .orderedSame else {
                    return false
                }
            }
            environment = current.parentFocusEnvironment
        }
        var presented = window?.rootViewController?.presentedViewController
        while let controller = presented {
            // Search's native keyboard deliberately hands its left edge to the rail.
            guard controller is UISearchController else { return false }
            presented = controller.presentedViewController
        }
        return true
    }

    private static func focusedItem(in view: UIView?) -> UIFocusItem? {
        guard let window = (view as? UIWindow) ?? view?.window else { return nil }
        return UIFocusSystem(for: window)?.focusedItem
    }
}
#endif
