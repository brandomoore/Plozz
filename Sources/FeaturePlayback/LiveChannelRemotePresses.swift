#if os(tvOS)
import SwiftUI
import UIKit

struct LiveChannelRemotePresses: UIViewRepresentable {
    let isEnabled: Bool
    let channelUp: () -> Void
    let channelDown: () -> Void

    func makeUIView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.isUserInteractionEnabled = false
        update(view)
        return view
    }

    func updateUIView(_ view: ObserverView, context: Context) { update(view) }

    static func dismantleUIView(_ view: ObserverView, coordinator: ()) { view.detach() }

    private func update(_ view: ObserverView) {
        view.isEnabled = isEnabled
        view.channelUp = channelUp
        view.channelDown = channelDown
    }

    final class ObserverView: UIView, UIGestureRecognizerDelegate {
        var isEnabled = false
        var channelUp: (() -> Void)?
        var channelDown: (() -> Void)?
        private var recognizers: [UITapGestureRecognizer] = []

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            recognizers = [
                recognizer(.pageUp, action: #selector(pressedUp)),
                recognizer(.pageDown, action: #selector(pressedDown))
            ]
            recognizers.forEach(window.addGestureRecognizer)
        }

        func detach() {
            recognizers.forEach { $0.view?.removeGestureRecognizer($0) }
            recognizers = []
        }

        private func recognizer(_ type: UIPress.PressType, action: Selector) -> UITapGestureRecognizer {
            let recognizer = UITapGestureRecognizer(target: self, action: action)
            recognizer.allowedPressTypes = [NSNumber(value: type.rawValue)]
            recognizer.allowedTouchTypes = []
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = self
            return recognizer
        }

        @objc private func pressedUp() { if isEnabled { channelUp?() } }
        @objc private func pressedDown() { if isEnabled { channelDown?() } }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { true }
    }
}
#endif
