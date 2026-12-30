#if os(tvOS)
import SwiftUI
import UIKit
import FeatureHome
import CoreUI

struct NavigationRailEdgeCatcher: UIViewRepresentable {
    var onOpenNavigation: () -> Void
    var onLeaveNavigation: () -> Void
    var railHasFocus: Bool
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

    /// The zero-size installer is outside the focused element's responder chain, so only the
    /// window can observe presses across the page.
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

    final class LeftPressRecognizer: UIGestureRecognizer {
        var onOpenNavigation: (() -> Void)?
        var onLeaveNavigation: (() -> Void)?
        var railHasFocus = false
        var isRightToLeft = false

        private static let settleDelay = Duration.milliseconds(70)

        private var pendingCheck: Task<Void, Never>?

        override init(target: Any?, action: Selector?) {
            super.init(target: target, action: action)
            allowedPressTypes = [
                NSNumber(value: UIPress.PressType.leftArrow.rawValue),
                NSNumber(value: UIPress.PressType.rightArrow.rawValue)
            ]
            allowedTouchTypes = []
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        convenience init() {
            self.init(target: nil, action: nil)
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
            let watched: UIPress.PressType = railHasFocus != isRightToLeft ? .rightArrow : .leftArrow
            guard isEnabled, presses.contains(where: { $0.type == watched }),
                  let epoch = DetailTransitionNavigation.navigationInputEpoch(in: view) else {
                super.pressesBegan(presses, with: event)
                return
            }

            let before = NavigationRailEdgeCatcher.focusedItem(in: view)
            let wasInRail = railHasFocus
            checkFocusAfterInput(before: before, wasInRail: wasInRail, inputEpoch: epoch)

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

        private func hasLeadingContent(_ item: any UIFocusItem) -> Bool {
            var parent = item.parentFocusEnvironment
            while let current = parent, !(current is UIScrollView) {
                parent = current.parentFocusEnvironment
            }
            let scroll = parent as? UIScrollView
            if let scroll {
                let viewport = scroll.bounds.inset(by: scroll.adjustedContentInset)
                let leadingOffset = isRightToLeft ? scroll.contentSize.width - viewport.maxX : viewport.minX
                if scroll.contentSize.width > viewport.width, leadingOffset > 0.5 { return true }
            }
            guard let root = scroll ?? NativeFocusRegion.owningController(of: item)?.viewIfLoaded,
                  let frame = NavigationRowFocusRequester.frame(of: item, relativeTo: root) else { return false }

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
