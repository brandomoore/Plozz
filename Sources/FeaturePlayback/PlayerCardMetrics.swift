#if canImport(SwiftUI)
import SwiftUI
import CoreUI

enum PlayerCardLayout {
    case horizontal
    case vertical
}

struct PlayerCardMetrics: Equatable {
    var layout: PlayerCardLayout
    var contentHeight: CGFloat
    var contentPadding: CGFloat
    var columnSpacing: CGFloat
    var showsThumbnail: Bool
    var titleSize: CGFloat
    var bodySize: CGFloat
    var captionSize: CGFloat
    var castNameSize: CGFloat
    var castRoleSize: CGFloat
    var actionSize: CGFloat
    var actionHPadding: CGFloat
    var actionVPadding: CGFloat
    var castHeadshot: CGFloat
    var castHeadshotSideSpace: CGFloat
    var castVerticalInset: CGFloat
    var castIdentityWidth: CGFloat
    var textColumnMaxWidth: CGFloat
    var overviewLineLimit: Int
    var panelCornerRadius: CGFloat
    var badgeScale: CGFloat
    var castRowHeight: CGFloat
    var detailChromeHeight: CGFloat

    var titleFont: Font { .system(size: titleSize, weight: .semibold) }
    var bodyFont: Font { .system(size: bodySize) }
    var bodyLineHeight: CGFloat { (bodySize * 1.2).rounded() }
    var captionFont: Font { .system(size: captionSize, weight: .medium) }
    var castNameFont: Font { .system(size: castNameSize, weight: .semibold) }
    var castRoleFont: Font { .system(size: castRoleSize) }
    var actionFont: Font { .system(size: actionSize, weight: .semibold) }

    var cardHeight: CGFloat { contentHeight + contentPadding * 2 }
    var castCardWidth: CGFloat { castHeadshot + castHeadshotSideSpace * 2 }
    var castHeadshotOrigin: CGPoint {
        CGPoint(x: castHeadshotSideSpace, y: castVerticalInset)
    }
    var isVertical: Bool { layout == .vertical }

    static let tv = PlayerCardMetrics(
        layout: .horizontal,
        contentHeight: 250,
        contentPadding: 24,
        columnSpacing: 28,
        showsThumbnail: true,
        titleSize: 34,
        bodySize: 25,
        captionSize: 22,
        castNameSize: 21,
        castRoleSize: 18,
        actionSize: 20,
        actionHPadding: 22,
        actionVPadding: 14,
        castHeadshot: 160,
        castHeadshotSideSpace: 31,
        castVerticalInset: 18,
        castIdentityWidth: 900,
        textColumnMaxWidth: 760,
        overviewLineLimit: 4,
        panelCornerRadius: PlozzTheme.Metrics.playerPanelCornerRadius,
        badgeScale: 1,
        castRowHeight: 0,
        detailChromeHeight: 111
    )

    static let horizontalWide = PlayerCardMetrics(
        layout: .horizontal,
        contentHeight: 208,
        contentPadding: 16,
        columnSpacing: 28,
        showsThumbnail: true,
        titleSize: 24,
        bodySize: 17,
        captionSize: 14,
        castNameSize: 21,
        castRoleSize: 18,
        actionSize: 17,
        actionHPadding: 22,
        actionVPadding: 14,
        castHeadshot: 128,
        castHeadshotSideSpace: 24,
        castVerticalInset: 12,
        castIdentityWidth: 900,
        textColumnMaxWidth: .greatestFiniteMagnitude,
        overviewLineLimit: 4,
        panelCornerRadius: PlozzTheme.Metrics.playerPanelCornerRadius,
        badgeScale: 1,
        castRowHeight: 0,
        detailChromeHeight: 111
    )

    static let horizontalNarrow = PlayerCardMetrics(
        layout: .horizontal,
        contentHeight: 112,
        contentPadding: 12,
        columnSpacing: 14,
        showsThumbnail: true,
        titleSize: 16,
        bodySize: 12,
        captionSize: 11,
        castNameSize: 12,
        castRoleSize: 10,
        actionSize: 13,
        actionHPadding: 12,
        actionVPadding: 9,
        castHeadshot: 52,
        castHeadshotSideSpace: 12,
        castVerticalInset: 8,
        castIdentityWidth: 280,
        textColumnMaxWidth: .greatestFiniteMagnitude,
        overviewLineLimit: 3,
        panelCornerRadius: 20,
        badgeScale: 0.58,
        castRowHeight: 0,
        detailChromeHeight: 58
    )

