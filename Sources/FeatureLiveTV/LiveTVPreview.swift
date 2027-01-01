#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct LiveTVPreviewLayout {
    let bounds: CGRect
    let contentFrame: CGRect
    let heroHeight: CGFloat
    let videoFrame: CGRect
    let fadeEnd: CGFloat
    let metadataWidth: CGFloat
    let compact: Bool
    let short: Bool
    let hidesSidebar: Bool
    let sidebarLeadingFadeWidth: CGFloat
    let guideSideBleed: CGFloat
    let guideLeadingInset: CGFloat
    let guideTrailingInset: CGFloat
    let heroLeadingShift: CGFloat
    let guideIsScreenAligned: Bool
    private let isSearching: Bool
    let glass: LiveTVGlassLayout
    let heroGlass: LiveTVGlassLayout

    var videoReflectionHeight: CGFloat {
        return 0
    }

    var videoTopReflectionHeight: CGFloat {
        guard videoReflectionHeight > 0 else { return 0 }
        return min(videoFrame.height, max(0, videoFrame.minY - bounds.minY))
    }

    var videoLeadingReflectionWidth: CGFloat {
        guard videoReflectionHeight > 0 else { return 0 }
        return min(videoFrame.height, max(0, videoFrame.minX - bounds.minX))
    }

    var videoTrailingReflectionWidth: CGFloat {
        guard videoReflectionHeight > 0 else { return 0 }
        return min(videoFrame.height, max(0, bounds.maxX - videoFrame.maxX))
    }

    var sectionGap: CGFloat { short || isSearching ? LiveTVLayout.smallGap : LiveTVLayout.sectionGap }

    var heroArtworkSize: CGSize {
        let height = max(0, min(heroHeight - LiveTVLayout.smallGap, compact ? 92 : 220))
        return CGSize(width: (height * 16 / 9).rounded(), height: height.rounded())
    }

    var guideScreenTop: CGFloat { glass.guideTop }
    var guideScreenLeading: CGFloat { glass.leadingInset }
    var guideScreenTrailingInset: CGFloat { glass.trailingInset }
    var cornerVideoFrame: CGRect {
        let top = glass.panelMargin, height = max(0, glass.heroBlockBottom - top), width = height * 16 / 9
        return CGRect(x: bounds.maxX - glass.leadingInset - width, y: bounds.minY + top, width: width, height: height)
    }

    var heroAlignment: Alignment {
        .topLeading
    }

    var availableSidebarWidth: CGFloat {
        guard contentFrame.width >= 960,
              contentFrame.height - heroHeight - LiveTVLayout.sectionGap >= 420 else { return 0 }
        let preferred: CGFloat = contentFrame.width >= 1_400 ? 384 : 320
        return min(preferred, contentFrame.width - LiveTVLayout.sectionGap
            - LiveTVLayout.guideInset * 2 - LiveTVLayout.compactWidth)
    }


    var sidebarWidth: CGFloat { hidesSidebar ? 0 : availableSidebarWidth }

    var guideWidth: CGFloat {
        contentFrame.width - (sidebarWidth > 0 ? sidebarWidth + LiveTVLayout.sectionGap : 0)
    }

    var heroWidth: CGFloat {
        guideWidth
    }

    var guideBottomExtension: CGFloat {
        max(0, bounds.maxY - contentFrame.maxY)
    }

    var guideTrailingExtension: CGFloat {
        guideIsScreenAligned ? 0 : max(0, bounds.maxX - contentFrame.maxX)
    }

    var guideLeadingExtension: CGFloat {
        0
    }

    static let tabletSheetMarginFraction: CGFloat = 0.0375

    init(
        size: CGSize, safeAreaInsets: EdgeInsets = EdgeInsets(),
        navigationInset: CGFloat = 0, nativeNavigation: Bool = false,
        topNavigationInsets: EdgeInsets = EdgeInsets(),
        largeText: Bool = false, isSearching: Bool = false,
        hidesSidebar: Bool = false, insetsGuide: Bool = false,
        showsVideoPreview: Bool = false, toolbarControlsBottom: CGFloat? = nil,
        heroShowsDetails: Bool = true,
        glass: LiveTVGlassLayout = .active
    ) {
        self.glass = glass
        heroGlass = glass
        self.hidesSidebar = hidesSidebar
        sidebarLeadingFadeWidth = navigationInset > 0 ? LiveTVLayout.inset : 0
        bounds = CGRect(
            x: -safeAreaInsets.leading, y: -safeAreaInsets.top,
            width: size.width + safeAreaInsets.leading + safeAreaInsets.trailing,
            height: size.height + safeAreaInsets.top + safeAreaInsets.bottom
        )
        compact = bounds.width < 650
        let alignsToScreen = topNavigationInsets.top == 0 && navigationInset > 0
        guideIsScreenAligned = alignsToScreen
        let side: CGFloat = topNavigationInsets.top > 0 ? topNavigationInsets.trailing
            : (alignsToScreen ? glass.trailingInset : 32)
        let leading = topNavigationInsets.top > 0 ? topNavigationInsets.leading
            : (alignsToScreen ? glass.leadingInset - navigationInset : 32)
        let top = max(32, topNavigationInsets.top > 0 ? topNavigationInsets.top : safeAreaInsets.top)
            + (nativeNavigation || topNavigationInsets.top > 0 ? 16 : 0)
        let bottom: CGFloat = 20
        guideSideBleed = 0
        guideLeadingInset = 0
        guideTrailingInset = 0
        heroLeadingShift = 0
        contentFrame = CGRect(
            x: bounds.minX + leading + navigationInset, y: bounds.minY + top,
            width: max(1, bounds.width - leading - side - navigationInset),
            height: max(1, bounds.height - top - bottom)
        )
        short = false
        self.isSearching = isSearching
        let browsingHeroHeight = short ? 100 : min(
            contentFrame.height * (largeText ? 0.48 : 0.30),
            largeText ? 440 : (compact ? 184 : 236)
        )
        let videoLeading = bounds.minX
        let videoWidth = bounds.width
        let hero = min(
            max(0, glass.guideTop - LiveTVLayout.sectionGap - (contentFrame.minY - bounds.minY)),
            contentFrame.height * 0.45
        )
        heroHeight = isSearching
            ? min(browsingHeroHeight, largeText ? 230 : (compact ? 140 : 180))
            : hero
        metadataWidth = compact || largeText ? contentFrame.width : contentFrame.width * 0.56
        let videoHeight = videoWidth * 9 / 16
        let videoTop = bounds.minY
        videoFrame = CGRect(
            x: videoLeading,
            y: videoTop,
            width: videoWidth, height: videoHeight
        )
        fadeEnd = min(bounds.height * 0.82, videoHeight * 0.88)
    }
}

