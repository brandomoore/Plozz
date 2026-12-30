#if canImport(SwiftUI)
import SwiftUI

/// What a groove measures: a number against a range, or the hours of a night on a line that runs noon to noon.
enum SonosGrooveScale: Equatable {
    case levels(range: ClosedRange<Int>, signed: Bool, reach: Int)
    /// The hours the night covers, drawn on a line from noon to noon so the night sits in the middle.
    case hours(from: Int, to: Int)
}

/// Where everything sits on a groove, in points. A direct port of the design's `track()`.
///
/// Every groove is the same length, so neutral points line up down the table. A gap marks a point that
/// matters: each level when there are only a few, neutral when a setting goes both ways, or the point a
/// setting can't be taken past. The fill runs from neutral to the value, and the thumb is a bead of glass.
struct SonosGrooveGeometry: Equatable {
    var scale: SonosGrooveScale
    var value: Int
    var length: CGFloat
    var padding: CGFloat

    static let cap: CGFloat = 13

    var width: CGFloat { length + 2 * padding }
    var x1: CGFloat { padding }
    var x2: CGFloat { padding + length }
    var g0: CGFloat { x1 - Self.cap }
    var g1: CGFloat { x2 + Self.cap }

    private var steps: Int {
        switch scale {
        case let .levels(range, _, _): range.upperBound - range.lowerBound
        case .hours: 24
        }
    }
    /// A handful of levels: the groove is cut into one piece per level.
    private var isFew: Bool { steps < 10 }

    private func edge(_ index: Int) -> CGFloat { (g0 + (g1 - g0) * CGFloat(index) / CGFloat(steps)).rounded() }
    private func at(_ index: Int) -> CGFloat {
        isFew ? min(max(edge(index), x1), x2) : (x1 + length * CGFloat(index) / CGFloat(steps)).rounded()
    }
    private func index(of value: Int) -> Int {
        switch scale {
        case let .levels(range, _, _): value - range.lowerBound
        case .hours: (value + 12) % 24
        }
    }
    private func position(_ value: Int) -> CGFloat { at(index(of: value)) }

    /// Where the thumb sits.
    var thumb: CGFloat { position(value) }

    /// Neutral: zero for a signed setting, noon for the hours.
    private var zero: CGFloat {
        switch scale {
        case let .levels(range, signed, _): at(signed ? -range.lowerBound : 0)
        case .hours: at(12)
        }
    }

    /// The stretches that are filled.
    var spans: [ClosedRange<CGFloat>] {
        switch scale {
        case let .hours(from, to):
            let a = position(from), b = position(to)
            return a <= b ? [a...b] : [a...g1, g0...b]
        case let .levels(_, signed, _):
            if signed { return [min(zero, thumb)...max(zero, thumb)] }
            let end: CGFloat = isFew ? (index(of: value) == steps ? g1 : edge(index(of: value))) : thumb
            return [g0...max(g0, end)]
        }
    }

    /// Where a setting can't be taken past its own range (Start volume), if it has such a point.
    var stop: CGFloat? {
        guard case let .levels(range, _, reach) = scale, reach < range.upperBound else { return nil }
        return position(reach)
    }

    /// The edges of the pieces the groove is cut into, ends included.
    var cuts: [CGFloat] {
        var inner: [CGFloat] = []
        if isFew {
            inner = (1..<max(steps, 1)).map { edge($0) }
        } else if case let .levels(_, signed, _) = scale, signed {
            inner = [zero]
        } else if let stop {
            inner = [stop]
        }
        return [g0] + inner + [g1]
    }

    /// The pieces, with their gap (2 points off each cut) and where the fill falls inside them.
    var pieces: [Piece] {
        let ends = cuts
        let last = ends.count - 2
        return (0...last).map { i in
            let a = ends[i] + (i > 0 ? 2 : 0)
            let b = ends[i + 1] - (i < last ? 2 : 0)
            let filled = spans.compactMap { span -> ClosedRange<CGFloat>? in
                let lo = max(a, span.lowerBound), hi = min(b, span.upperBound)
                return hi > lo ? lo...hi : nil
            }
            return Piece(start: a, end: b, isFirst: i == 0, isLast: i == last, isBeyondStop: stop != nil && i == last, fills: filled)
        }
    }