    static let verticalNarrow = PlayerCardMetrics(
        layout: .vertical,
        contentHeight: 320,
        contentPadding: 12,
        columnSpacing: 12,
        showsThumbnail: false,
        titleSize: 16,
        bodySize: 13,
        captionSize: 11,
        castNameSize: 14,
        castRoleSize: 12,
        actionSize: 13,
        actionHPadding: 12,
        actionVPadding: 9,
        castHeadshot: 40,
        castHeadshotSideSpace: 12,
        castVerticalInset: 8,
        castIdentityWidth: 280,
        textColumnMaxWidth: .greatestFiniteMagnitude,
        overviewLineLimit: 4,
        panelCornerRadius: 20,
        badgeScale: 0.58,
        castRowHeight: 58,
        detailChromeHeight: 58
    )

    static let verticalWide = PlayerCardMetrics(
        layout: .vertical,
        contentHeight: 480,
        contentPadding: 18,
        columnSpacing: 16,
        showsThumbnail: false,
        titleSize: 24,
        bodySize: 17,
        captionSize: 14,
        castNameSize: 18,
        castRoleSize: 15,
        actionSize: 16,
        actionHPadding: 18,
        actionVPadding: 12,
        castHeadshot: 56,
        castHeadshotSideSpace: 16,
        castVerticalInset: 10,
        castIdentityWidth: 520,
        textColumnMaxWidth: .greatestFiniteMagnitude,
        overviewLineLimit: 6,
        panelCornerRadius: 30,
        badgeScale: 0.78,
        castRowHeight: 76,
        detailChromeHeight: 84
    )

    #if os(tvOS)
    static let platformDefault = tv
    #else
    static let platformDefault = horizontalWide
    #endif

    private static let horizontalBlend: ClosedRange<CGFloat> = 640...1180
    private static let verticalBlend: ClosedRange<CGFloat> = 360...820

    private static let chromeHeight: CGFloat = 260
    private static let horizontalHeightShare: CGFloat = 0.42

    static func resolved(
        forWidth width: CGFloat, height: CGFloat, infoPairWidth: CGFloat? = nil, tabletop: Bool = false
    ) -> PlayerCardMetrics {
        #if os(tvOS)
        return .tv
        #else
        guard width > 0, height > 0 else { return .horizontalWide }

        if tabletop || width > height || width >= horizontalBlend.upperBound {
            var metrics = interpolate(
                from: horizontalNarrow,
                to: horizontalWide,
                at: progress(infoPairWidth.map { $0 / 2 } ?? width, in: horizontalBlend)
            )
            let ceiling = height * horizontalHeightShare - metrics.contentPadding * 2
            let preferredHeight = tabletop ? max(metrics.contentHeight, 136) : metrics.contentHeight
            metrics.contentHeight = max(min(preferredHeight, ceiling), 96).rounded()
            if let infoPairWidth {
                let artwork = metrics.contentHeight * (16 / 9.0 + 2)
                let gutters = 4 * metrics.contentPadding + 3 * metrics.columnSpacing + 16
                let actions = 3 * 44.0 + 2 * 12
                metrics.showsThumbnail = infoPairWidth - artwork - gutters - actions >= 10 * metrics.bodySize
            }
            metrics.castIdentityWidth = identityWidth(forCardWidth: width, metrics: metrics)
            return metrics
        }

        var metrics = interpolate(
            from: verticalNarrow,
            to: verticalWide,
            at: progress(width, in: verticalBlend)
        )
        let available = height - chromeHeight - metrics.contentPadding * 2
        metrics.contentHeight = max(min(metrics.contentHeight, available), 160).rounded()
        metrics.castIdentityWidth = identityWidth(forCardWidth: width, metrics: metrics)
        return metrics
        #endif
    }

    #if !os(tvOS)
    static func liveTouch(forWidth width: CGFloat, height: CGFloat) -> PlayerCardMetrics {
        guard width > 0, height > 0 else { return .horizontalWide }
        if width > height || width >= horizontalBlend.upperBound {
            var metrics = resolved(forWidth: width, height: height)
            metrics.contentHeight = max((metrics.contentHeight * 0.9).rounded(), 96)
            return metrics
        }
        var metrics = interpolate(
            from: horizontalNarrow,
            to: horizontalWide,
            at: progress(width, in: verticalBlend)
        )
        metrics.contentHeight = min(max(height * 0.15, 100), 150).rounded()
        return metrics
    }
    #endif