struct LiveTVVideoPlacement: ViewModifier, Animatable {
    var frame: CGRect
    var focus: VideoCardFocus?

    var animatableData: AnimatablePair<
        AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>>, CGFloat
    > {
        get { .init(.init(.init(frame.origin.x, frame.origin.y), .init(frame.width, frame.height)),
                    focus?.horizontalInset ?? 0) }
        set {
            frame = CGRect(x: newValue.first.first.first, y: newValue.first.first.second,
                           width: newValue.first.second.first, height: newValue.first.second.second)
            focus?.horizontalInset = newValue.second
        }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.videoCardFocus, focus)
            .frame(width: max(0, frame.width), height: max(0, frame.height))
            .position(x: frame.midX, y: frame.midY)
    }
}

struct LiveTVVideoClip: Shape {
    var reflectionHeight: CGFloat
    var topReflectionHeight: CGFloat = 0
    var leftReflectionWidth: CGFloat = 0
    var rightReflectionWidth: CGFloat = 0
    var cornerRadius: CGFloat
    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat>> {
        get {
            AnimatablePair(AnimatablePair(reflectionHeight, topReflectionHeight),
                           AnimatablePair(AnimatablePair(leftReflectionWidth, rightReflectionWidth), cornerRadius))
        }
        set {
            reflectionHeight = newValue.first.first
            topReflectionHeight = newValue.first.second
            leftReflectionWidth = newValue.second.first.first
            rightReflectionWidth = newValue.second.first.second
            cornerRadius = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        Path(roundedRect: CGRect(x: rect.minX - leftReflectionWidth, y: rect.minY - topReflectionHeight,
                                width: rect.width + leftReflectionWidth + rightReflectionWidth,
                                height: rect.height + reflectionHeight + topReflectionHeight),
             cornerRadius: cornerRadius)
    }
}

struct LiveTVBrowseLayout<Header: View, Sidebar: View, Guide: View>: View {
    let layout: LiveTVPreviewLayout
    var extendsGuideToEdges = true
    @ViewBuilder let header: () -> Header
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let guide: () -> Guide
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        HStack(alignment: .top, spacing: layout.sidebarWidth > 0 ? LiveTVLayout.sectionGap : 0) {
            sidebarSlot
            VStack(spacing: layout.sectionGap) {
                header()
                guideSlot
            }
            .frame(width: layout.guideWidth)
        }
        .animation(reduceMotion ? nil : LiveTVLayout.sidebarAnimation, value: layout.hidesSidebar)
    }

