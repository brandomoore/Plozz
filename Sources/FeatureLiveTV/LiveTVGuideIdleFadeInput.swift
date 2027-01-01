#if os(tvOS)
import CoreModels
import FeatureLiveTVCore
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class LiveTVGuideIdleFadeController {
    private(set) var isFaded = false
    @ObservationIgnored private var state = LiveTVGuideIdleFade()
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private let now: () -> TimeInterval

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    func update(canFade: Bool) {
        state.update(canFade: canFade, at: now())
        publish()
        scheduleIfNeeded()
    }

    func input() -> Bool {
        let swallow = state.input(at: now())
        publish()
        scheduleIfNeeded()
        return swallow
    }

    private func publish() {
        guard isFaded != state.isFaded else { return }
        isFaded = state.isFaded
    }

    private func scheduleIfNeeded() {
        guard timer == nil, state.fadeDeadline() != nil else { return }
        timer = Task { @MainActor [weak self] in
            while let wait = self?.remainingWait() {
                if wait > 0 {
                    do { try await LiveTVTimer.sleep(for: .seconds(wait)) } catch { break }
                }
                self?.fadeIfIdle()
            }
            self?.timer = nil
        }
    }

    private func remainingWait() -> TimeInterval? {
        state.fadeDeadline().map { $0 - now() }
    }

    private func fadeIfIdle() {
        if state.fadeIfIdle(at: now()) { publish() }
    }
}

struct LiveTVGuideIdleFadeOpacity: ViewModifier {
    let isFaded: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isFaded ? 0 : 1)
            .animation(reduceMotion ? nil : (isFaded ? .easeInOut(duration: 0.6) : .easeOut(duration: 0.2)), value: isFaded)
    }
}

struct LiveTVGuideRemoteInput: UIViewRepresentable {
    let isEnabled: Bool
    let input: @MainActor () -> Bool

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.isEnabled = isEnabled
        view.input = input
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        view.isEnabled = isEnabled
        view.input = input
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: ()) { view.detach() }

    final class AnchorView: UIView, UIGestureRecognizerDelegate {
        var isEnabled = false
        var input: (@MainActor () -> Bool)?
        private var recognizer: WakeRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            let recognizer = WakeRecognizer(target: nil, action: nil)
            recognizer.name = "Plozz Live TV guide wake"
            recognizer.allowedPressTypes = ([
                .upArrow, .downArrow, .leftArrow, .rightArrow, .select, .menu, .playPause, .pageUp, .pageDown
            ] as [UIPress.PressType]).map { NSNumber(value: $0.rawValue) }
            recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
            recognizer.cancelsTouchesInView = true
            recognizer.delaysTouchesBegan = true
            recognizer.delegate = self
            window.addGestureRecognizer(recognizer)
            self.recognizer = recognizer
        }

        func detach() {
            if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
            recognizer = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
            claims()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            claims()
        }

        private func claims() -> Bool {
            if recognizer?.isClaiming == true { return true }
            guard isEnabled, let input else { return false }
            return input()
        }
    }

    final class WakeRecognizer: UIGestureRecognizer {
        private var held = Set<ObjectIdentifier>()

        var isClaiming: Bool { state == .began || state == .changed }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) { hold(presses) }
        override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent) {}
        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) { release(presses) }
        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) { release(presses) }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { hold(touches) }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            if isClaiming { state = .changed }
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { release(touches) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { release(touches) }

        private func hold(_ items: Set<some AnyObject>) {
            held.formUnion(items.map { ObjectIdentifier($0) })
            state = state == .possible ? .began : .changed
        }

        private func release(_ items: Set<some AnyObject>) {
            held.subtract(items.map { ObjectIdentifier($0) })
            guard held.isEmpty else { return }
            state = isClaiming ? .ended : .failed
        }

        override func reset() {
            held.removeAll()
            super.reset()
        }

        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { true }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    }
}
#endif
