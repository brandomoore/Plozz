#if canImport(SwiftUI)
import CoreModels
import SwiftUI

/// The legibility wash behind artwork chrome.
///
/// One definition so every surface that draws controls on artwork darkens it the
/// same way — and so those controls can stay FLAT. Per-element drop shadows were
/// doing this job before, which made each control carry its own halo and read as
/// a sticker sitting on the image rather than part of it.
///
/// The two-ended vertical form is taken from the iOS episode rows, which had it
/// first and had it right: controls live in the top and bottom bands, so darken
/// exactly those and leave the subject in the middle untouched. (A radial wash
/// from one corner — the earlier tvOS treatment — dims the subject on its way
/// across the frame and only ever protects one corner.)
public struct MediaArtworkChromeScrim: View, Equatable {
    private let hasTopChrome: Bool
    private let hasBottomChrome: Bool
    private let bottomStart: CGFloat
    private let bottomDepth: CGFloat
    private var edgeOutset: CGFloat = 0

    package func extendingEdges(by outset: CGFloat) -> Self {
        var result = self
        result.edgeOutset = max(0, outset)
        return result
    }

    /// - Parameter bottomStart: where the bottom ramp begins, as a fraction of
    ///   the artwork's height. The default half-way point suits a card whose
    ///   chrome sits directly on the picture.
    /// - Parameter bottomDepth: how dark that ramp gets at the very bottom edge.
    ///   The default is the depth chrome needs when nothing else is darkening the
    ///   artwork; a caller that lays down its own wash over the same region (a
    ///   Continue Watching card and its reflection — see ``ExtendedArtworkFill``)
    ///   passes less, because the two compound and would otherwise reach black.
    public init(
        top: Bool,
        bottom: Bool,
        bottomStart: CGFloat = 0.52,
        bottomDepth: CGFloat = 0.78
    ) {
        self.hasTopChrome = top
        self.hasBottomChrome = bottom
        self.bottomStart = min(0.95, max(0.2, bottomStart))
        self.bottomDepth = min(1, max(0, bottomDepth))
    }

    public var body: some View {
        Group {
            if edgeOutset > 0 {
                GeometryReader { geometry in
                    let height = geometry.size.height + 2 * edgeOutset
                    // Extend edge colors without shifting the fade inside the artwork.
                    LinearGradient(stops: stops.map {
                        .init(color: $0.color, location: ($0.location * geometry.size.height + edgeOutset) / height)
                    }, startPoint: .top, endPoint: .bottom)
                    .frame(width: geometry.size.width + 2 * edgeOutset, height: height)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
            } else {
                LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            }
        }
        .allowsHitTesting(false)
    }

    /// The bottom stop has to be dark enough that chrome sitting on it reads the
    /// SAME on a black poster and a white one. The chrome's own tones are fixed
    /// (see ``PlozzMediaChrome``), so any variance left in this backdrop shows up
    /// directly as the text looking bright on one card and washed out on the next
    /// — which is exactly what a translucent 0.58 did over pale artwork. Deeper,
    /// and starting its ramp higher, gives a consistent bed to read against.
    ///
    /// Both ramps are **eased** rather than straight lines. A linear ramp changes
    /// at a constant rate, so where it begins the rate goes from nothing to
    /// something within one row, and the eye reads that as an edge drawn across
    /// the artwork. Easing in from zero slope (see ``ArtworkGradientRamp``) makes
    /// the darkening start where it is too slight to notice, which is the only
    /// way it can start without announcing itself.
    package var stops: [Gradient.Stop] {
        Self.gradientStops(top: hasTopChrome, bottom: hasBottomChrome, bottomStart: bottomStart, bottomDepth: bottomDepth)
    }

    package nonisolated static func gradientStops(
        top hasTopChrome: Bool,
        bottom hasBottomChrome: Bool,
        bottomStart: CGFloat = 0.52,
        bottomDepth: CGFloat = 0.78
    ) -> [Gradient.Stop] {
        let quiet = min(0.34, bottomStart)
        var stops: [Gradient.Stop] = []
        if hasTopChrome {
            stops += ArtworkGradientRamp.fadingStops(peak: 0.5, from: 0, to: quiet)
        } else {
            stops.append(.init(color: .clear, location: 0))
            stops.append(.init(color: .clear, location: quiet))
        }
        stops.append(.init(color: .clear, location: bottomStart))
        if hasBottomChrome {
            stops += ArtworkGradientRamp.stops(peak: bottomDepth, from: bottomStart, to: 1)
        } else {
            stops.append(.init(color: .clear, location: 1))
        }
        return stops
    }
}
#endif