    @ViewBuilder private var sidebarSlot: some View {
        if layout.availableSidebarWidth > 0 {
            ZStack(alignment: .topLeading) {
                sidebar()
                    .frame(width: layout.availableSidebarWidth)
                    .geometryGroup()
                    .offset(x: layout.hidesSidebar
                        ? layout.availableSidebarWidth * (layoutDirection == .rightToLeft ? 1 : -1) : 0)
                    .opacity(layout.hidesSidebar ? 0 : 1)
                    .allowsHitTesting(!layout.hidesSidebar)
                    .accessibilityHidden(layout.hidesSidebar)
            }
            .frame(width: layout.sidebarWidth, alignment: .leading)
            .modifier(PrototypeSidebarViewport(
                sidebarWidth: layout.availableSidebarWidth,
                fadeWidth: layout.sidebarLeadingFadeWidth
            ))
        }
    }

    private var guideSlot: some View {
        guide()
            .frame(width: layout.guideWidth + leadingExtension + trailingExtension)
            .padding(.leading, -leadingExtension)
            .padding(.trailing, -trailingExtension)
            .padding(.bottom, -layout.guideBottomExtension)
    }

    private var leadingExtension: CGFloat { extendsGuideToEdges ? layout.guideLeadingExtension : 0 }
    private var trailingExtension: CGFloat { extendsGuideToEdges ? layout.guideTrailingExtension : 0 }
}

struct PrototypeSidebarViewport: ViewModifier {
    let sidebarWidth: CGFloat
    let fadeWidth: CGFloat

    func body(content: Content) -> some View {
        let shadowRoom = LiveTVLayout.inset
        let leadingRoom = fadeWidth > 0 ? fadeWidth : shadowRoom
        content
            .padding(.leading, leadingRoom)
            .padding(.trailing, shadowRoom)
            .padding(.vertical, shadowRoom)
            .clipped()
            .mask(alignment: .leading) {
                LeadingEdgeFadeMask(fadeWidth: fadeWidth)
                    .frame(width: sidebarWidth + leadingRoom + shadowRoom)
            }
            .padding(.vertical, -shadowRoom)
            .padding(.trailing, -shadowRoom)
            .padding(.leading, -leadingRoom)
    }
}


struct LiveTVGuidePlacement<Content: View>: View {
    let frame: CGRect
    let canvasWidth: CGFloat
    @ViewBuilder let content: () -> Content
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        content()
            .frame(width: frame.width, height: frame.height)
            .position(
                x: layoutDirection == .rightToLeft ? canvasWidth - frame.midX : frame.midX,
                y: frame.midY
            )
    }
}

struct PrototypePreviewScrim: View {
    let layout: LiveTVPreviewLayout
    let reduceTransparency: Bool
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled

