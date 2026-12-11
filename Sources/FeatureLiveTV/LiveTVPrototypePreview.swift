import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct PrototypePreviewLayout {
    let bounds: CGRect
    let contentFrame: CGRect
    let browseFrame: CGRect
    let heroHeight: CGFloat
    let videoFrame: CGRect
    let fadeEnd: CGFloat
    let metadataWidth: CGFloat
    let compact: Bool
    /// A phone on its side: wide enough for the TV's side-by-side info bar,
    /// but with so little height that the bar has to be one short strip and
    /// the gaps tighten, or the guide below it shows barely a row.
    let short: Bool
    let hidesSidebar: Bool
    /// How far the phone's guide reaches past the content margins on each
    /// side, halving the dead space beside the logos and the trailing fade.
    /// Nothing where the edge is a notch or rounded-corner inset.
    let guideSideBleed: CGFloat
    private let isSearching: Bool

    var videoReflectionHeight: CGFloat {
        #if os(iOS)
        guard heroHeight > 0 else { return 0 }
        return min(videoFrame.height, (bounds.maxY - videoFrame.maxY) * 0.65)
        #else
        return 0
        #endif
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

    /// The gap between the info bar, the toolbar and the guide.
    var sectionGap: CGFloat { short || isSearching ? PrototypeLayout.smallGap : PrototypeLayout.sectionGap }

    var heroArtworkSize: CGSize {
        let height = max(0, min(heroHeight - PrototypeLayout.smallGap, compact ? 92 : 220))
        return CGSize(width: (height * 16 / 9).rounded(), height: height.rounded())
    }

    #if os(tvOS)
    var cornerWidthLimit: CGFloat { contentFrame.width * 0.4 }

    var guideMediaFrame: CGRect {
        let width = min(heroArtworkSize.width, cornerWidthLimit)
        return CGRect(x: contentFrame.maxX - width, y: contentFrame.minY, width: width, height: width * 9 / 16)
    }

    func cornerPreviewFrame(in screen: CGRect, aspectRatio: CGFloat?, headerHeight: CGFloat?) -> CGRect {
        let inset = bounds.maxX - contentFrame.maxX
        let guideTop = contentFrame.minY + (headerHeight ?? heroHeight) + sectionGap
        let top = screen.minY + inset
        let slot = CGRect(x: screen.maxX - inset - cornerWidthLimit, y: top,
                          width: cornerWidthLimit, height: max(0, guideTop - inset - top))
        let picture = LiveTVMultiviewGeometry.contentFrame(in: slot, aspectRatio: aspectRatio)
        return picture.offsetBy(dx: slot.maxX - picture.maxX, dy: 0)
    }
    #endif

    var heroAlignment: Alignment {
        #if os(tvOS)
        .topLeading
        #else
        .bottomLeading
        #endif
    }

    var availableSidebarWidth: CGFloat {
        #if os(tvOS)
        guard contentFrame.width >= 960,
              contentFrame.height - heroHeight - PrototypeLayout.sectionGap >= 420 else { return 0 }
        let preferred: CGFloat = contentFrame.width >= 1_400 ? 384 : 320
        return min(preferred, contentFrame.width - PrototypeLayout.sectionGap
            - PrototypeLayout.guideInset * 2 - PrototypeLayout.compactWidth)
        #else
        return Self.categorySidebarWidth(contentFrame.size)
        #endif
    }

    #if os(iOS)
    private static func hasRoomForCategorySidebar(_ size: CGSize) -> Bool {
        size.width >= 700 && size.height >= 500
    }

    private static func categorySidebarWidth(_ size: CGSize) -> CGFloat {
        guard hasRoomForCategorySidebar(size) else { return 0 }
        return size.width >= 1_400 ? 272 : (size.width >= 960 ? 224 : 200)
    }
    #endif

    var sidebarWidth: CGFloat { hidesSidebar ? 0 : availableSidebarWidth }

    var columnGap: CGFloat {
        guard sidebarWidth > 0 else { return 0 }
        #if os(tvOS)
        // Inside the shared panel, the guide already supplies the gutter before its stations.
        if !isSearching { return 0 }
        #endif
        return PrototypeLayout.sectionGap
    }

    var guideWidth: CGFloat {
        contentFrame.width - sidebarWidth - columnGap
    }

    var heroWidth: CGFloat {
        contentFrame.width
    }

    var guideTrailingExtension: CGFloat {
        #if os(tvOS)
        0
        #else
        guideSideBleed
        #endif
    }

    var guideLeadingExtension: CGFloat {
        #if os(tvOS)
        0
        #else
        guideSideBleed
        #endif
    }

    init(
        size: CGSize, safeAreaInsets: EdgeInsets = EdgeInsets(),
        navigationInset: CGFloat = 0, nativeNavigation: Bool = false,
        topNavigationInsets: EdgeInsets = EdgeInsets(),
        largeText: Bool = false, isSearching: Bool = false,
        hidesSidebar: Bool = false, showsCategories: Bool = false,
        showsVideoPreview: Bool = false, toolbarControlsBottom: CGFloat? = nil,
        viewportBottom: CGFloat? = nil
    ) {
        #if os(tvOS)
        self.hidesSidebar = hidesSidebar
        #else
        self.hidesSidebar = isSearching
        #endif
        bounds = CGRect(
            x: -safeAreaInsets.leading, y: -safeAreaInsets.top,
            width: size.width + safeAreaInsets.leading + safeAreaInsets.trailing,
            height: size.height + safeAreaInsets.top + safeAreaInsets.bottom
        )
        compact = bounds.width < 650
        #if os(tvOS)
        let side: CGFloat = topNavigationInsets.top > 0 ? topNavigationInsets.trailing : 32
        // The rail and guide share physical-screen coordinates. Title-safe insets
        // can change during mounting and must not move or resize the pinned guide.
        let leading = (topNavigationInsets.top > 0 ? topNavigationInsets.leading : 32)
            + (navigationInset > 0 ? PrototypeLayout.inset : 0)
        // The retained fullscreen host may report zero safe area even under the
        // native sidebar's collapsed tab. Reserve its header, as Library does.
        let nativeTop = nativeNavigation && topNavigationInsets.top == 0
            ? max(120, safeAreaInsets.top) : safeAreaInsets.top
        let top = max(32, topNavigationInsets.top > 0 ? topNavigationInsets.top : nativeTop)
            + (nativeNavigation || topNavigationInsets.top > 0 ? 16 : 0)
        let bottom = max(0, side - max(0, (viewportBottom ?? bounds.maxY) - bounds.maxY))
        guideSideBleed = 0
        #else
        let side = max(16, safeAreaInsets.trailing)
        let leading = max(16, safeAreaInsets.leading)
        guideSideBleed = side == 16 && leading == 16 && navigationInset == 0 ? 14 : 0
        let top = max(12, safeAreaInsets.top)
        let bottom = max(12, safeAreaInsets.bottom)
        #endif
        contentFrame = CGRect(
            x: bounds.minX + leading + navigationInset, y: bounds.minY + top,
            width: max(1, bounds.width - leading - side - navigationInset),
            height: max(1, bounds.height - top - bottom)
        )
        #if os(tvOS)
        browseFrame = CGRect(x: contentFrame.minX, y: contentFrame.minY, width: contentFrame.width,
                             height: max(1, (viewportBottom ?? bounds.maxY) - contentFrame.minY))
        short = false
        self.isSearching = isSearching
        #else
        browseFrame = contentFrame
        short = !compact && !largeText && contentFrame.height < 500
        self.isSearching = isSearching || (showsCategories && !Self.hasRoomForCategorySidebar(contentFrame.size))
        #endif
        let browsingHeroHeight = short ? 100 : min(
            contentFrame.height * (largeText ? 0.48 : 0.30),
            // Just the info bar: the art and its gap on a TV (no dead band above
            // it), and on a phone the art row plus three lines of text.
            // (184 on a phone is its bar's content exactly: art row, title,
            // timing and two lines of summary, with no dead band above.)
            largeText ? 440 : (compact ? 184 : 236)
        )
        #if os(tvOS)
        let videoLeading = bounds.minX
        let videoWidth = bounds.width
        // Budget one title and four caption lines, including their leading,
        // independently of how much metadata the focused channel supplies.
        let caption = ceil(UIFont.preferredFont(forTextStyle: .caption1).lineHeight)
        let title = ceil(UIFont.preferredFont(forTextStyle: .title3).lineHeight)
        let detailsHeight = title + 4 * (caption + PrototypeLayout.smallGap)
        heroHeight = min(browsingHeroHeight, largeText ? 330 : (isSearching ? 150 : detailsHeight))
        #else
        let categoryWidth = Self.categorySidebarWidth(contentFrame.size)
        let videoLeading = categoryWidth > 0
            ? contentFrame.minX + categoryWidth + PrototypeLayout.sectionGap - guideSideBleed
            : bounds.minX + safeAreaInsets.leading
        let videoWidth = max(1, bounds.maxX - safeAreaInsets.trailing - videoLeading)
        let previewTop = (toolbarControlsBottom ?? contentFrame.minY) + 8
        let previewHeight = min(videoWidth * 9 / 16, max(0, bounds.maxY - previewTop) * 0.48)
        heroHeight = self.isSearching || !showsVideoPreview
            ? 0 : max(0, previewTop + previewHeight - contentFrame.minY)
        #endif
        metadataWidth = compact || largeText ? contentFrame.width : contentFrame.width * 0.56
        #if os(iOS)
        let videoHeight = previewHeight
        let videoTop = previewTop
        #else
        let videoHeight = videoWidth * 9 / 16
        let videoTop = bounds.minY
        #endif
        videoFrame = CGRect(
            x: videoLeading,
            y: videoTop,
            width: videoWidth, height: videoHeight
        )
        fadeEnd = min(bounds.height * 0.82, videoHeight * 0.88)
    }
}

/// Interpolate layout proposals so embedded video surfaces resize on every frame,
/// rather than jumping to their final bounds underneath an animated SwiftUI frame.
struct PrototypeVideoPlacement: ViewModifier, Animatable {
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

struct PrototypeVideoClip: Shape {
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

struct PrototypeGuideHitRegion: Shape {
    var top: CGFloat
    var sidebarWidth: CGFloat = 0
    var sidebarOnTrailing = false

    func path(in rect: CGRect) -> Path {
        var path = Path(CGRect(x: rect.minX, y: rect.minY + top, width: rect.width,
                               height: max(0, rect.height - top)))
        if sidebarWidth > 0 {
            path.addRect(CGRect(x: sidebarOnTrailing ? rect.maxX - sidebarWidth : rect.minX,
                                y: rect.minY, width: sidebarWidth, height: max(0, top)))
        }
        return path
    }
}

struct PrototypeBrowseLayout<Header: View, Sidebar: View, Guide: View>: View {
    let layout: PrototypePreviewLayout
    var extendsGuideToEdges = true
    @ViewBuilder let header: () -> Header
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let guide: () -> Guide
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: layout.sectionGap) {
            header()
            HStack(alignment: .top, spacing: layout.columnGap) {
                sidebarSlot
                guideSlot
                    .frame(width: layout.guideWidth)
            }
            // The content and its stationary glass share one extended outline at the screen bottom.
            .padding(.bottom, LiveTVGuidePanel.radius)
            .clipShape(.rect(cornerRadius: LiveTVGuidePanel.radius))
            .background {
                LiveTVGuidePanel()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .padding(.bottom, -LiveTVGuidePanel.radius)
            .animation(reduceMotion ? nil : PrototypeLayout.sidebarAnimation, value: layout.hidesSidebar)
        }
        #else
        HStack(alignment: .top, spacing: layout.columnGap) {
            sidebarSlot
            VStack(spacing: PrototypeLayout.smallGap) {
                header()
                    .zIndex(1)
                guideSlot
            }
            .frame(width: layout.guideWidth)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: layout.heroHeight)
        #endif
    }

    @ViewBuilder private var sidebarSlot: some View {
        if layout.availableSidebarWidth > 0 {
            ZStack(alignment: .topLeading) {
                #if os(tvOS)
                // Keep the native scroll view and its viewport intact while the pane is hidden.
                sidebar()
                    .padding([.leading, .top], PrototypeLayout.sectionGap)
                    .frame(width: layout.availableSidebarWidth)
                    .geometryGroup()
                    .offset(x: layout.hidesSidebar
                        ? layout.availableSidebarWidth * (layoutDirection == .rightToLeft ? 1 : -1) : 0)
                    .opacity(layout.hidesSidebar ? 0 : 1)
                    .allowsHitTesting(!layout.hidesSidebar)
                #else
                if layout.sidebarWidth > 0 {
                    sidebar()
                        .frame(width: layout.availableSidebarWidth)
                }
                #endif
            }
            .frame(width: layout.sidebarWidth, alignment: .leading)
            #if os(tvOS)
            .accessibilityElement(children: .contain)
            .accessibilityHidden(layout.hidesSidebar)
            #else
            .clipped()
            #endif
        }
    }

    private var guideSlot: some View {
        guide()
            .frame(width: layout.guideWidth + leadingExtension + trailingExtension)
            .padding(.leading, -leadingExtension)
            .padding(.trailing, -trailingExtension)
    }

    private var leadingExtension: CGFloat { extendsGuideToEdges ? layout.guideLeadingExtension : 0 }
    private var trailingExtension: CGFloat { extendsGuideToEdges ? layout.guideTrailingExtension : 0 }
}

#if os(iOS)
private struct PrototypeScrollTopBoundaryKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var prototypeScrollTopBoundary: CGFloat? {
        get { self[PrototypeScrollTopBoundaryKey.self] }
        set { self[PrototypeScrollTopBoundaryKey.self] = newValue }
    }
}

struct PrototypeScrollUnderlap: ViewModifier {
    @Environment(\.prototypeScrollTopBoundary) private var topBoundary
    @State private var topInset: CGFloat = 0

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                content
                    // Keep the search row in the preview layout while preserving
                    // its resting clearance inside the expanded scroll viewport.
                    .safeAreaBar(edge: .top, spacing: 0) {
                        Color.clear.frame(height: topInset)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
            } else {
                content
            }
        }
        .padding(.top, -topInset)
        .onGeometryChange(for: CGFloat.self) { geometry in
            if #available(iOS 26.0, *) {
                topBoundary.map { max(0, geometry.frame(in: .global).minY - $0) } ?? 0
            } else {
                0
            }
        } action: {
            topInset = $0
        }
    }
}

