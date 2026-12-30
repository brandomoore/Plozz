#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit

@MainActor
final class HeroDirectionalPressGate {
    private let repeatDelay: TimeInterval
    private let now: () -> TimeInterval
    private var leftHeld = false
    private var rightHeld = false
    private var handledLeft = false
    private var handledRight = false
    private var leftBeganAt: TimeInterval = 0
    private var rightBeganAt: TimeInterval = 0

    init(
        repeatDelay: TimeInterval = 0.45,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.repeatDelay = repeatDelay
        self.now = now
    }

    func began(_ direction: HeroFocusDirection) {
        switch direction {
        case .left:
            if !leftHeld {
                leftHeld = true
                handledLeft = false
                leftBeganAt = now()
            }
        case .right:
            if !rightHeld {
                rightHeld = true
                handledRight = false
                rightBeganAt = now()
            }
        }
    }

    func ended(_ direction: HeroFocusDirection) {
        switch direction {
        case .left:
            leftHeld = false
            handledLeft = false
        case .right:
            rightHeld = false
            handledRight = false
        }
    }

    func shouldHandle(_ direction: HeroFocusDirection) -> Bool {
        switch direction {
        case .left:
            guard leftHeld else { return true }
            if !handledLeft {
                handledLeft = true
                return true
            }
            return now() - leftBeganAt >= repeatDelay
        case .right:
            guard rightHeld else { return true }
            if !handledRight {
                handledRight = true
                return true
            }
            return now() - rightBeganAt >= repeatDelay
        }
    }
}

struct HeroDirectionalPressMonitor: UIViewRepresentable {
    var capturesLeft: Bool
    let gate: HeroDirectionalPressGate
    /// Rapid paging can leave SwiftUI focus out of sync with UIKit and swallow Select taps.
    /// Gate window events on hero focus and deduplicate them against taps.
    var onSelect: (() -> Void)?

    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.monitor.gate = gate
        view.monitor.capturesLeft = capturesLeft
        view.monitor.onSelect = onSelect
        return view
    }

    func updateUIView(_ uiView: InstallerView, context: Context) {
        uiView.monitor.gate = gate
        uiView.monitor.capturesLeft = capturesLeft
        uiView.monitor.onSelect = onSelect
    }

    final class InstallerView: UIView {
        let monitor = PressLifecycleRecognizer()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard monitor.view !== window else { return }
            monitor.view?.removeGestureRecognizer(monitor)
            window?.addGestureRecognizer(monitor)
        }

        deinit {
            monitor.view?.removeGestureRecognizer(monitor)
        }
    }

    final class PressLifecycleRecognizer: UIGestureRecognizer {
        var capturesLeft = true
        weak var gate: HeroDirectionalPressGate?
        var onSelect: (() -> Void)?

        override init(target: Any?, action: Selector?) {
            super.init(target: target, action: action)
            allowedPressTypes = [
                NSNumber(value: UIPress.PressType.leftArrow.rawValue),
                NSNumber(value: UIPress.PressType.rightArrow.rawValue),
                NSNumber(value: UIPress.PressType.select.rawValue)
            ]
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        convenience init() {
            self.init(target: nil, action: nil)
        }

        override func pressesBegan(
            _ presses: Set<UIPress>,
            with event: UIPressesEvent
        ) {
            for press in presses {
                switch press.type {
                case .leftArrow where capturesLeft:
                    HeroFocusDiagnostics.emit("began physical Left")
                    gate?.began(.left)
                case .rightArrow:
                    HeroFocusDiagnostics.emit("began physical Right")
                    gate?.began(.right)
                default:
                    break
                }
            }
        }

        override func pressesChanged(
            _ presses: Set<UIPress>,
            with event: UIPressesEvent
        ) {
        }

        override func pressesEnded(
            _ presses: Set<UIPress>,
            with event: UIPressesEvent
        ) {
            finish(presses)
            state = .failed
        }

        override func pressesCancelled(
            _ presses: Set<UIPress>,
            with event: UIPressesEvent
        ) {
            finish(presses)
            state = .failed
        }

        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
            false
        }

        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
            false
        }

        private func finish(_ presses: Set<UIPress>) {
            for press in presses {
                switch press.type {
                case .leftArrow:
                    HeroFocusDiagnostics.emit("ended physical Left")
                    gate?.ended(.left)
                case .rightArrow:
                    HeroFocusDiagnostics.emit("ended physical Right")
                    gate?.ended(.right)
                case .select:
                    onSelect?()
                default:
                    break
                }
            }
        }
    }
}

struct HeroTextLegibilityShadow: ViewModifier {
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        content.shadow(
            color: (colorScheme == .dark ? Color.black : Color.white).opacity(0.4),
            radius: 4,
            y: 1
        )
    }
}
#endif