    var body: some View {
        ZStack(alignment: .top) {
            HeroLegibilityScrim(
                tone: palette.backgroundBase, edgePeak: 0.96, wash: 0.08,
                edges: [.leading], bottomFadeTop: 0.3
            )
            if gradientEnabled {
                AppBackground(palette: palette)
                    .mask {
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                                .frame(height: layout.fadeEnd)
                            Color.white
                        }
                    }
            } else {
                VStack(spacing: 0) {
                    LinearGradient(
                        stops: (0 ... 24).map { step in
                            let t = Double(step) / 24
                            return .init(color: palette.backgroundBase.opacity(t * t * (3 - 2 * t)), location: t)
                        },
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: layout.fadeEnd)
                    palette.backgroundBase
                }
            }
            if reduceTransparency {
                palette.backgroundBase
                    .frame(width: layout.metadataWidth + 48, height: layout.heroHeight)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, layout.contentFrame.minY - layout.bounds.minY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct LiveTVPreviewHero: View {
    let channel: LiveTVChannel?
    let program: LiveTVProgram?
    let layout: LiveTVPreviewLayout
    let watch: () -> Void
    var watchTitle: LocalizedStringResource?
    var isLoading = false
    var activityLabel: LocalizedStringResource?
    var glass: PrototypeGlassHeroInputs?
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale

    var body: some View {
        Group {
            if isLoading {
                LiveTVPreviewHeroSkeleton(layout: layout)
            } else if let glass {
                PrototypeGlassHero(
                    channel: channel, program: program, layout: layout, inputs: glass,
                    watch: watch, watchTitle: watchTitle)
            } else {
                legacyBody
            }
        }
        .frame(width: layout.heroWidth, height: layout.heroHeight, alignment: layout.heroAlignment)
        #if DEBUG
        .modifier(LiveTVHeroLayoutObservation(phase: isLoading ? "loading" : "content"))
        #endif
    }

    @ViewBuilder private var legacyBody: some View {
        Group {
            if isLoading {
                LiveTVPreviewHeroSkeleton(layout: layout)
            } else if let channel {
                if layout.compact {
                    compactBar(channel)
                } else if layout.short {
                    shortBar(channel)
                } else {
                    VStack(alignment: .leading, spacing: LiveTVLayout.smallGap) {
                        HStack(alignment: .top, spacing: LiveTVLayout.sectionGap) {
                            artwork(channel)
                            details(channel)
                                .frame(maxWidth: .infinity, maxHeight: artSize.height, alignment: .topLeading)
                                .clipped()
                        }
                        .frame(height: artSize.height, alignment: .top)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: LiveTVLayout.rowGap) {
                    Text("Find your next channel")
                        .font(.title.weight(.semibold))
                    Text("Browse by channel, genre or what's on.")
                        .font(.subheadline).foregroundStyle(palette.secondaryText)
                }
                .frame(width: layout.metadataWidth, alignment: .leading)
            }
        }
    }

    private func shortBar(_ channel: LiveTVChannel) -> some View {
        HStack(alignment: .center, spacing: LiveTVLayout.gap) {
            artwork(channel)
            details(channel)
                .frame(maxWidth: layout.metadataWidth, maxHeight: artSize.height, alignment: .leading)
                .clipped()
            Spacer(minLength: 0)
        }
        .frame(height: layout.heroHeight, alignment: .center)
    }

    private var artSize: CGSize {
        layout.heroArtworkSize
    }

    private var watchButton: some View {
        Button(action: watch) {
            Label {
                Text(watchTitle ?? "Watch channel")
            } icon: {
                Image(systemName: watchTitle == nil ? "play.fill" : "rectangle.split.2x2")
            }
        }
        .font(.subheadline.weight(.semibold))
        .plozzGlassPillButton()
        .accessibilityIdentifier("live-tv-info-watch")
    }

    private func compactBar(_ channel: LiveTVChannel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: LiveTVLayout.gap) {
                artwork(channel)
                VStack(alignment: .leading, spacing: LiveTVLayout.smallGap) {
                    Text(channel.name)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(2)
                    watchButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(program?.title ?? channel.name)
                .font(.headline)
                .lineLimit(1)
            Group {
                if let program {
                    timing(program)
                } else {
                    Text(channel.category).lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(palette.secondaryText)
            Text(program?.playerInfo.summary ?? " ")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .lineLimit(2, reservesSpace: true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func artwork(_ channel: LiveTVChannel) -> some View {
        let size = artSize
        return ZStack {
            palette.primaryText.opacity(0.06)
            if let url = program?.details?.artworkURL {
                FallbackAsyncImage(references: [.remote(url)]) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    logo(channel, size: size)
                }
            } else {
                logo(channel, size: size)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: LiveTVLayout.logoRadius, style: .continuous))
        #if DEBUG
        .modifier(LiveTVBrowseLayoutObservation(element: "artwork"))
        #endif
        .accessibilityHidden(true)
    }

    private func logo(_ channel: LiveTVChannel, size: CGSize) -> some View {
        LiveTVStationMark(channel: channel, plateSize: size)
    }

    private func details(_ channel: LiveTVChannel) -> some View {
        VStack(alignment: .leading, spacing: layout.compact ? 2 : LiveTVLayout.smallGap) {
            Text(program == nil ? channel.category : channel.name)
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
                .padding(.trailing, 44)
                .overlay(alignment: .trailing) {
                    if let activityLabel {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel(Text(activityLabel))
                            .allowsHitTesting(false)
                    }
                }
            Text(program?.title ?? channel.name)
                .font((layout.compact ? Font.headline : Font.title3).weight(.semibold))
                .lineLimit(1)
            if let program {
                timing(program)
                if let summary = program.playerInfo.summary {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(layout.compact || layout.short ? 2 : 3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func timing(_ program: LiveTVProgram) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: LiveTVLayout.gap) {
                Text(verbatim: program.start.formatted(.dateTime.hour().minute().locale(locale)))
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(palette.secondaryText.opacity(0.35))
                        Capsule().fill(palette.primaryText)
                            .frame(width: geometry.size.width * program.progress(at: context.date))
                    }
                }
                .frame(maxWidth: layout.compact ? .infinity : 220)
                .frame(height: 6)
                Text(verbatim: program.end.formatted(.dateTime.hour().minute().locale(locale)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(palette.secondaryText)
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(program.start.formatted(.dateTime.hour().minute().locale(locale))) – \(program.end.formatted(.dateTime.hour().minute().locale(locale)))"))
        }
    }
}

struct LiveTVSearchSummary: View {
    let channelCount: Int
    let category: String?
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: LiveTVLayout.smallGap) {
            Text("\(channelCount) channels")
            if let category {
                Text("in \(category)", comment: "Search summary: channels in the named category or genre. %@ is a category, not a time duration.")
            }
        }
        .font(.subheadline)
        .foregroundStyle(palette.secondaryText)
        .lineLimit(1)
    }
}
#endif