#endif

struct PrototypeGuidePlacement<Content: View>: View {
    let frame: CGRect
    let canvasWidth: CGFloat
    @ViewBuilder let content: () -> Content
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        content()
            .frame(width: frame.width, height: frame.height)
            #if os(tvOS)
            // The layout reserves the rail on the logical leading edge; position mirrors it in RTL.
            .position(x: frame.midX, y: frame.midY)
            #else
            .position(
                x: layoutDirection == .rightToLeft ? canvasWidth - frame.midX : frame.midX,
                y: frame.midY
            )
            #endif
    }
}

/// The player stays mounted beneath this scrim; watching only removes the guide.
struct PrototypePreviewScrim: View {
    let layout: PrototypePreviewLayout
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

/// The guide's info bar: the programme's art (the channel's logo when the guide
/// has none) with the channel, title, a progress bar between the start and end
/// times, and "subtitle – description" beside it.
struct PrototypePreviewHero: View {
    let channel: LiveTVPrototypeChannel?
    let program: LiveTVPrototypeProgram?
    let layout: PrototypePreviewLayout
    let watch: () -> Void
    var watchTitle: LocalizedStringResource?
    var isLoading = false
    var activityLabel: LocalizedStringResource?
    var showsProgrammeArtwork = true
    var reservesPhysicalRightCorner = false
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale

    var body: some View {
        Group {
            if isLoading {
                PrototypePreviewHeroSkeleton(layout: layout)
            } else if let channel {
                #if os(tvOS)
                details(channel)
                    .frame(maxWidth: min(layout.metadataWidth, max(0, layout.heroWidth
                        - (reservesPhysicalRightCorner ? layout.cornerWidthLimit : layout.guideMediaFrame.width)
                        - PrototypeLayout.sectionGap)), alignment: .topLeading)
                #else
                if layout.compact {
                    compactBar(channel)
                } else if layout.short {
                    shortBar(channel)
                } else {
                    // Top-aligned in a box the art's height, so the art and the
                    // first line of text sit in the same place whatever the text
                    // or the image's own proportions turn out to be.
                    VStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
                        HStack(alignment: .top, spacing: PrototypeLayout.sectionGap) {
                            artwork(channel)
                            details(channel)
                                .frame(maxWidth: .infinity, maxHeight: artSize.height, alignment: .topLeading)
                                .clipped()
                        }
                        .frame(height: artSize.height, alignment: .top)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        #if os(iOS)
                        watchButton
                        #endif
                    }
                }
                #endif
            } else {
                VStack(alignment: .leading, spacing: PrototypeLayout.rowGap) {
                    Text("Find your next channel")
                        .font(.title.weight(.semibold))
                    Text("Browse by channel, genre or what's on.")
                        .font(.subheadline).foregroundStyle(palette.secondaryText)
                }
                .frame(width: layout.metadataWidth, alignment: .leading)
            }
        }
        #if os(tvOS)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: layout.heroWidth, alignment: reservesPhysicalRightCorner && layoutDirection == .rightToLeft ? .trailing : .leading)
        .frame(minHeight: layout.heroHeight, alignment: channel != nil && !isLoading ? .bottomLeading : .topLeading)
        .overlay(alignment: reservesPhysicalRightCorner && layoutDirection == .rightToLeft ? .topLeading : .topTrailing) {
            let url = showsProgrammeArtwork && !isLoading ? program?.details?.artworkURL : nil
            ZStack {
                if let url, url != channel?.logoURL {
                    FallbackAsyncImage(references: [.remote(url)], variant: .heroPreview) { image in
                        image.resizable().scaledToFit()
                    } placeholder: { Color.clear }
                    .id(url)
                    .transition(.opacity)
                }
            }
            .frame(width: layout.guideMediaFrame.width, height: layout.guideMediaFrame.height)
            .clipShape(.rect(cornerRadius: PrototypeLayout.logoRadius))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: url)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        #else
        .frame(width: layout.heroWidth, height: layout.heroHeight, alignment: layout.heroAlignment)
        .clipped()
        #endif
        #if DEBUG
        .modifier(PrototypeHeroLayoutObservation(phase: isLoading ? "loading" : "content"))
        #endif
    }

