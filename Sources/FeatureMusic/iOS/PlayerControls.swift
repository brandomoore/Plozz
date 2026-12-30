// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
#if os(iOS)
import SharedRendering
import SwiftUI

enum PlayerControlMetrics {
    static let utilityGlyph: CGFloat = 26
    static let routeGlyph: CGFloat = 22
    static let skipGlyph: CGFloat = 40
    static let playGlyph: CGFloat = 60

    static let minHit: CGFloat = 44
    static let skipHit: CGFloat = 56
    static let playHit: CGFloat = 72
}

extension View {
    func playerHitTarget(_ size: CGFloat = PlayerControlMetrics.minHit) -> some View {
        frame(minWidth: size, minHeight: size)
            .contentShape(Rectangle())
    }
}

struct PlayerIconButton: View {
    let glyph: AppIcon
    var glyphSize: CGFloat = PlayerControlMetrics.utilityGlyph
    var hitSize: CGFloat = PlayerControlMetrics.minHit
    var tint: Color = .primary
    var isEnabled: Bool = true
    var haptics: Bool = true
    var isActive: Bool = false
    let label: LocalizedStringResource
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            glyph.styled(size: glyphSize)
                .playerHitTarget(hitSize)
                .background { activeBackdrop }
        }
        .buttonStyle(PlayerButtonStyle(haptic: haptics, washDiameter: glyphSize + 20))
        .foregroundStyle(tint)
        .opacity(isEnabled ? 1 : 0.35)
        .disabled(!isEnabled)
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var activeBackdrop: some View {
        Circle()
            .fill(.primary.opacity(0.16))
            .overlay { Circle().stroke(.primary.opacity(0.12), lineWidth: 0.5) }
            .frame(width: backdropSize, height: backdropSize)
            .scaleEffect(isActive ? 1 : 0.72)
            .opacity(isActive ? 1 : 0)
            .animation(.spring(response: 0.32, dampingFraction: 0.78), value: isActive)
    }

    private var backdropSize: CGFloat { glyphSize + 23 }
}

struct PlayerButtonStyle: ButtonStyle {
    var haptic: Bool = true
    var showsWash: Bool = true
    var washDiameter: CGFloat?

    static let minimumHold = MusicButtonPress.minimumHold
    static func spring(down: Bool) -> Animation { down ? MusicButtonPress.downSpring : MusicButtonPress.upSpring }

    static let pressScale = MusicButtonPress.pressScale
    static let pressOpacity: Double = 0.6
    static let pressHaptic = SensoryFeedback.impact(weight: .medium, intensity: 0.9)
    static let washOpacity: Double = 0.13
    static let washRestScale = MusicButtonPress.washRestScale
    static let washSpring = MusicButtonPress.washSpring
    static let washInset: CGFloat = 10

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(MusicButtonPress(pressed: configuration.isPressed, opacity: Self.pressOpacity,
                                       wash: showsWash ? .primary.opacity(Self.washOpacity) : .clear,
                                       diameter: washDiameter))
            .sensoryFeedback(trigger: configuration.isPressed) { _, pressed in
                (haptic && pressed) ? Self.pressHaptic : nil
            }
    }
}

struct TransportSkipButton: View {
    let travel: MusicSkipDirection
    let direction: MusicSkipDirection
    let generation: Int
    var isEnabled: Bool = true
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            let size = PlayerControlMetrics.skipGlyph
            MusicSkipGlyph(size: size, travel: travel, direction: direction, generation: generation,
                           arrow: AppIcon.skipArrow.styled(size: size), stop: AppIcon.skipBar.styled(size: size),
                           shape: .arrowAndBar)
                .playerHitTarget(PlayerControlMetrics.skipHit)
        }
        .buttonStyle(PlayerButtonStyle(washDiameter: PlayerControlMetrics.skipGlyph + 20))
        .foregroundStyle(.primary)
        .opacity(isEnabled ? 1 : 0.35)
        .disabled(!isEnabled)
        .accessibilityLabel(label)
    }
}

/// Custom template glyphs don't support the symbol replacement effect, so the play and pause images
/// need separate layers.
struct PlayPauseButton: View {
    let playing: Bool
    var buffering: Bool = false
    var glyphSize: CGFloat = PlayerControlMetrics.playGlyph
    var hitSize: CGFloat = PlayerControlMetrics.playHit
    let action: () -> Void
    @State private var loadingDelayElapsed = false

    private var showsLoading: Bool { buffering && loadingDelayElapsed }
    private var showsPause: Bool { (playing || buffering) && !showsLoading }

    var body: some View {
        Button(action: action) {
            ZStack {
                MusicPlayPauseGlyph(playing: playing || buffering, loading: showsLoading,
                                    play: AppIcon.play.styled(size: glyphSize),
                                    pause: AppIcon.pause.styled(size: glyphSize))
                ProgressView()
                    .controlSize(hitSize < PlayerControlMetrics.playHit ? .small : .large)
                    .opacity(showsLoading ? 1 : 0)
            }
            .animation(.easeInOut(duration: 0.2), value: showsLoading)
            .playerHitTarget(hitSize)
        }
        .buttonStyle(PlayerButtonStyle(showsWash: false))
        .foregroundStyle(.primary)
        .accessibilityLabel(showsLoading ? "Loading" : (showsPause ? "Pause" : "Play"))
        .task(id: buffering) {
            loadingDelayElapsed = false
            guard buffering else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            loadingDelayElapsed = true
        }
    }
}

#endif
