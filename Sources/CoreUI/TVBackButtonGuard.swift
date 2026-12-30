#if os(tvOS) && canImport(UIKit)
import SwiftUI
import UIKit

public struct TVBackButtonGuard: UIViewRepresentable {
    public init() {}

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        DispatchQueue.main.async {
            context.coordinator.attach(to: view.window)
        }
        return view
    }

    public func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.attach(to: uiView.window)
    }

    public final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private weak var guardedWindow: UIWindow?
        private var recognizer: UITapGestureRecognizer?

        func attach(to window: UIWindow?) {
            guard let window, window !== guardedWindow else { return }
            if let recognizer { guardedWindow?.removeGestureRecognizer(recognizer) }

            let tap = UITapGestureRecognizer(target: self, action: #selector(swallowBack))
            tap.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
            tap.delegate = self
            window.addGestureRecognizer(tap)

            guardedWindow = window
            recognizer = tap
        }

        @objc private func swallowBack() {}

        public func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldReceive press: UIPress
        ) -> Bool {
            guard press.type == .menu else { return false }
            return shouldSwallow
        }

        /// During context menu dismissal tvOS can still report the menu cell as focused
        /// even though no app responder can handle Back. Checking only for nil focus lets
        /// Back quit the app.
        @MainActor
        private var shouldSwallow: Bool {
            if focusIsInsideContextMenu { return true }
            return !hasFocusedItem
        }

        private var focusIsInsideContextMenu: Bool {
            guard let guardedWindow,
                  let system = UIFocusSystem.focusSystem(for: guardedWindow),
                  let focused = system.focusedItem
            else { return false }

            if Self.isContextMenuClass(type(of: focused)) { return true }
            var view = (focused as? UIView)?.superview
            while let current = view {
                if Self.isContextMenuClass(type(of: current)) { return true }
                view = current.superview
            }
            return false
        }

        private static func isContextMenuClass(_ type: Any.Type) -> Bool {
            String(describing: type).contains("ContextMenu")
        }

        private var hasFocusedItem: Bool {
            guard let guardedWindow,
                  let system = UIFocusSystem.focusSystem(for: guardedWindow)
            else {
                return true
            }
            return system.focusedItem != nil
        }
    }
}

public extension View {
    func tvBackButtonGuard() -> some View {
        background(TVBackButtonGuard().frame(width: 0, height: 0))
    }
}
#endif
