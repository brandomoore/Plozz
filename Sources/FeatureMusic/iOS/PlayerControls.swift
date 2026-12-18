// Adapted from brandomoore/Mozz at 58dab0015d09a4978f2c484e072d1bc0e30f69dc.
// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
// See Mozz-NOTICE.txt. Plozz adapters retain the original player motion and geometry.
#if os(iOS)
import SharedRendering
import SwiftUI

/// Shared sizing for the Now Playing controls so every button is visually
/// consistent and meets Apple's 44×44pt minimum hit target (HIG). Keeping the
/// numbers in one place means the utility icons (rating, overflow, AirPlay,
/// lyrics, queue) stay the same size, while the transport glyphs form a clear
/// hierarchy: skip < play/pause.
enum PlayerControlMetrics {
    /// One consistent glyph size for the "utility" controls — the rating star /
    /// like heart, the overflow menu, the AirPlay route, lyrics, and the queue
    /// toggle. Sized so they read clearly without competing with transport.
    static let utilityGlyph: CGFloat = 26
    /// The output-route (AirPlay / device) glyph is a real SF Symbol, not one of the
    /// thin-stroke Tabler template icons its neighbours use — at the same nominal
    /// point size its heavier, wider body reads noticeably larger. Size it a touch
    /// smaller so it sits visually level with the lyrics/queue icons beside it.
    static let routeGlyph: CGFloat = 22
    /// Skip-back / skip-forward: larger than the utility icons.
    static let skipGlyph: CGFloat = 40
    /// Play / pause: the largest control on the player.
    static let playGlyph: CGFloat = 60

    /// Apple's minimum recommended hit target. Every control is padded to at
    /// least this square so it's comfortable to tap.
    static let minHit: CGFloat = 44
    /// Roomier hit target for the skip buttons (they sit between big neighbours).
    static let skipHit: CGFloat = 56
    /// Play/pause hit target — the biggest, matching its prominence.
    static let playHit: CGFloat = 72
}

extension View {
    /// Centre the view in a square that's at least `size` on a side and make the
    /// whole square tappable — the visible glyph keeps its own size while the
    /// touch target grows to meet the accessibility minimum.
    func playerHitTarget(_ size: CGFloat = PlayerControlMetrics.minHit) -> some View {
        frame(minWidth: size, minHeight: size)
            .contentShape(Rectangle())
    }
}

/// A reusable icon button for the Now Playing player. Renders `glyph` at
/// `glyphSize`, centred in a `hitSize` square so it always meets the touch-target
/// minimum, with a consistent tint, disabled dimming, and an accessibility label.
///
/// `isActive` marks a toggle whose surface is currently showing (lyrics, queue),
/// drawing a quiet wash behind the glyph.
struct PlayerIconButton: View {
    let glyph: AppIcon
    var glyphSize: CGFloat = PlayerControlMetrics.utilityGlyph
    var hitSize: CGFloat = PlayerControlMetrics.minHit
    var tint: Color = .primary
    var isEnabled: Bool = true
    var haptics: Bool = true
    /// Whether this control's surface is open. Draws the selected backdrop so the
    /// state is legible at a glance rather than only from a tint shift.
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

    /// The selected-state wash: the same fixed light fill + hairline the audio
    /// format badge uses, as a circle around the glyph.
    ///
    /// A fixed `.primary` wash rather than a material, for the same reason as that
    /// badge — the player's backdrop is sampled from the artwork, and a material
    /// blurs it into something muddy on dark covers.
    private var activeBackdrop: some View {
        Circle()
            .fill(.primary.opacity(0.16))
            .overlay { Circle().stroke(.primary.opacity(0.12), lineWidth: 0.5) }
            .frame(width: backdropSize, height: backdropSize)
            // Grown into place rather than simply faded, so the toggle feels like
            // it is switching on.
            .scaleEffect(isActive ? 1 : 0.72)
            .opacity(isActive ? 1 : 0)
            .animation(.spring(response: 0.32, dampingFraction: 0.78), value: isActive)
    }

    /// Sized off the glyph so it stays concentric at any icon size, with enough
    /// margin that the wash reads as a surface the icon sits on rather than a
    /// tight outline around it.
    ///
    /// Not clamped to the hit target: this is a `background`, so it takes no part
    /// in layout and is free to be a little larger than the 44pt square the touch
    /// area needs.
    private var backdropSize: CGFloat { glyphSize + 23 }
}

/// A tactile press style shared by every player button: a firm scale-down, a
/// optional soft wash behind the glyph, and a haptic tap on press-down, springing back
/// on release.
///
/// The press deliberately does **not** follow `isPressed` directly. A real tap
/// lasts 60–100ms, which is shorter than the spring takes to travel — so a
/// button driven straight off `isPressed` gets yanked back before it has
/// visibly moved, and only looks animated if you hold it down. Here the down
/// state is latched for a minimum beat, so the quickest tap still plays the
/// whole compress → release.
///
/// `haptic` can be turned off per-button (e.g. the queue toggle, whose big morph
/// animation is feedback enough) without losing the press animation.
struct PlayerButtonStyle: ButtonStyle {
    var haptic: Bool = true
    var showsWash: Bool = true
    /// Diameter of the wash drawn behind the glyph while the finger is down.
    /// `nil` lets it fill the button's own hit target.
    var washDiameter: CGFloat?

