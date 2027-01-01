#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

public struct LiveTVLoadingSkeleton: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzNavigationContentInset) private var navigationInset
    @Environment(\.plozzTopNavigationContentInsets) private var topNavigationInsets
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.liveTVGlassLayout) private var glassLayout

    public init() {}

    private static var insetsGuide: Bool {
        false
    }

    private static var hidesSidebar: Bool {
        true
    }

    public var body: some View {
        GeometryReader { geometry in
            let layout = LiveTVPreviewLayout(
                size: geometry.size, safeAreaInsets: geometry.safeAreaInsets,
                navigationInset: navigationInset, topNavigationInsets: topNavigationInsets,
                largeText: typeSize.isAccessibilitySize,
                hidesSidebar: Self.hidesSidebar, insetsGuide: Self.insetsGuide, glass: glassLayout
            )
            ZStack {
                AppBackground(palette: palette)
                LiveTVGuidePlacement(frame: layout.contentFrame, canvasWidth: geometry.size.width) {
                    LiveTVBrowseLayout(layout: layout) {
                        LiveTVPreviewHeroSkeleton(layout: layout)
                            .frame(height: layout.heroHeight, alignment: layout.heroAlignment)
                            #if DEBUG
                            .modifier(LiveTVHeroLayoutObservation(phase: "storage"))
                            #endif
                    } sidebar: {
                        LiveTVLoadingSidebar()
                    } guide: {
                        VStack(spacing: LiveTVLayout.toolbarGuideGap) {
                                if layout.sidebarWidth == 0 {
                                    LiveTVLoadingToolbar().frame(
                                        height: LiveTVLayout.controlHeight + 2 * LiveTVLayout.controlInset)
                                }
                            LiveTVGuideSkeleton()
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading your channels")
    }
}

struct LiveTVPreviewHeroSkeleton: View {
    let layout: LiveTVPreviewLayout
    @Environment(\.liveTVGlassLayout) private var glass

    var body: some View {
        Group {
            VStack(alignment: .leading, spacing: glass.ui(12)) {
                LiveTVSkeletonText(font: .system(size: glass.ui(52), weight: .bold), fraction: 0.6)
                LiveTVSkeletonText(font: .system(size: glass.ui(25)), fraction: 0.45)
                LiveTVSkeletonText(font: .system(size: glass.ui(25)), fraction: 0.9)
                Color.clear.frame(height: glass.ui(60 + 14))
            }
            .frame(width: glass.ui(PrototypeGlassHero.columnWidth))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.leading, PrototypeGlassHero.columnLeadingInset(layout, glass: glass))
            .padding(.bottom, PrototypeGlassHero.bottomInset(glass))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .modifier(LiveTVSkeletonAnimation())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct LiveTVSkeletonArtwork: View {
    let size: CGSize
    @Environment(\.themePalette) private var palette

    var body: some View {
        RoundedRectangle(cornerRadius: LiveTVLayout.logoRadius, style: .continuous)
            .fill(palette.fill)
            .frame(width: size.width, height: size.height)
    }
}

private struct LiveTVSkeletonHeroDetails: View {
    var body: some View {
        VStack(alignment: .leading, spacing: LiveTVLayout.smallGap) {
            LiveTVSkeletonText(font: .caption.weight(.medium), fraction: 0.3)
            LiveTVSkeletonText(font: .title3.weight(.semibold), fraction: 0.65)
            LiveTVSkeletonText(font: .caption.monospacedDigit(), fraction: 0.45)
            LiveTVSkeletonText(font: .caption, fraction: 0.88)
            LiveTVSkeletonText(font: .caption, fraction: 0.72)
        }
    }
}

private struct LiveTVSkeletonWatchButton: View {
    @Environment(\.themePalette) private var palette

    var body: some View {
        Button {} label: {
            Label("Watch channel", systemImage: "play.fill")
        }
        .font(.subheadline.weight(.semibold))
        .plozzGlassPillButton()
        .hidden()
        .overlay { Capsule().fill(palette.fill) }
        .disabled(true)
        .allowsHitTesting(false)
    }
}

struct LiveTVSkeletonText: View {
    let font: Font
    var fraction: CGFloat = 0.65
    @Environment(\.themePalette) private var palette

    var body: some View {
        Text(verbatim: " ")
            .font(font)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hidden()
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule()
                        .fill(palette.fill)
                        .frame(width: geometry.size.width * fraction, height: max(4, geometry.size.height * 0.52))
                        .frame(height: geometry.size.height)
                }
            }
    }
}

struct LiveTVLoadingSidebar: View {
    @ScaledMetric(relativeTo: .subheadline) private var fontSize = LiveTVLayout.guideFontSize

    var body: some View {
        VStack(alignment: .leading, spacing: LiveTVLayout.gap) {
            LiveTVSkeletonText(font: .system(size: fontSize), fraction: 0.58)
                .frame(minHeight: LiveTVLayout.controlHeight)
                .padding(.horizontal, LiveTVLayout.gap)
                .padding(LiveTVLayout.controlInset)
                .background { LiveTVControlSurface() }
            LiveTVSkeletonText(font: .system(size: fontSize), fraction: 0.7)
                .padding(LiveTVLayout.gap)
                .frame(minHeight: LiveTVLayout.controlHeight)
            VStack(spacing: LiveTVLayout.smallGap) {
                ForEach(0..<4, id: \.self) { row in
                    LiveTVSkeletonText(font: .system(size: fontSize), fraction: row.isMultiple(of: 2) ? 0.72 : 0.5)
                        .frame(minHeight: LiveTVLayout.controlHeight)
                        .padding(.horizontal, LiveTVLayout.gap)
                }
            }
            .padding(.vertical, LiveTVLayout.smallGap)
            Spacer(minLength: 0)
        }
        .modifier(LiveTVSkeletonAnimation())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct LiveTVLoadingToolbar: View {
    var body: some View {
        HStack(spacing: LiveTVLayout.gap) {
            LiveTVSkeletonText(font: .subheadline, fraction: 0.8).frame(width: 110)
            LiveTVSkeletonText(font: .subheadline, fraction: 0.7).frame(width: 140)
            Spacer(minLength: 0)
        }
        .modifier(LiveTVSkeletonAnimation())
    }
}

private struct LiveTVSkeletonAnimation: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.shimmering(active: isEnabled && scenePhase == .active)
    }
}

struct LiveTVGuideSkeleton: View {
    private let now = Date()

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: LiveTVLayout.rulerGap) {
                LiveTVTimeRuler(
                    start: Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 1800) * 1800),
                    now: now, width: geometry.size.width, timelineOffset: 0,
                    section: .channels, showsNowMarker: false, isLoading: true
                )
                LiveTVGuideSkeletonRows(width: geometry.size.width)
            }
        }
        .padding([.leading, .top], LiveTVLayout.guideInset)
        .padding(.trailing, LiveTVLayout.guideTrailingInset)
        .background { LiveTVGuideSurface() }
        .clipShape(LiveTVLayout.guideShape)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct LiveTVGuideSkeletonRows: View {
    let width: CGFloat
    @ScaledMetric(relativeTo: .subheadline) private var scaledHeight = LiveTVLayout.rowHeight
    @Environment(\.themePalette) private var palette
    @Environment(\.displayScale) private var displayScale

    static func rowHeight(
        width: CGFloat, scaledHeight: CGFloat, room: CGFloat, scale: CGFloat, isTablet: Bool
    ) -> CGFloat {
        let scaled = LiveTVLayout.rowHeight(for: width, scaledHeight: scaledHeight)
        return scaled
    }

    private var isTablet: Bool {
        false
    }

    private var topInset: CGFloat {
        LiveTVLayout.smallGap
    }

    var body: some View {
        GeometryReader { geometry in
            let height = Self.rowHeight(
                width: width, scaledHeight: scaledHeight, room: geometry.size.height,
                scale: displayScale, isTablet: isTablet)
            let count = max(1, Int(ceil(geometry.size.height / (height + LiveTVLayout.rowGap))))
            let slots = Int(LiveTVLayout.viewportSeconds(for: width) / 1800)
            let slotWidth = LiveTVLayout.timelineWidth(for: width) / CGFloat(slots)
            VStack(spacing: LiveTVLayout.rowGap) {
                ForEach(0..<count, id: \.self) { _ in
                    HStack(spacing: LiveTVLayout.columnGap) {
                        RoundedRectangle(cornerRadius: LiveTVLayout.rowRadius, style: .continuous)
                            .fill(palette.fill)
                            .frame(width: LiveTVLayout.stationWidth(for: width))
                        HStack(spacing: LiveTVLayout.cellGap) {
                            ForEach(0..<slots, id: \.self) { index in
                                VStack(alignment: .leading, spacing: LiveTVLayout.smallGap) {
                                    LiveTVSkeletonText(font: .subheadline, fraction: index == 1 ? 0.6 : 0.8)
                                    LiveTVSkeletonText(font: .caption, fraction: 0.45)
                                }
                                .padding(.horizontal, LiveTVLayout.rowInset)
                                .frame(width: max(1, slotWidth - LiveTVLayout.cellGap))
                                .frame(maxHeight: .infinity, alignment: .leading)
                                .background(palette.fillSubtle, in: RoundedRectangle(
                                    cornerRadius: LiveTVLayout.programRadius, style: .continuous))
                            }
                        }
                    }
                    .frame(height: height)
                }
            }
            .padding(.top, topInset)
            .frame(width: width, alignment: .topLeading)
        }
        .clipped()
        .modifier(LiveTVSkeletonAnimation())
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading your channels")
        .accessibilityIdentifier("live-tv-guide-skeleton")
    }

}
#endif
