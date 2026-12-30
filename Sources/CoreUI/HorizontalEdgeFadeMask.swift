#if canImport(SwiftUI)
import SwiftUI

package extension EnvironmentValues {
    @Entry var plozzViewportFadesSidebar = false
}

public struct LeadingEdgeFadeMask: View {
    private let fadeWidth: CGFloat
    private let verticalOverhang: CGFloat
    private let horizontalOverhang: CGFloat

    public init(
        fadeWidth: CGFloat,
        verticalOverhang: CGFloat = 0,
        horizontalOverhang: CGFloat = 0
    ) {
        self.fadeWidth = fadeWidth
        self.verticalOverhang = verticalOverhang
        self.horizontalOverhang = horizontalOverhang
    }

    public var body: some View {
        HorizontalEdgeFadeMask(
            fadeWidth: fadeWidth,
            verticalOverhang: verticalOverhang,
            trailingStrength: 0
        )
        // A zero-width fade still clips its source, so the mask must extend past both edges
        // to clear the focused card.
        .padding(.leading, fadeWidth > 0 ? 0 : -horizontalOverhang)
        .padding(.trailing, -horizontalOverhang)
    }
}

public struct PinnedSidebarLeadingFade<Content: View>: View {
    @Environment(\.plozzViewportFadesSidebar) private var viewportFadesSidebar
    private let isActive: Bool
    private let inset: CGFloat
    private let verticalOverhang: CGFloat
    private let cardPitch: CGFloat?
    private let content: Content

    public init(
        isActive: Bool,
        inset: CGFloat,
        verticalOverhang: CGFloat = 0,
        cardPitch: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.isActive = isActive
        self.inset = inset
        self.verticalOverhang = verticalOverhang
        self.cardPitch = cardPitch
        self.content = content()
    }

    @ViewBuilder
    public var body: some View {
        if isActive && viewportFadesSidebar {
            content
                .safeAreaPadding(.leading, inset)
                .modifier(RowSlotParking(pitch: cardPitch))
        } else if isActive {
            content
                .safeAreaPadding(.leading, inset)
                .modifier(RowSlotParking(pitch: cardPitch))
                .mask {
                    Group {
                        if inset > 0 {
                            PinnedSidebarFeather(start: inset)
                        } else {
                            Color.black.ignoresSafeArea(.container, edges: .horizontal)
                        }
                    }
                    .padding(.vertical, -verticalOverhang)
                    .padding(.trailing, -verticalOverhang)
                }
        } else {
            #if os(tvOS)
            content.modifier(RowSlotParking(pitch: cardPitch))
            #else
            content
            #endif
        }
    }
}

private struct RowSlotParking: ViewModifier {
    let pitch: CGFloat?
    @State private var position = ScrollPosition(edge: .leading)

    func body(content: Content) -> some View {
        if let pitch, pitch > 0 {
            content
                .scrollPosition($position)
                .scrollTargetBehavior(RowSlotTargets(pitch: pitch))
                .onScrollPhaseChange { _, phase, context in
                    guard phase == .idle else { return }
                    let offset = context.geometry.contentOffset.x
                    let inset = context.geometry.contentInsets.leading
                    let maximum = context.geometry.contentSize.width - context.geometry.containerSize.width
                        + inset + context.geometry.contentInsets.trailing
                    let slot = RowSlotTargets.slot(for: offset + inset, pitch: pitch, maximum: maximum)
                    guard abs(slot - (offset + inset)) > 0.5 else { return }
                    withAnimation(.smooth(duration: 0.3)) {
                        position.scrollTo(x: slot)
                    }
                }
        } else {
            content
        }
    }
}

struct RowSlotTargets: ScrollTargetBehavior {
    let pitch: CGFloat

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        target.rect.origin.x = Self.slot(
            for: target.rect.minX, pitch: pitch,
            maximum: context.contentSize.width - context.containerSize.width
        )
    }

    /// Treat the trailing boundary as a stop even for a partial slot, or rounding can undo the
    /// focus scroll.
    static func slot(for position: CGFloat, pitch: CGFloat, maximum: CGFloat) -> CGFloat {
        let end = max(0, maximum)
        let offset = min(max(0, position), end)
        let lower = (offset / pitch).rounded(.down) * pitch
        let upper = min(lower + pitch, end)
        return offset - lower < upper - offset ? lower : upper
    }
}

