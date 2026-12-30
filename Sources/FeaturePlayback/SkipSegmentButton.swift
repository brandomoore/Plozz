#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import CoreModels
import CoreUI

enum PlaybackOverlayDestination {
    case surface, info, otherOverlay
}

struct SkipSegmentButton: View {
    let model: PlayerControlsModel
    let palette: ThemePalette
    let onSkip: () -> Void
    let onDismiss: (PlaybackOverlayDestination) -> Void
    @Environment(\.layoutDirection) private var layoutDirection
    let onPlayPause: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack {
            Spacer()
            HStack {
                if !model.upNextCard.isPresenting { Spacer() }
                if model.skipSegments.isPresentingButton, !model.controlBarVisible, let segment = model.activeSkipSegment {
                    skipControl(for: segment)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let notice = model.autoSkipNotice, !model.controlBarVisible {
                    autoSkipNotice(notice)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if model.upNextCard.isPresenting { Spacer() }
            }
            .padding(.horizontal, 60)
            .padding(.bottom, 200)
        }
        .ignoresSafeArea()
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: model.skipSegments.isPresentingButton)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: model.autoSkipNotice)
        .playerPlatformAppearance()
    }

    @ViewBuilder
    private func skipControl(for segment: MediaSegment) -> some View {
        let button = Button(action: onSkip) {
            HStack(spacing: 18) {
                Text(segment.kind.skipActionLabel)
                RemainingRing(fraction: ringFraction(for: segment), focused: focused)
            }
            .padding(.leading, 28)
            .padding(.trailing, 18)
            .padding(.vertical, 14)
        }
        .buttonStyle(SkipButtonStyle(focused: focused))
        .focused($focused)
        .onChange(of: model.skipSegments.presentation, initial: true) { _, presentation in
            focused = presentation == .focused
        }
        #if os(tvOS)
        button
            .onExitCommand { onDismiss(.surface) }
            .onPlayPauseCommand { onPlayPause() }
            .onMoveCommand { direction in
                switch direction {
                case .up: onDismiss(.surface)
                case .down: onDismiss(.info)
                case .right where layoutDirection == .leftToRight, .left where layoutDirection == .rightToLeft:
                    if model.upNextCard.isPresenting { onDismiss(.otherOverlay) }
                default: break
                }
            }
        #else
        button
        #endif
    }

    private func ringFraction(for segment: MediaSegment) -> Double {
        if model.skipMode == .autoDelay, let deadline = model.autoSkipAtSeconds {
            let remaining = deadline - model.currentSeconds
            return min(1, max(0, remaining / model.automaticSkipDelay))
        }
        return segment.remainingFraction(at: model.currentSeconds)
    }

    @ViewBuilder
    private func autoSkipNotice(_ notice: AutoSkipNotice) -> some View {
        let label = HStack(spacing: 14) {
            Image(systemName: "forward.fill")
            Text(notice.label)
        }
        .foregroundStyle(Color.primary)
        .padding(.horizontal, 28)
        .padding(.vertical, 14)

        if #available(iOS 26.0, tvOS 26.0, *), !reducePanelGlass, !reduceTransparency {
            label.background { PlayerNativeGlassSurface(Capsule(style: .continuous)) }
        } else {
            #if os(tvOS)
            label.background(Capsule().fill(PlozzFrostedSurface.playerFill(reduceTransparency: reduceTransparency)))
            #else
            if reducePanelGlass {
                label
                    .plozzFrostedBackground(Capsule(style: .continuous))
                    .plozzFrostedBorder(Capsule(style: .continuous))
            } else {
                label.background(Capsule(style: .continuous).fill(.ultraThinMaterial))
            }
            #endif
        }
    }
}

private struct RemainingRing: View {
    let fraction: Double
    let focused: Bool

    private static let strokeWidth: CGFloat = 5

    var body: some View {
        let foreground = focused ? Color.black : Color.white
        ZStack {
            Circle()
                .stroke(foreground.opacity(0.22), lineWidth: Self.strokeWidth)
            Circle()
                .trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(foreground, style: StrokeStyle(lineWidth: Self.strokeWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 38, height: 38)
        .animation(.linear(duration: 0.3), value: fraction)
    }
}

private struct SkipButtonStyle: ButtonStyle {
    let focused: Bool
    @Environment(\.playerUsesNativeGlass) private var nativeGlass
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    private var restingFill: Color {
        #if os(tvOS)
        if !nativeGlass { return PlozzFrostedSurface.playerFill(reduceTransparency: reduceTransparency) }
        #endif
        return .black.opacity(0.55)
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(focused ? Color.black : Color.white)
            .background(
                Capsule(style: .continuous)
                    .fill(focused ? Color.white : restingFill)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(focused ? 0 : 0.5), lineWidth: 1.5)
            )
            .scaleEffect(configuration.isPressed ? 0.96 : (focused ? 1.06 : 1.0))
            .shadow(color: .black.opacity(focused ? 0.4 : 0.25), radius: focused ? 18 : 8, y: 6)
            .animation(.easeOut(duration: 0.18), value: focused)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
#endif
