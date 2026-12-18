// Adapted from brandomoore/Mozz at 58dab0015d09a4978f2c484e072d1bc0e30f69dc.
// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
// See FeatureMusic/iOS/Mozz-NOTICE.txt.
import SwiftUI

package struct MusicButtonPress: ViewModifier {
    package static let minimumHold: TimeInterval = 0.13
    package static let pressScale: CGFloat = 0.82
    package static let downSpring = Animation.spring(response: 0.15, dampingFraction: 0.9)
    package static let upSpring = Animation.spring(response: 0.4, dampingFraction: 0.5)
    package static let washSpring = Animation.spring(response: 0.28, dampingFraction: 0.72)
    package static let washRestScale: CGFloat = 0.6
    package static let playPauseSpring = Animation.spring(response: 0.4, dampingFraction: 0.62)

    let pressed: Bool
    let scale: CGSize
    let anchor: UnitPoint
    let opacity: Double
    let wash: Color
    let diameter: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pressedAt: ContinuousClock.Instant?

    package init(pressed: Bool, scale: CGSize? = nil, anchor: UnitPoint = .center, opacity: Double = 1,
                 wash: Color, diameter: CGFloat?) {
        self.pressed = pressed
        self.scale = scale ?? CGSize(width: Self.pressScale, height: Self.pressScale)
        self.anchor = anchor
        self.opacity = opacity
        self.wash = wash
        self.diameter = diameter
    }

    package func body(content: Content) -> some View {
        let down = pressed || (!reduceMotion && pressedAt != nil)
        content
            .scaleEffect(down ? scale : CGSize(width: 1, height: 1), anchor: anchor)
            .opacity(down ? opacity : 1)
            .background {
                Circle().fill(wash)
                    .frame(width: diameter, height: diameter)
                    .scaleEffect(down ? 1 : Self.washRestScale)
                    .opacity(down ? 1 : 0)
                    .animation(reduceMotion ? nil : Self.washSpring, value: down)
                    .allowsHitTesting(false)
            }
            .animation(reduceMotion ? nil : (down ? Self.downSpring : Self.upSpring), value: down)
            .onChange(of: pressed) { _, pressed in
                if pressed { pressedAt = .now }
            }
            // Hold only the visual feedback, never the action. A second press cancels the release.
            .task(id: pressed) {
                guard !pressed, let start = pressedAt else { return }
                if !reduceMotion {
                    do { try await Task.sleep(until: start + .seconds(Self.minimumHold), clock: .continuous) }
                    catch { return }
                }
                guard !Task.isCancelled, pressedAt == start else { return }
                pressedAt = nil
            }
    }
}

package struct MusicPlayPauseGlyph<Play: View, Pause: View>: View {
    let playing: Bool
    let loading: Bool
    let play: Play
    let pause: Pause
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    package init(playing: Bool, loading: Bool = false, play: Play, pause: Pause) {
        self.playing = playing
        self.loading = loading
        self.play = play
        self.pause = pause
    }

    package var body: some View {
        ZStack {
            play.opacity(playing ? 0 : 1).scaleEffect(playing ? 0.62 : 1)
            pause.opacity(playing && !loading ? 1 : 0).scaleEffect(playing && !loading ? 1 : 0.62)
        }
        .animation(reduceMotion ? nil : MusicButtonPress.playPauseSpring, value: playing)
    }
}
