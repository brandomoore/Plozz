// Adapted from brandomoore/Mozz at 58dab0015d09a4978f2c484e072d1bc0e30f69dc.
// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
// See FeatureMusic/iOS/Mozz-NOTICE.txt.
import SwiftUI

/// Which way a transport control sends the queue. Its arrow always travels the
/// way it points.
package enum MusicSkipDirection {
    case forward, backward

    /// Screen direction of travel. The whole control is drawn facing forward and
    /// mirrored for the back button — the two glyphs are exact mirrors of each
    /// other, so one set of artwork and one set of motion covers both.
    var sign: CGFloat { self == .forward ? 1 : -1 }
}

/// The skip control, drawn as its two real parts rather than as one picture: an
/// arrow, and the end bar marking the end of the track.
///
/// The arrow slides forward and disappears *under* the bar — hard-clipped at the
/// bar's leading face, so it is progressively swallowed the way a card slides
/// under a door — shrinking toward its own tip as it goes, and gone before it
/// reaches the far side. The bar flexes as it passes beneath. The replacement
/// then sweeps in whole from off the left, growing from nothing, and the two
/// arrows can never overlap: the outgoing one has always travelled further than
/// an arrow's width by the time the incoming one is visible, so there is no
/// cross-fade and no double image.
///
/// Only the departing arrow is clipped, and only on the bar's edge. The arriving
/// one is deliberately left whole — cut from the same slot, it was uncovered
/// edge-first as though sliding out from behind something, when what it should
/// look like is an arrow arriving from off to the side.
///
/// The rest of the detail is about the departing arrow's last moments. The clip
/// sits *flush* with the bar's face: cut a unit short of it, the tall sliver of
/// the arrow's flat back edge is stranded in the gap and reads as a second line.
/// And it shrinks on *both* axes on the way out, because a clip alone only
/// narrows it — leaving a tall, thin remnant that reads as the bar thickening
/// rather than as an arrow going under it.
///
/// Driven by the engine's transport counter rather than by this button's own
/// tap, so a skip from the Lock Screen, CarPlay, a headphone remote, or a track
/// simply ending animates exactly like a press here.
package struct MusicSkipGlyph<Arrow: View, Stop: View>: View {
    let size: CGFloat
    let travel: MusicSkipDirection
    /// The direction and counter of the engine's most recent transport move.
    let direction: MusicSkipDirection
    let generation: Int
    let arrow: Arrow
    let stop: Stop
    package enum Shape { case arrowAndBar, doubleArrow }
    let shape: Shape
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    package init(size: CGFloat, travel: MusicSkipDirection, direction: MusicSkipDirection, generation: Int,
                 arrow: Arrow, stop: Stop, shape: Shape) {
        self.size = size
        self.travel = travel
        self.direction = direction
        self.generation = generation
        self.arrow = arrow
        self.stop = stop
        self.shape = shape
    }

    @State private var run = 0

    // Distances are in the artwork's own 24pt grid (see `player-skip-arrow.svg`,
    // where the arrow occupies x 3–16.5 and the bar x 19–21), so the motion is
    // expressed in the glyph's geometry rather than in arbitrary points.
    private var unit: CGFloat { size / 24 }
    /// The bar's leading face — where the arrow is cut off, exactly flush.
    private var split: CGFloat { shape == .doubleArrow ? 0.5 : 19 / 24 }
    /// Far enough that the arrow's back edge finishes level with the bar's face,
    /// so it ends the run completely hidden beneath it.
    private var exit: CGFloat { shape == .doubleArrow ? 12 : 16 }
    /// Far enough back that the replacement starts entirely outside the glyph,
    /// so the slot hides it until it begins to sweep in. Comfortably more than
    /// an arrow's width, which is what guarantees the two never overlap.
    private var entry: CGFloat { exit + 1 }

    /// The exit is quick and finishes early — the arrow is gone under the bar
    /// long before the replacement is home — which is what stops the pair
    /// reading as a cross-fade.
    ///
    /// It gets a slightly larger share of the run than it strictly needs, so
    /// that on a 60Hz screen the departure still lands across a comfortable
    /// number of frames. It is the shortest phase of the animation and so the
    /// first to look stepped where there is no ProMotion.
    private var exitEnds: Double { 0.55 }
    /// The entry starts while the exit is still finishing. They can safely run
    /// together because they are always more than an arrow's width apart.
    private var entryBegins: Double { 0.3 }

    package var body: some View {
        Color.clear
            .frame(width: size, height: size)
            // An overlay so the incoming arrow can start outside the glyph box
            // without widening it and pushing the transport row apart.
            .keyframeAnimator(initialValue: 0.0, trigger: run) { content, progress in
                content.overlay { glyph(reduceMotion ? 0 : progress) }
            } keyframes: { _ in
                MoveKeyframe(0.0)
                SpringKeyframe(1.0, spring: .init(response: 0.425, dampingRatio: 0.8))
            }
            .onChange(of: generation) { _, _ in
                guard travel == direction, !reduceMotion else { return }
                run &+= 1
            }
    }

    private func glyph(_ progress: Double) -> some View {
        ZStack {
            departingArrow(ramp(progress, from: 0, to: exitEnds))
            // Unmasked, so it arrives whole.
            arrivingArrow(progress)
            endBar(progress)
        }
        // Drawn facing forward; the back button is the same thing mirrored.
        .scaleEffect(x: travel.sign, y: 1)
    }

    /// The arrow on its way out: sliding forward, shrinking toward its own tip —
    /// the edge leading into the bar — so it looks drawn through the stop rather
    /// than dimming where it stands.
    ///
    /// This is the only part that is clipped, and only on one edge: the bar's
    /// leading face, so the arrow slides underneath rather than across it.
    /// Scaling both axes is what keeps that clean. The clip alone only narrows
    /// the arrow, leaving a tall thin remnant that reads as the bar thickening;
    /// shrinking its height in step keeps it arrow-proportioned all the way
    /// down until it is simply small. A light fade smooths away the last of it.
    private func departingArrow(_ exitProgress: Double) -> some View {
        arrow
            .scaleEffect(1 - ramp(exitProgress, from: 0.15, to: 0.9),
                         anchor: tipAnchor)
            .offset(x: exit * unit * exitProgress)
            .opacity(1 - ramp(exitProgress, from: 0.55, to: 0.88))
            // Framed before masking: a bare glyph would size the mask to itself
            // rather than to the grid the bar's position is measured on.
            .frame(width: size, height: size)
            .mask { barClip }
    }

    /// The replacement, growing from nothing as it sweeps in.
    ///
    /// Deliberately unclipped. Revealing it through the same slot as the
    /// departing arrow meant it was uncovered edge-first, as though sliding out
    /// from behind something — when what it should look like is an arrow
    /// arriving, whole, from off to the side. It is free to overhang the glyph
    /// box while it travels: at that point it is still small, it stays well
    /// inside the button's own touch target, and the two arrows never come
    /// close enough to overlap.
    private func arrivingArrow(_ handover: Double) -> some View {
        arrow
            .scaleEffect(ramp(handover, from: entryBegins, to: 0.94))
            .offset(x: -entry * unit
                * (1 - ramp(handover, from: entryBegins, to: 1)))
    }

    /// The arrow's own tip on the glyph grid, as a fraction of the frame — the
    /// point the departing arrow collapses into.
    private var tipAnchor: UnitPoint { UnitPoint(x: shape == .doubleArrow ? 0.5 : 16.5 / 24, y: 0.5) }

    /// Solid up to the bar's leading face and nothing beyond it, so a departing
    /// arrow is progressively swallowed as it slides under.
    ///
    /// Flush with the bar, deliberately. An earlier version cut a unit short of
    /// it, and the tall sliver of the arrow's flat back edge stranded in that
    /// gap is what read as a second line; touching the bar, the same sliver
    /// reads as the bar itself.
    private var barClip: some View {
        LinearGradient(
            stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: split),
                .init(color: .clear, location: split),
                .init(color: .clear, location: 1),
            ],
            startPoint: .leading, endPoint: .trailing
        )
    }

    /// The stop reacting as the arrow disappears beneath it: shoved a little,
    /// squashed against the impact and springing taller, then settling. It holds
    /// its position the rest of the time — a stop that wanders isn't a stop.
    private func endBar(_ handover: Double) -> some View {
        let hit = impact(handover)
        return stop
            .scaleEffect(x: 1 - 0.18 * hit, y: 1 + 0.14 * hit, anchor: .center)
            .offset(x: 1.1 * unit * hit)
    }

    /// How hard the bar is being struck. Rises as the arrow reaches it, peaks
    /// while it is being swallowed, then rings out.
    private func impact(_ handover: Double) -> Double {
        let window = ramp(handover, from: 0.05, to: 0.55)
        guard window > 0, window < 1 else { return 0 }
        return pow(sin(.pi * window), 1.5)
    }

    /// A 0→1 ramp across a window of the hand-over, clamped at both ends.
    private func ramp(_ value: Double, from start: Double, to end: Double) -> Double {
        min(1, max(0, (value - start) / (end - start)))
    }
}
