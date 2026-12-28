import SwiftUI

/// The thin watched-progress bar shown inside a Play/Resume button, between the
/// play glyph and the "… left" line. Its colours flip with the button's
/// light/dark background — dark ink on a light (focused/selected) button, light
/// ink on a dark (idle) button — so it stays legible either way.
///
/// Shared by the item-detail hero Play button (`DetailHeroView`) and the Home
/// hero Play pill (`HomeHeroView`) so the resume affordance is identical in both.
public struct ResumeProgressCapsule: View {
    /// Watched fraction (`0...1`) driving the fill width.
    public let progress: Double
    /// Whether the bar sits on a light background (dark ink) vs dark (light ink).
    public let onLight: Bool
    public var width: CGFloat
    public var height: CGFloat
    /// Smallest fill shown for any real progress (`> 0`). When enabled the fill
    /// never drops below a single dot (one bar height → a full circle), so a tiny
    /// resume position reads as an intentional start rather than a hairline sliver.
    /// Live gauges (downloads) pass `false` to stay exact at low percentages.
    public var floorsMinimumFill: Bool
    /// Lets the bar trade width with its neighbour instead of holding `width`
    /// come what may: it shrinks toward a dot when the row runs short, and takes
    /// the slack when there is some going spare.
    ///
    /// Off by default: the hero Play buttons want an exact, stable gauge. The
    /// Continue Watching chip turns it on because there the bar shares one line
    /// with the label naming the episode, and how much room that label needs
    /// changes completely from "2h 2m" to "S1, E12 · 1h 21m". A fixed bar is
    /// either a stub beside the short one or a slab crowding out the long one;
    /// a flexible bar is right for both.
    public var flexesToFitRow: Bool

    @Environment(\.plozzChromeIsFocused) private var isFocused

    public init(
        progress: Double,
        onLight: Bool,
        width: CGFloat = 150,
        height: CGFloat = 6,
        floorsMinimumFill: Bool = true,
        flexesToFitRow: Bool = false
    ) {
        self.progress = progress
        self.onLight = onLight
        self.width = width
        self.height = height
        self.floorsMinimumFill = floorsMinimumFill
        self.flexesToFitRow = flexesToFitRow
    }

    public var body: some View {
        // `onLight` is already a focus treatment on the detail Play button (a
        // focused button turns white, so the bar flips to dark ink). Only the
        // white-on-artwork path takes the resting dim.
        let track = onLight
            ? Color.black.opacity(0.22)
            : PlozzMediaChrome.track(isFocused: isFocused)
        let fill = onLight
            ? Color.black.opacity(0.85)
            : PlozzMediaChrome.foreground(isFocused: isFocused)
        Capsule()
            .fill(track)
            // Flexible between a dot and `width` when the row asks it to be, so
            // it can give space back to a long label and take it back from a
            // short one. Rigid at exactly `width` otherwise.
            .frame(
                minWidth: flexesToFitRow ? min(height * 2, width) : width,
                maxWidth: width
            )
            .frame(height: height)
            .overlay(alignment: .leading) {
                // Reads the width the bar was actually GIVEN rather than the one
                // it asked for, so a squeezed bar's fill stays a true fraction of
                // it instead of overhanging the track.
                GeometryReader { geo in
                    Capsule()
                        .fill(fill)
                        .frame(width: filledWidth(in: geo.size.width), height: height)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: onLight)
    }

    /// The fill width. Any real progress (`> 0`) shows at least a single dot (one
    /// bar height → a full circle) when `floorsMinimumFill` is set. Exactly 0
    /// shows nothing.
    private func filledWidth(in available: CGFloat) -> CGFloat {
        guard progress > 0 else { return 0 }
        let minFill = floorsMinimumFill ? height : 0
        return min(available, max(minFill, available * progress))
    }
}
