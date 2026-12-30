#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit
import Observation
import CoreModels

// MARK: - Installer

private struct NightShiftOverlayInstaller: UIViewRepresentable {
    var model: NightShiftSettingsModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> UIView {
        let probe = UIView(frame: .zero)
        probe.isHidden = true
        context.coordinator.sync(model: model)
        return probe
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.sync(model: model)
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.invalidate()
    }

    @MainActor
    final class Coordinator {
        private var model: NightShiftSettingsModel
        private var tintView: UIView?
        private var attempts = 0
        private var hasArmed = false
        private var isInvalidated = false
        private var paintGeneration = 0
        private var observationGeneration = 0

        private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

        init(model: NightShiftSettingsModel) {
            self.model = model
        }

        func sync(model newModel: NightShiftSettingsModel) {
            guard !isInvalidated else { return }
            let changed = newModel !== model
            model = newModel
            if changed || !hasArmed {
                hasArmed = true
                armObservation()
                paintTint(animated: false)
            } else if tintView?.superview == nil {
                paintTint(animated: false)
            }
        }

        private func installIfNeeded() -> UIView? {
            guard !isInvalidated else { return nil }
            if let view = tintView, view.superview != nil { return view }

            guard let window = Self.mainWindow() else {
                attempts += 1
                guard attempts < 60 else { return nil }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                    self?.paintTint(animated: false)
                }
                return nil
            }

            let view = tintView ?? UIView(frame: window.bounds)
            tintView = view
            view.isUserInteractionEnabled = false
            view.frame = window.bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // tvOS ignores multiply blending across windows. Keep the tint in the app
            // window above its full-screen covers.
            view.layer.compositingFilter = "multiplyBlendMode"
            view.layer.zPosition = CGFloat(Float.greatestFiniteMagnitude.nextDown)

            window.addSubview(view)
            attempts = 0
            return view
        }

        private func armObservation() {
            observationGeneration += 1
            let generation = observationGeneration
            let tracked = model
            withObservationTracking {
                _ = tracked.settings
                _ = tracked.isPreviewing
                _ = tracked.previewDate
                _ = tracked.channelScalars
            } onChange: { [weak self] in
                Task { @MainActor in
                    guard let self, self.observationGeneration == generation else { return }
                    self.paintTint(animated: true)
                    self.armObservation()
                }
            }

        }

        func invalidate() {
            isInvalidated = true
            observationGeneration &+= 1
            hasArmed = false
            removeTint()
        }

        private func removeTint() {
            paintGeneration &+= 1
            tintView?.layer.removeAnimation(forKey: "tint")
            tintView?.layer.compositingFilter = nil
            tintView?.removeFromSuperview()
            tintView = nil
            attempts = 0
        }

        private func paintTint(animated: Bool) {
            guard !isInvalidated else { return }
            let scalars = model.channelScalars
            let neutral = scalars == .identity
            if neutral && (!animated || tintView?.superview == nil) {
                removeTint()
                return
            }
            guard let view = neutral ? tintView : installIfNeeded() else { return }
            let target = CGColor(
                colorSpace: Self.colorSpace,
                components: [
                    CGFloat(scalars.red),
                    CGFloat(scalars.green),
                    CGFloat(scalars.blue),
                    1,
                ]
            ) ?? UIColor(
                red: CGFloat(scalars.red),
                green: CGFloat(scalars.green),
                blue: CGFloat(scalars.blue),
                alpha: 1
            ).cgColor

            paintGeneration &+= 1
            let generation = paintGeneration
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if animated {
                if neutral {
                    CATransaction.setCompletionBlock { [weak self, weak view] in
                        Task { @MainActor in
                            guard let self, let view, !self.isInvalidated,
                                  self.paintGeneration == generation,
                                  self.tintView === view,
                                  self.model.channelScalars == .identity else { return }
                            self.removeTint()
                        }
                    }
                }
                let animation = CABasicAnimation(keyPath: "backgroundColor")
                animation.fromValue = view.layer.presentation()?.backgroundColor
                    ?? view.layer.backgroundColor
                    ?? UIColor.white.cgColor
                animation.toValue = target
                animation.duration = 0.6
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                view.layer.add(animation, forKey: "tint")
            } else {
                view.layer.removeAnimation(forKey: "tint")
            }
            view.layer.backgroundColor = target
            CATransaction.commit()
        }

        private static func mainWindow() -> UIWindow? {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard let scene = scenes.first(where: \.isInFront)
                ?? scenes.first else { return nil }
            return scene.windows.first { $0.isKeyWindow } ?? scene.windows.first
        }
    }
}

extension View {
    public func installNightShiftOverlay(_ model: NightShiftSettingsModel) -> some View {
        background(NightShiftOverlayInstaller(model: model))
            .environment(model)
    }
}
#endif
