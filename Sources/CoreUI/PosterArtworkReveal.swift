#if canImport(UIKit)
import SwiftUI
import UIKit

@MainActor
enum PosterArtworkReveal {
    static let duration = 0.36
    static let animationKey = "plozz.posterArtworkReveal"

    static func animate(_ view: UIView, reduceMotion: Bool) {
        guard !reduceMotion, isVisible(view, whileStationary: true) else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        view.layer.add(fade, forKey: animationKey)
    }

    /// Sample only at delivery. A realized rail can be clipped by either scroll axis.
    static func isVisible(_ view: UIView, whileStationary: Bool = false, minimumFraction: CGFloat = 0) -> Bool {
        guard let window = view.window, !view.bounds.isEmpty else { return false }
        let frame = view.convert(view.bounds, to: window)
        var visible = frame.intersection(window.bounds)
        var ancestor: UIView? = view
        while let current = ancestor {
            guard !visible.isEmpty, !current.isHidden, current.alpha > 0.01 else { return false }
            if whileStationary, let scroll = current as? UIScrollView,
               scroll.isDragging || scroll.isDecelerating || scroll.isScrollAnimating { return false }
            if current.clipsToBounds || (whileStationary && current is UIScrollView) {
                visible = visible.intersection(current.convert(current.bounds, to: window))
            }
            if let mask = current.layer.mask {
                visible = visible.intersection(current.convert(mask.frame, to: window))
            }
            ancestor = current.superview
        }
        return !visible.isEmpty && visible.width * visible.height >= frame.width * frame.height * minimumFraction
    }
}

/// Only an unresolved SwiftUI poster mounts an anchor; it never observes scroll offsets.
struct PendingPosterAnchor: UIViewRepresentable {
    @MainActor final class Reference {
        weak var view: UIView?
    }
    let reference: Reference

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        reference.view = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif
