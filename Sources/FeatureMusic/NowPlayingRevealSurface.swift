#if canImport(UIKit)
import SwiftUI
import UIKit

enum NowPlayingReveal {
    case vertical
    case horizontal
}

struct NowPlayingRevealSurface: UIViewRepresentable {
    var onReveal: (NowPlayingReveal) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onReveal: onReveal) }

    func makeUIView(context: Context) -> FocusView {
        let view = FocusView()
        view.backgroundColor = .clear
        let coordinator = context.coordinator

        view.addGestureRecognizer(coordinator.pressRecognizer(.upArrow, #selector(Coordinator.pressedVertical)))
        view.addGestureRecognizer(coordinator.pressRecognizer(.downArrow, #selector(Coordinator.pressedVertical)))
        view.addGestureRecognizer(coordinator.pressRecognizer(.leftArrow, #selector(Coordinator.pressedHorizontal)))
        view.addGestureRecognizer(coordinator.pressRecognizer(.rightArrow, #selector(Coordinator.pressedHorizontal)))
        view.addGestureRecognizer(coordinator.pressRecognizer(.select, #selector(Coordinator.pressedVertical)))

        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        view.addGestureRecognizer(pan)

        return view
    }

    func updateUIView(_ uiView: FocusView, context: Context) {
        context.coordinator.onReveal = onReveal
    }

    final class FocusView: UIView {
        override var canBecomeFocused: Bool { true }

        override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
            if isFocused, context.nextFocusedItem !== self { return false }
            return super.shouldUpdateFocus(in: context)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var onReveal: (NowPlayingReveal) -> Void
        private var panResolved = false

        init(onReveal: @escaping (NowPlayingReveal) -> Void) {
            self.onReveal = onReveal
        }

        func pressRecognizer(_ type: UIPress.PressType, _ action: Selector) -> UITapGestureRecognizer {
            let recognizer = UITapGestureRecognizer(target: self, action: action)
            recognizer.allowedPressTypes = [NSNumber(value: type.rawValue)]
            return recognizer
        }

        @objc func pressedVertical() { onReveal(.vertical) }
        @objc func pressedHorizontal() { onReveal(.horizontal) }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                panResolved = false
            case .changed:
                guard !panResolved else { return }
                let translation = gesture.translation(in: view)
                let deadZone: CGFloat = 24
                guard max(abs(translation.x), abs(translation.y)) >= deadZone else { return }
                panResolved = true
                onReveal(abs(translation.x) > abs(translation.y) ? .horizontal : .vertical)
            default:
                break
            }
        }
    }
}
#endif