    /// The TV's info bar squeezed into a phone's landscape strip: art, then
    /// the details, then Watch, all on one line so none of it needs a row of
    /// its own.
    private func shortBar(_ channel: LiveTVPrototypeChannel) -> some View {
        HStack(alignment: .center, spacing: PrototypeLayout.gap) {
            artwork(channel)
            details(channel)
                .frame(maxWidth: layout.metadataWidth, maxHeight: artSize.height, alignment: .leading)
                .clipped()
            #if os(iOS)
            watchButton
                .fixedSize()
            #endif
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
        #if os(iOS)
        .plozzActionButton(role: .secondary)
        #else
        .font(.subheadline.weight(.semibold))
        .plozzGlassPillButton()
        #endif
        .accessibilityIdentifier("live-tv-info-watch")
    }

    /// The phone's info bar, top to bottom: the art beside its channel and the
    /// Watch button, then the title, the progress bar between its times, and
    /// "subtitle – description". Every line keeps its place whether or not the
    /// guide has it, so tapping from programme to programme never reflows.
    private func compactBar(_ channel: LiveTVPrototypeChannel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: PrototypeLayout.gap) {
                artwork(channel)
                VStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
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

    /// A fixed 16:9 plate with the art fitted inside it, never cropped or
    /// resized to the image: a poster and a wide still occupy the same box.
    private func artwork(_ channel: LiveTVPrototypeChannel) -> some View {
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
        .clipShape(RoundedRectangle(cornerRadius: PrototypeLayout.logoRadius, style: .continuous))
        #if DEBUG
        .modifier(PrototypeBrowseLayoutObservation(element: "artwork"))
        #endif
        .accessibilityHidden(true)
    }

    private func logo(_ channel: LiveTVPrototypeChannel, size: CGSize) -> some View {
        PrototypeStationMark(channel: channel, plateSize: size)
    }

    private func details(_ channel: LiveTVPrototypeChannel) -> some View {
        VStack(alignment: .leading, spacing: layout.compact ? 2 : PrototypeLayout.smallGap) {
            Text(program == nil ? channel.category : channel.name)
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
                #if os(tvOS)
                .padding(.trailing, 44)
                .overlay(alignment: .trailing) {
                    if let activityLabel {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel(Text(activityLabel))
                            .allowsHitTesting(false)
                    }
                }
                #endif
            Text(program?.title ?? channel.name)
                .font((layout.compact ? Font.headline : Font.title3).weight(.semibold))
                .lineLimit(1)
            if let program {
                timing(program)
                if let summary = program.playerInfo.summary {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        #if os(tvOS)
                        .lineLimit(2)
                        #else
                        .lineLimit(layout.compact || layout.short ? 2 : 3)
                        #endif
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Start time, how far through the programme we are, end time.
    private func timing(_ program: LiveTVPrototypeProgram) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: PrototypeLayout.gap) {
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

struct PrototypeSearchSummary: View {
    let channelCount: Int
    let category: String?
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: PrototypeLayout.smallGap) {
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
