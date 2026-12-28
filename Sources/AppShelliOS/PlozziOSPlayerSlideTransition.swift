#if os(iOS)
import CoreNetworking
import SwiftUI
import UIKit

@MainActor
final class PlozziOSPlayerSlideTransition: NSObject, UIViewControllerTransitioningDelegate,
    UIViewControllerAnimatedTransitioning {
    private var snapshot: UIView?
    private var sourceSize = CGSize.zero
    private var sourcePoints: [CGPoint] = []
    private var coordinateSpace: (any UICoordinateSpace)?
    private var browsingFrame: ((UIWindow?) -> UIView?)?
    private var restored: ((UIWindow) -> Bool)?
    private weak var freezeSurface: UIView?

    func playerContent(_ content: AnyView) -> AnyView {
        guard browsingFrame != nil else { return content }
        return AnyView(content.overlay {
            FreezeSurface(transition: self).ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
        })
    }

    private struct FreezeSurface: UIViewRepresentable {
        let transition: PlozziOSPlayerSlideTransition

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            transition.freezeSurface = view
            return view
        }

        func updateUIView(_ view: UIView, context: Context) {}
    }

    // A vertical bar can change sides during rotation. Reuse the last portrait
    // frame only for this presentation, window, and authorized browsing scope.
    func preserveBrowsingFrame(of view: UIView, underlay: UIView?, identity: @escaping () -> String?) -> UIView? {
        #if canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *), let window = view.window, view.bounds.height > view.bounds.width,
           window.traitCollection.verticalBarEdge != .unspecified, let scope = identity() {
            guard let frame = underlay ?? view.snapshotView(afterScreenUpdates: false) else {
                PlozzLog.playback.error("Could not preserve the vertical-bar browsing layout.")
                return nil
            }
            let edge = window.traitCollection.verticalBarEdge
            let insets = window.safeAreaInsets
            browsingFrame = { [weak window] current in
                guard let window, current === window, window.isKeyWindow, window.windowScene?.activationState == .foregroundActive,
                      identity() == scope else { return nil }
                return frame
            }
            restored = { current in
                current.traitCollection.verticalBarEdge == edge && current.safeAreaInsets.left == insets.left
                    && current.safeAreaInsets.right == insets.right
            }
            return frame
        }
        #endif
        return nil
    }

    func prepare(_ view: UIView) -> Bool {
        guard let window = view.window, let snapshot = view.snapshotView(afterScreenUpdates: false) else {
            PlozzLog.playback.error("Could not capture the outgoing player for its slide transition.")
            return false
        }
        sourceSize = view.bounds.size
        guard sourceSize.width > 0, sourceSize.height > 0 else {
            PlozzLog.playback.error("The outgoing player has no visible transition bounds.")
            return false
        }
        let space = window.screen.fixedCoordinateSpace
        sourcePoints = [
            CGPoint.zero, CGPoint(x: sourceSize.width, y: 0), CGPoint(x: 0, y: sourceSize.height)
        ].map { window.convert(view.convert($0, to: window), to: space) }
        coordinateSpace = space
        snapshot.accessibilityIdentifier = "player-transition-snapshot"
        snapshot.accessibilityElementsHidden = true
        snapshot.isUserInteractionEnabled = false
        if let freezeSurface {
            // Freeze Close before UIKit changes the camera-safe corner, not
            // just after it hands us the portrait transition container.
            snapshot.frame = view.convert(view.bounds, to: freezeSurface)
            freezeSurface.addSubview(snapshot)
        }
        self.snapshot = snapshot
        return true
    }

    func animationController(forDismissed dismissed: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        snapshot == nil ? nil : self
    }

    func transitionDuration(using transitionContext: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
        0.35
    }

    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        guard let snapshot, let coordinateSpace, sourcePoints.count == 3,
              let outgoing = context.view(forKey: .from),
              let incoming = context.view(forKey: .to),
              let destination = context.viewController(forKey: .to) else {
            PlozzLog.playback.error("Player slide transition is missing its presentation context.")
            self.snapshot?.removeFromSuperview()
            self.snapshot = nil
            self.coordinateSpace = nil
            sourcePoints = []
            context.completeTransition(!context.transitionWasCancelled)
            return
        }
        let container = context.containerView
        let points = sourcePoints.map { container.convert($0, from: coordinateSpace) }
        let origin = points[0]
        let across = CGPoint(x: points[1].x - origin.x, y: points[1].y - origin.y)
        let down = CGPoint(x: points[2].x - origin.x, y: points[2].y - origin.y)
        incoming.frame = context.finalFrame(for: destination)
        container.insertSubview(incoming, belowSubview: outgoing)
        snapshot.bounds = CGRect(origin: .zero, size: sourceSize)
        snapshot.transform = CGAffineTransform(
            a: across.x / sourceSize.width, b: across.y / sourceSize.width,
            c: down.x / sourceSize.height, d: down.y / sourceSize.height, tx: 0, ty: 0
        )
        snapshot.center = CGPoint(x: origin.x + (across.x + down.x) / 2,
                                  y: origin.y + (across.y + down.y) / 2)
        let portrait = browsingFrame?(container.window)
        if let portrait, portrait.bounds.size == incoming.bounds.size, !context.transitionWasCancelled {
            portrait.accessibilityIdentifier = "player-return-underlay"
            portrait.frame = incoming.frame
            portrait.isUserInteractionEnabled = true
            portrait.accessibilityElementsHidden = true
            container.insertSubview(portrait, aboveSubview: incoming)
        }
        container.addSubview(snapshot)
        outgoing.isHidden = true
        let start = snapshot.center
        UIView.animate(withDuration: transitionDuration(using: context), delay: 0, options: [.curveEaseInOut]) {
            snapshot.center = CGPoint(x: start.x + down.x, y: start.y + down.y)
        } completion: { [self] _ in
            if let portrait, let window = portrait.window, !context.transitionWasCancelled,
               browsingFrame?(window) === portrait {
                portrait.frame = window.bounds
                window.addSubview(portrait)
            }
            outgoing.isHidden = false
            context.completeTransition(!context.transitionWasCancelled)
            snapshot.removeFromSuperview()
            self.snapshot = nil
            self.coordinateSpace = nil
            self.sourcePoints = []
            guard !context.transitionWasCancelled, let portrait, let window = portrait.window, let restored else {
                portrait?.removeFromSuperview()
                return
            }
            // UIKit can restore the bar after completing the modal transition.
            Task { @MainActor in
                defer { portrait.removeFromSuperview() }
                let deadline = ContinuousClock.now + .seconds(1)
                while !restored(window) {
                    guard portrait.window === window, browsingFrame?(window) === portrait else { return }
                    guard ContinuousClock.now < deadline else {
                        PlozzLog.playback.error("Player dismissal did not restore the browsing bar before the deadline.")
                        return
                    }
                    try await Task.sleep(for: .milliseconds(16))
                }
                window.layoutIfNeeded()
            }
        }
    }
}
#endif