package struct PinnedSidebarFeather: View {
    let start: CGFloat

    static let lift: CGFloat = 18
    static let width: CGFloat = 30
    static let trailingExtension: CGFloat = 18

    package static func ramp(start: CGFloat) -> ClosedRange<CGFloat> {
        max(0, start - lift - width)...(max(0, start - lift) + trailingExtension)
    }

    package static func opacity(at t: Double) -> Double { t * t * (3 - 2 * t) }

    package var body: some View {
        let ramp = Self.ramp(start: start)
        HStack(spacing: 0) {
            Color.clear.frame(width: ramp.lowerBound)
            LinearGradient(
                stops: (0 ... 24).map { step in
                    let t = Double(step) / 24
                    return Gradient.Stop(color: .black.opacity(Self.opacity(at: t)), location: t)
                },
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: ramp.upperBound - ramp.lowerBound)
            Color.black
        }
        .background {
            Color.black.opacity(0.1)
                .padding(.leading, -160)
                .ignoresSafeArea(.container, edges: .leading)
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

public struct VerticalEdgeFadeMask: View {
    private let topFadeHeight: CGFloat
    private let bottomFadeHeight: CGFloat
    private let topStrength: CGFloat
    private let bottomStrength: CGFloat
    private let horizontalOverhang: CGFloat

    public init(fadeHeight: CGFloat, horizontalOverhang: CGFloat = 0) {
        topFadeHeight = fadeHeight
        bottomFadeHeight = fadeHeight
        topStrength = 1
        bottomStrength = 1
        self.horizontalOverhang = horizontalOverhang
    }

    public init(topFade: CGFloat, bottomFade: CGFloat, horizontalOverhang: CGFloat = 0) {
        topFadeHeight = topFade
        bottomFadeHeight = bottomFade
        topStrength = 1
        bottomStrength = 1
        self.horizontalOverhang = horizontalOverhang
    }

    public init(
        fadeHeight: CGFloat,
        topStrength: CGFloat,
        bottomStrength: CGFloat,
        horizontalOverhang: CGFloat = 0
    ) {
        topFadeHeight = fadeHeight
        bottomFadeHeight = fadeHeight
        self.topStrength = min(max(topStrength, 0), 1)
        self.bottomStrength = min(max(bottomStrength, 0), 1)
        self.horizontalOverhang = horizontalOverhang
    }

    public var body: some View {
        VStack(spacing: 0) {
            edgeFade(reversed: false, strength: topStrength)
                .frame(height: topFadeHeight)
            Color.black
            edgeFade(reversed: true, strength: bottomStrength)
                .frame(height: bottomFadeHeight)
        }
        .padding(.horizontal, -horizontalOverhang)
    }

    private func edgeFade(reversed: Bool, strength: CGFloat) -> some View {
        let samples = 24
        let stops = (0 ... samples).map { step -> Gradient.Stop in
            let t = Double(step) / Double(samples)
            let eased = t * t * (3 - 2 * t)
            let activeOpacity = reversed ? 1 - eased : eased
            let opacity = 1 - Double(strength) * (1 - activeOpacity)
            return Gradient.Stop(
                color: .black.opacity(opacity),
                location: t
            )
        }
        return LinearGradient(
            stops: stops,
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

public extension View {
    func verticalEdgeFadeMask(
        fadeHeight: CGFloat,
        horizontalOverhang: CGFloat = 0
    ) -> some View {
        mask {
            VerticalEdgeFadeMask(
                fadeHeight: fadeHeight,
                horizontalOverhang: horizontalOverhang
            )
        }
    }

    func verticalEdgeFadeMask(
        topFade: CGFloat,
        bottomFade: CGFloat,
        horizontalOverhang: CGFloat = 0
    ) -> some View {
        mask {
            VerticalEdgeFadeMask(
                topFade: topFade,
                bottomFade: bottomFade,
                horizontalOverhang: horizontalOverhang
            )
        }
    }

    func verticalEdgeFadeMask(
        fadeHeight: CGFloat,
        topStrength: CGFloat,
        bottomStrength: CGFloat,
        horizontalOverhang: CGFloat = 0
    ) -> some View {
        mask {
            VerticalEdgeFadeMask(
                fadeHeight: fadeHeight,
                topStrength: topStrength,
                bottomStrength: bottomStrength,
                horizontalOverhang: horizontalOverhang
            )
        }
    }

    func leadingEdgeFadeMask(
        fadeWidth: CGFloat,
        verticalOverhang: CGFloat = 0,
        horizontalOverhang: CGFloat = 0
    ) -> some View {
        mask {
            LeadingEdgeFadeMask(
                fadeWidth: fadeWidth,
                verticalOverhang: verticalOverhang,
                horizontalOverhang: horizontalOverhang
            )
        }
    }

    func horizontalEdgeFadeMask(
        fadeWidth: CGFloat,
        verticalOverhang: CGFloat = 0,
        leadingStrength: CGFloat = 1,
        trailingStrength: CGFloat = 1
    ) -> some View {
        mask {
            HorizontalEdgeFadeMask(
                fadeWidth: fadeWidth,
                verticalOverhang: verticalOverhang,
                leadingStrength: leadingStrength,
                trailingStrength: trailingStrength
            )
        }
    }
}
#endif
