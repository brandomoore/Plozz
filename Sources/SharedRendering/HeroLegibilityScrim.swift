#if canImport(SwiftUI)
import SwiftUI

extension EnvironmentValues {
    @Entry public var heroScrimHeightScale: CGFloat = 1
}

package struct HeroScrimCoverage: ViewModifier {
    @Environment(\.heroScrimHeightScale) private var heightScale

    package init() {}

    package func body(content: Content) -> some View {
        content
            .scaleEffect(x: 1, y: max(1, heightScale), anchor: .bottom)
            .clipped()
    }
}

public struct HeroLegibilityScrim: View {
    public static func landscape(isLight: Bool, extendsArtwork: Bool = false, wash: Double = 0.06) -> Self {
        Self(tone: isLight ? .white : .black, edgePeak: extendsArtwork ? 0.62 : 0.55, wash: wash,
             edges: [.leading, .bottom], sideDarkeningStart: 0.34, bottomFadeTop: 0.20)
    }

    public struct Edges: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let leading = Edges(rawValue: 1 << 0)
        public static let trailing = Edges(rawValue: 1 << 1)
        public static let top = Edges(rawValue: 1 << 2)
        public static let bottom = Edges(rawValue: 1 << 3)

        public static let all: Edges = [.leading, .trailing, .top, .bottom]
    }

    private let tone: Color
    private let edgePeak: Double
    private let wash: Double
    private let edges: Edges
    private let sideDarkeningStart: Double
    private let bottomFadeTop: Double

    public init(
        tone: Color,
        edgePeak: Double,
        wash: Double = 0.06,
        edges: Edges = .all,
        sideDarkeningStart: Double = 0,
        bottomFadeTop: Double = 0.58
    ) {
        self.tone = tone
        self.edgePeak = edgePeak
        self.wash = wash
        self.edges = edges
        self.sideDarkeningStart = sideDarkeningStart
        self.bottomFadeTop = bottomFadeTop
    }

    public var body: some View {
        ZStack {
            tone.opacity(wash)
            if edges.contains(.leading) || edges.contains(.trailing) {
                edgeGradient(
                    startPoint: .leading,
                    endPoint: .trailing,
                    startsDark: edges.contains(.leading),
                    endsDark: edges.contains(.trailing)
                )
                .mask(sideDarkeningMask)
            }
            if edges.contains(.top) || edges.contains(.bottom) {
                edgeGradient(
                    startPoint: .top,
                    endPoint: .bottom,
                    startsDark: edges.contains(.top),
                    endsDark: edges.contains(.bottom),
                    bottomFadeTop: bottomFadeTop
                )
            }
        }
        .modifier(HeroScrimCoverage())
    }

    @ViewBuilder
    private var sideDarkeningMask: some View {
        if sideDarkeningStart <= 0 {
            Color.black
        } else {
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0), location: 0),
                    .init(color: .black.opacity(0.35), location: sideDarkeningStart),
                    .init(color: .black, location: min(1, sideDarkeningStart + 0.28))
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private func edgeGradient(
        startPoint: UnitPoint,
        endPoint: UnitPoint,
        startsDark: Bool,
        endsDark: Bool,
        bottomFadeTop: Double = 0.58
    ) -> some View {
        LinearGradient(
            stops: edgeStops(
                startsDark: startsDark,
                endsDark: endsDark,
                bottomFadeTop: bottomFadeTop
            ),
            startPoint: startPoint,
            endPoint: endPoint
        )
    }

    private func edgeStops(
        startsDark: Bool,
        endsDark: Bool,
        bottomFadeTop: Double
    ) -> [Gradient.Stop] {
        if startsDark, endsDark {
            return [
                .init(color: tone.opacity(edgePeak), location: 0),
                .init(color: .clear, location: 0.42),
                .init(color: .clear, location: 0.58),
                .init(color: tone.opacity(edgePeak), location: 1)
            ]
        }
        if startsDark {
            return [
                .init(color: tone.opacity(edgePeak), location: 0),
                .init(color: .clear, location: 0.42),
                .init(color: .clear, location: 1)
            ]
        }
        guard endsDark else {
            return [
                .init(color: .clear, location: 0),
                .init(color: .clear, location: 1)
            ]
        }

        let span = 1 - bottomFadeTop
        return [
            .init(color: .clear, location: 0),
            .init(
                color: .clear,
                location: max(0, bottomFadeTop - span * 0.10)
            ),
            .init(
                color: tone.opacity(edgePeak * 0.01),
                location: bottomFadeTop + span * 0.04
            ),
            .init(
                color: tone.opacity(edgePeak * 0.04),
                location: bottomFadeTop + span * 0.18
            ),
            .init(
                color: tone.opacity(edgePeak * 0.12),
                location: bottomFadeTop + span * 0.34
            ),
            .init(
                color: tone.opacity(edgePeak * 0.28),
                location: bottomFadeTop + span * 0.54
            ),
            .init(
                color: tone.opacity(edgePeak * 0.52),
                location: bottomFadeTop + span * 0.74
            ),
            .init(
                color: tone.opacity(edgePeak * 0.76),
                location: bottomFadeTop + span * 0.90
            ),
            .init(color: tone.opacity(edgePeak), location: 1)
        ]
    }
}
#endif