    struct Piece: Equatable {
        var start: CGFloat
        var end: CGFloat
        var isFirst: Bool
        var isLast: Bool
        var isBeyondStop: Bool
        var fills: [ClosedRange<CGFloat>]
    }

    /// The value a tap at `x` (0…width) would pick, clamped into the range it can take.
    func value(atX x: CGFloat) -> Int {
        let fraction = min(max((x - x1) / length, 0), 1)
        switch scale {
        case let .levels(range, _, reach):
            let raw = range.lowerBound + Int((fraction * CGFloat(steps)).rounded())
            return min(max(raw, range.lowerBound), reach)
        case .hours:
            return (Int((fraction * 24).rounded()) + 12) % 24
        }
    }
}

/// The slim, flat groove: pieces of a faint track, a brighter fill, and a thumb that is a bead of glass.
/// `isOpen` grows the bead (it is the focus); `isFocusedPlate` flips everything dark for the white plate.
struct SonosGroove: View {
    let geometry: SonosGrooveGeometry
    var isOpen = false
    var isOnPlate = false
    var compact = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.sonosReduceTransparency) private var carriedReduceTransparency
    private var reduceTransparency: Bool { systemReduceTransparency || carriedReduceTransparency }

    init(geometry: SonosGrooveGeometry, isOpen: Bool = false, isOnPlate: Bool = false, compact: Bool = false) {
        self.geometry = geometry
        self.isOpen = isOpen
        self.isOnPlate = isOnPlate
        self.compact = compact
    }

    var body: some View {
        let ink = SonosInk(scheme: scheme)
        let track = isOnPlate ? ink.onPlateText(0.3) : ink.text(0.11)
        let far = isOnPlate ? ink.onPlateText(0.13) : ink.text(0.05)
        let fill = isOnPlate ? ink.onPlate : ink.text(0.56)
        ZStack(alignment: .topLeading) {
            ForEach(Array(geometry.pieces.enumerated()), id: \.offset) { _, piece in
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(piece.isBeyondStop ? far : track)
                    ForEach(Array(piece.fills.enumerated()), id: \.offset) { _, span in
                        Rectangle().fill(fill)
                            .frame(width: span.upperBound - span.lowerBound, height: 6)
                            .offset(x: span.lowerBound - piece.start)
                    }
                }
                .frame(width: max(0, piece.end - piece.start), height: 6)
                .clipShape(UnevenRoundedRectangle(
                    topLeadingRadius: piece.isFirst ? 3 : 1.5, bottomLeadingRadius: piece.isFirst ? 3 : 1.5,
                    bottomTrailingRadius: piece.isLast ? 3 : 1.5, topTrailingRadius: piece.isLast ? 3 : 1.5,
                    style: .continuous))
                .offset(x: piece.start, y: 11)
            }
            thumb(ink)
        }
        .frame(width: geometry.width, height: 28, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func thumb(_ ink: SonosInk) -> some View {
        let size: CGSize = isOpen
            ? (compact ? CGSize(width: 34, height: 24) : CGSize(width: 44, height: 30))
            : (compact ? CGSize(width: 24, height: 16) : CGSize(width: 32, height: 22))
        let top: CGFloat = isOpen ? (compact ? 2 : -1) : (compact ? 6 : 3)
        let shape = RoundedRectangle(cornerRadius: size.height / 2, style: .continuous)
        Group {
            if isOnPlate {
                shape.fill(ink.onPlate)
            } else if isOpen {
                shape.fill(ink.plate)
                    .overlay { shape.stroke(ink.plate.opacity(0.1), lineWidth: 6).padding(-3) }
                    .shadow(color: .black.opacity(0.55), radius: 8, y: 8)
            } else {
                // a bead of clear glass: the groove shows through it
                shape.fill(ink.text(reduceTransparency ? 0.5 : 0.13))
                    .overlay { shape.strokeBorder(ink.text(0.3), lineWidth: 1) }
                    .shadow(color: .black.opacity(0.42), radius: 5, y: 3)
            }
        }
        .frame(width: size.width, height: size.height)
        .offset(x: geometry.thumb - size.width / 2, y: top)
    }
}
#endif