    private static func progress(_ value: CGFloat, in range: ClosedRange<CGFloat>) -> CGFloat {
        guard range.upperBound > range.lowerBound else { return 1 }
        return min(max((value - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
    }

    private static func identityWidth(
        forCardWidth width: CGFloat,
        metrics: PlayerCardMetrics
    ) -> CGFloat {
        let usable = width - metrics.contentPadding * 2
        return min(max((usable * 0.46).rounded(), 240), 900)
    }

    private static func interpolate(
        from narrow: PlayerCardMetrics,
        to wide: PlayerCardMetrics,
        at t: CGFloat
    ) -> PlayerCardMetrics {
        func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
            guard a.isFinite, b.isFinite,
                  a < .greatestFiniteMagnitude, b < .greatestFiniteMagnitude else {
                return t < 1 ? a : b
            }
            return a + (b - a) * t
        }
        return PlayerCardMetrics(
            layout: wide.layout,
            contentHeight: lerp(narrow.contentHeight, wide.contentHeight),
            contentPadding: lerp(narrow.contentPadding, wide.contentPadding).rounded(),
            columnSpacing: lerp(narrow.columnSpacing, wide.columnSpacing).rounded(),
            showsThumbnail: wide.showsThumbnail,
            titleSize: lerp(narrow.titleSize, wide.titleSize).rounded(),
            bodySize: lerp(narrow.bodySize, wide.bodySize).rounded(),
            captionSize: lerp(narrow.captionSize, wide.captionSize).rounded(),
            castNameSize: lerp(narrow.castNameSize, wide.castNameSize).rounded(),
            castRoleSize: lerp(narrow.castRoleSize, wide.castRoleSize).rounded(),
            actionSize: lerp(narrow.actionSize, wide.actionSize).rounded(),
            actionHPadding: lerp(narrow.actionHPadding, wide.actionHPadding).rounded(),
            actionVPadding: lerp(narrow.actionVPadding, wide.actionVPadding).rounded(),
            castHeadshot: lerp(narrow.castHeadshot, wide.castHeadshot).rounded(),
            castHeadshotSideSpace: lerp(narrow.castHeadshotSideSpace, wide.castHeadshotSideSpace).rounded(),
            castVerticalInset: lerp(narrow.castVerticalInset, wide.castVerticalInset).rounded(),
            castIdentityWidth: lerp(narrow.castIdentityWidth, wide.castIdentityWidth).rounded(),
            textColumnMaxWidth: lerp(narrow.textColumnMaxWidth, wide.textColumnMaxWidth),
            overviewLineLimit: Int(lerp(
                CGFloat(narrow.overviewLineLimit),
                CGFloat(wide.overviewLineLimit)
            ).rounded()),
            panelCornerRadius: lerp(narrow.panelCornerRadius, wide.panelCornerRadius).rounded(),
            badgeScale: lerp(narrow.badgeScale, wide.badgeScale),
            castRowHeight: lerp(narrow.castRowHeight, wide.castRowHeight).rounded(),
            detailChromeHeight: lerp(narrow.detailChromeHeight, wide.detailChromeHeight).rounded()
        )
    }
}

struct PlayerCardHeight: ViewModifier {
    let metrics: PlayerCardMetrics

    func body(content: Content) -> some View {
        if metrics.isVertical {
            content
        } else {
            content.frame(height: metrics.cardHeight)
        }
    }
}

private struct PlayerCardNaturalHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension View {
    /// Measure non-scrolling content because a ScrollView has no ideal height. Applying
    /// fixedSize to the real card makes ViewThatFits always choose its non-scrolling branch.
    func playerCardNaturalHeight<Natural: View>(
        cap: CGFloat,
        @ViewBuilder natural: @escaping () -> Natural
    ) -> some View {
        modifier(PlayerCardNaturalHeight(cap: cap, natural: natural))
    }
}

private struct PlayerCardNaturalHeight<Natural: View>: ViewModifier {
    let cap: CGFloat
    @ViewBuilder let natural: () -> Natural
    @State private var measured: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .frame(height: measured > 0 ? min(measured, cap) : nil, alignment: .top)
            .background(alignment: .top) {
                natural()
                    .hidden()
                    .fixedSize(horizontal: false, vertical: true)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(
                                key: PlayerCardNaturalHeightKey.self,
                                value: geometry.size.height
                            )
                        }
                    }
            }
            .onPreferenceChange(PlayerCardNaturalHeightKey.self) { height in
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { measured = height }
            }
    }
}

extension View {
    func playerMediaRailClip(clearance: CGFloat) -> some View {
        scrollClipDisabled()
            .mask { Rectangle().padding(.leading, -clearance).padding(.vertical, -clearance) }
    }
}

private struct PlayerCardMetricsKey: EnvironmentKey {
    static let defaultValue = PlayerCardMetrics.platformDefault
}

extension EnvironmentValues {
    var playerCardMetrics: PlayerCardMetrics {
        get { self[PlayerCardMetricsKey.self] }
        set { self[PlayerCardMetricsKey.self] = newValue }
    }
}
#endif
