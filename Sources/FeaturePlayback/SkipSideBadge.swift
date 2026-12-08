#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI

/// Skip feedback while the transport stays hidden ("Show controls when skipping"
/// off): a direction arrow and the seconds moved, on the side being skipped toward.
struct SkipSideBadge: View {
    let model: SkipGestureModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack {
            if let seconds = model.badgeSeconds {
                let forward = model.hintForward
                if forward { Spacer(minLength: 0) }
                badge(seconds: seconds, forward: forward)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                if !forward { Spacer(minLength: 0) }
            }
        }
        .padding(.horizontal, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.layoutDirection, .leftToRight)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.badgeSeconds == nil)
        .allowsHitTesting(false)
    }

    private func badge(seconds: TimeInterval, forward: Bool) -> some View {
        HStack(spacing: 12) {
            if !forward { Image(systemName: "backward.fill") }
            Text(Duration.seconds(seconds), format: .units(allowed: [.hours, .minutes, .seconds], width: .narrow))
                .monospacedDigit()
            if forward { Image(systemName: "forward.fill") }
        }
        .font(.system(size: 30, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 26)
        .padding(.vertical, 14)
        .background(Capsule(style: .continuous).fill(.black.opacity(0.55)))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("player-skip-side-badge")
    }
}
#endif
