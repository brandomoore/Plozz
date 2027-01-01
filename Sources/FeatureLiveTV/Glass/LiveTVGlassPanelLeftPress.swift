#if os(tvOS)
import SwiftUI
import UIKit

struct LiveTVGlassPanelLeftPressObserver: UIViewRepresentable {
    let onClose: () -> Void

    func makeUIView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.isUserInteractionEnabled = false
        view.onClose = onClose
        return view
    }

    func updateUIView(_ view: ObserverView, context: Context) { view.onClose = onClose }

    static func dismantleUIView(_ view: ObserverView, coordinator: ()) { view.detach() }

    final class ObserverView: UIView {
        var onClose: (() -> Void)?
        private var recognizer: LeftPressRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            let recognizer = LeftPressRecognizer { [weak window] in
                guard let window else { return nil }
                return Self.stop(inWindow: window)
            } onClose: { [weak self] in
                self?.onClose?()
            }
            self.recognizer = recognizer
            window.addGestureRecognizer(recognizer)
        }

        func detach() {
            recognizer.map { $0.view?.removeGestureRecognizer($0) }
            recognizer = nil
        }

        @MainActor
        static func stop(inWindow window: UIWindow) -> LiveTVGlassPanelLeftPress.Stop? {
            guard let item = UIFocusSystem.focusSystem(for: window)?.focusedItem,
                  let focused = windowFrame(of: item, in: window) else { return nil }
            var stops: [(stop: LiveTVGlassPanelLeftPress.Stop, frame: CGRect)] = []
            collectAnchors(in: window) { anchor in
                stops.append((anchor.stop, anchor.convert(anchor.bounds, to: window)))
            }
            return LiveTVGlassPanelLeftPress.stop(forFocusedFrame: focused, among: stops)
        }

        private static func collectAnchors(in view: UIView, _ visit: (StopAnchorView) -> Void) {
            if let anchor = view as? StopAnchorView { visit(anchor) }
            for subview in view.subviews { collectAnchors(in: subview, visit) }
        }

        private static func windowFrame(of item: any UIFocusItem, in window: UIWindow) -> CGRect? {
            if let view = item as? UIView { return view.window === window ? view.convert(view.bounds, to: window) : nil }
            var environment = item.parentFocusEnvironment
            var container: (any UIFocusItemContainer)?
            var hostingView: UIView?
            while let current = environment {
                if let view = current as? UIView {
                    hostingView = view
                    if container == nil { container = view.focusItemContainer }
                    break
                }
                if container == nil { container = current.focusItemContainer }
                environment = current.parentFocusEnvironment
            }
            if let container {
                let coordinates: any UICoordinateSpace = window
                return coordinates.convert(item.frame, from: container.coordinateSpace)
            }
            return hostingView.map { $0.convert(item.frame, to: window) }
        }
    }

    private final class LeftPressRecognizer: UIGestureRecognizer {
        private let startingStop: () -> LiveTVGlassPanelLeftPress.Stop?
        private let onClose: () -> Void
        private var consumedPress: UIPress?

        init(startingStop: @escaping () -> LiveTVGlassPanelLeftPress.Stop?, onClose: @escaping () -> Void) {
            self.startingStop = startingStop
            self.onClose = onClose
            super.init(target: nil, action: nil)
            allowedPressTypes = [NSNumber(value: UIPress.PressType.leftArrow.rawValue)]
            allowedTouchTypes = []
            cancelsTouchesInView = true
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { consumedPress != nil }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
            guard let press = presses.first(where: { $0.type == .leftArrow }),
                  LiveTVGlassPanelLeftPress.closesPanel(startingAt: startingStop()) else {
                state = .failed
                return
            }
            consumedPress = press
            state = .began
            onClose()
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
            guard let consumedPress, presses.contains(where: { $0 === consumedPress }) else { return }
            state = .ended
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) { state = .cancelled }
        override func reset() { consumedPress = nil }
    }

    final class StopAnchorView: UIView {
        var stop: LiveTVGlassPanelLeftPress.Stop = .firstControl
    }
}

private struct LiveTVGlassLeftPressStopAnchor: UIViewRepresentable {
    let stop: LiveTVGlassPanelLeftPress.Stop

    func makeUIView(context: Context) -> LiveTVGlassPanelLeftPressObserver.StopAnchorView {
        let view = LiveTVGlassPanelLeftPressObserver.StopAnchorView()
        view.isUserInteractionEnabled = false
        view.stop = stop
        return view
    }

    func updateUIView(_ view: LiveTVGlassPanelLeftPressObserver.StopAnchorView, context: Context) { view.stop = stop }
}

extension View {
    func liveTVGlassLeftPressStop(_ stop: LiveTVGlassPanelLeftPress.Stop?) -> some View {
        background { if let stop { LiveTVGlassLeftPressStopAnchor(stop: stop).allowsHitTesting(false).accessibilityHidden(true) } }
    }
}
#endif