    /// How long a press stays on screen even once the finger has lifted. Short
    /// enough to never feel laggy, long enough to be seen.
    static let minimumHold: TimeInterval = 0.13
    /// Going down: immediate and firm.
    static let downSpring = Animation.spring(response: 0.15, dampingFraction: 0.9)
    /// Coming back: looser, and overshooting, so letting go reads as a pop
    /// rather than a slow deflate.
    static let upSpring = Animation.spring(response: 0.4, dampingFraction: 0.5)
    /// Asymmetric on purpose — see the two springs above.
    static func spring(down: Bool) -> Animation { down ? downSpring : upSpring }

    // The look of a press. Shared so that controls which can't use this style —
    // the rating star, which needs its own drag gesture — still feel identical
    // under the finger rather than merely similar.

    /// How far a control compresses under the finger.
    static let pressScale: CGFloat = 0.82
    /// How far it dims.
    static let pressOpacity: Double = 0.6
    /// The tap felt on contact.
    static let pressHaptic = SensoryFeedback.impact(weight: .medium, intensity: 0.9)
    /// The wash's fill, its resting size, and the spring it grows on.
    static let washOpacity: Double = 0.13
    static let washRestScale: CGFloat = 0.6
    static let washSpring = Animation.spring(response: 0.28, dampingFraction: 0.72)
    /// How far the wash reaches beyond the glyph it sits behind. The explicit
    /// `washDiameter` above exists because a button's label includes its hit
    /// target, so a wash that simply hugged the label would balloon to 44pt or
    /// more; controls that pass their bare glyph can inset by this instead.
    static let washInset: CGFloat = 10

    func makeBody(configuration: Configuration) -> some View {
        PressBody(configuration: configuration, haptic: haptic, showsWash: showsWash, washDiameter: washDiameter)
    }

    /// A real `View` rather than a modifier chain, so it can own the latch state.
    private struct PressBody: View {
        let configuration: ButtonStyleConfiguration
        let haptic: Bool
        let showsWash: Bool
        let washDiameter: CGFloat?

        /// What the animation follows — deliberately not `isPressed` (see above).
        @State private var down = false
        @State private var pressedAt = Date.now
        @State private var pendingLift: DispatchWorkItem?

        var body: some View {
            configuration.label
                .scaleEffect(down ? PlayerButtonStyle.pressScale : 1)
                .opacity(down ? PlayerButtonStyle.pressOpacity : 1)
                .background { if showsWash { wash } }
                .animation(PlayerButtonStyle.spring(down: down), value: down)
                .onChange(of: configuration.isPressed) { _, pressed in
                    if pressed { press() } else { lift() }
                }
                // Fire only on press-down (nil on release), so the tap lands the
                // instant the finger makes contact.
                .sensoryFeedback(trigger: configuration.isPressed) { _, pressed in
                    (haptic && pressed) ? PlayerButtonStyle.pressHaptic : nil
                }
        }

        /// A quiet circular wash — the same vocabulary as the toggle's selected
        /// backdrop, so a press reads as the control lighting up rather than as
        /// a new kind of decoration.
        private var wash: some View {
            Circle()
                .fill(.primary.opacity(PlayerButtonStyle.washOpacity))
                .frame(width: washDiameter, height: washDiameter)
                .scaleEffect(down ? 1 : PlayerButtonStyle.washRestScale)
                .opacity(down ? 1 : 0)
                .animation(PlayerButtonStyle.washSpring, value: down)
                .allowsHitTesting(false)
        }

        private func press() {
            pendingLift?.cancel()
            pendingLift = nil
            pressedAt = .now
            down = true
        }

        /// Let go — but not before the press has been on screen long enough to see.
        private func lift() {
            let remaining = PlayerButtonStyle.minimumHold
                - Date.now.timeIntervalSince(pressedAt)
            guard remaining > 0 else { down = false; return }
            let work = DispatchWorkItem { down = false }
            pendingLift = work
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
        }
    }
}

/// A transport skip button: the tactile press every player control shares, plus
/// an arrow that drives into the end bar when the queue actually moves.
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

/// The primary play / pause button. The two glyphs cross-fade and scale into one
/// another on every toggle (a clean morph rather than an instant icon swap),
/// while `PlayerButtonStyle` adds the press-down feedback. Custom template
/// glyphs can't use `.symbolEffect(.replace)`, so the morph is built from a
/// stacked pair.
///
/// Deliberately no rotation: spinning a play triangle says nothing about
/// becoming a pause, and reads as an effect running over the icon rather than
/// the icon changing. Scale and fade are the honest description of a swap.
struct PlayPauseButton: View {
    let playing: Bool
    /// Asked to play and waiting for sound — the first song after a cold launch,
    /// or a stream recovering. Keep Pause available immediately, but only show
    /// a spinner after one uninterrupted second of waiting. Tapping still cancels.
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
                AppIcon.play.styled(size: glyphSize)
                    .opacity(playing || buffering ? 0 : 1)
                    .scaleEffect(playing || buffering ? 0.62 : 1)
                AppIcon.pause.styled(size: glyphSize)
                    .opacity(showsPause ? 1 : 0)
                    .scaleEffect(showsPause ? 1 : 0.62)
                ProgressView()
                    .controlSize(hitSize < PlayerControlMetrics.playHit ? .small : .large)
                    .opacity(showsLoading ? 1 : 0)
            }
            // Enough bounce to feel alive; the incoming glyph settles just past
            // its mark and back, which is what sells it as a physical switch.
            // Kept a touch quicker than the skip's hand-over: this is direct
            // feedback on a toggle, where the skip is a transition between two
            // tracks. Close enough that the row still reads as one family.
            .animation(.spring(response: 0.4, dampingFraction: 0.62), value: playing || buffering)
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
