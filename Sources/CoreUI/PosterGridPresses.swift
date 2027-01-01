#if os(tvOS)
import CoreModels
import UIKit

@MainActor
public final class PosterGridPresses {
    private static let staysOn: Duration = .seconds(5)
    private static let arrows = Set(
        [UIPress.PressType.upArrow, .downArrow, .leftArrow, .rightArrow].map { NSNumber(value: $0.rawValue) }
    )

    private struct Muted {
        weak var recognizer: UIGestureRecognizer?
        let presses: [NSNumber]
    }

    private var link: UIUpdateLink?
    private weak var view: UIView?
    private var pause: Task<Void, Never>?
    private var lastPress = ContinuousClock.now
    private var muted: [Muted] = []

    public init() {}

    public func moved(in view: UIView) {
        lastPress = .now
        guard view.window != nil else { return left() }
        if self.view !== view || link == nil {
            left()
            self.view = view
            let link = UIUpdateLink(view: view)
            link.addAction { _, _ in }
            link.requiresContinuousUpdates = true
            self.link = link
            muteArrows(around: view)
        }
        link?.isEnabled = true
        guard pause == nil else { return }
        pause = Task { [weak self] in
            while let left = self.map({ $0.lastPress + Self.staysOn - .now }), left > .zero {
                try? await LiveTVTimer.sleep(for: left)
                if Task.isCancelled { return }
            }
            self?.link?.isEnabled = false
            self?.pause = nil
        }
    }

    public func left() {
        pause?.cancel()
        pause = nil
        link?.isEnabled = false
        link = nil
        for entry in muted { entry.recognizer?.allowedPressTypes = entry.presses }
        muted = []
    }

    private func muteArrows(around view: UIView) {
        var next: UIView? = view.superview
        while let ancestor = next {
            for recognizer in ancestor.gestureRecognizers ?? []
            where NSStringFromClass(type(of: recognizer)).contains("SwiftUI") {
                let presses = recognizer.allowedPressTypes
                let kept = presses.filter { !Self.arrows.contains($0) }
                guard kept.count != presses.count else { continue }
                muted.append(Muted(recognizer: recognizer, presses: presses))
                recognizer.allowedPressTypes = kept
            }
            next = ancestor.superview
        }
    }
}
#endif
