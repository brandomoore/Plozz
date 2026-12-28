import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

enum PrototypeLayout {
    static let sidebarAnimation = Animation.easeInOut(duration: 0.28)
    static let gap = PlozzTheme.Spacing.medium
    static let smallGap = PlozzTheme.Spacing.xSmall
    static let radius = PlozzTheme.Metrics.cornerRadius
    static let sectionGap = PlozzTheme.Spacing.large
    static let cellGap = PlozzTheme.Spacing.xSmall
    static let columnGap = cellGap
    #if os(iOS)
    static let rowGap = cellGap
    #else
    static let rowGap = PlozzTheme.Spacing.medium
    #endif
    static let rowInset = PlozzTheme.Spacing.medium
    static let logoRadius = PlozzTheme.Metrics.Radius.content
    /// Compact TV and phone rows use smaller corners; tablet rows retain
    /// their concentric logo-plate inset.
    static var rowRadius: CGFloat {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone ? 14 : logoRadius + rowInset
        #else
        PlozzTheme.Metrics.Radius.content
        #endif
    }
    static let programInset: CGFloat = 0
    static var programRadius: CGFloat { rowRadius - programInset }
    static let horizontalFade = PlozzTheme.Spacing.large
    static let verticalFade = PlozzTheme.Spacing.xLarge
    static let minimumGuideOpacity = 0.05
    static let guideInset = PlozzTheme.Metrics.Radius.inset
    static let stationArtworkInset = guideInset + 8
    static let guideTrailingInset = guideInset
    static var guideRadius: CGFloat { rowRadius + guideInset }
    static let controlRadius = PlozzTheme.Metrics.Radius.control
    static let controlInset = PlozzTheme.Spacing.xSmall
    static let controlGroupRadius = controlRadius + controlInset
    #if os(tvOS)
    static let inset = PlozzTheme.Spacing.xLarge
    static let stationSize: CGFloat = 96
    static let controlHeight: CGFloat = 56
    static let guideFontSize: CGFloat = 26
    static let sectionFontSize: CGFloat = 22
    static let rowTextVerticalInset: CGFloat = 20
    static let rowHeight = ceil(UIFont.systemFont(ofSize: guideFontSize).lineHeight) + rowTextVerticalInset * 2
    #else
    static let inset = PlozzTheme.Spacing.medium
    static let stationSize: CGFloat = 80
    static let controlHeight: CGFloat = 44
    static let guideFontSize: CGFloat = 16
    static let sectionFontSize: CGFloat = 14
    static let rowHeight = stationSize + rowInset * 2
    #endif
    #if os(tvOS)
    static let stationColumnWidth: CGFloat = 140
    static let guideStationArtworkInset: CGFloat = 4
    static let guideStationHorizontalArtworkInset: CGFloat? = 20
    #else
    static let stationColumnWidth = stationSize * 1.75 + rowInset * 2
    static let guideStationArtworkInset = stationArtworkInset
    static let guideStationHorizontalArtworkInset: CGFloat? = nil
    #endif
    static var guideShape: UnevenRoundedRectangle {
        #if os(tvOS)
        let bottom: CGFloat = 0
        let trailing: CGFloat = 0
        #else
        // Square along the bottom: the list fades out toward the tab bar
        // (see the guide's scroll fade) rather than being cut by a curve.
        let bottom: CGFloat = 0
        let trailing = guideRadius
        #endif
        return UnevenRoundedRectangle(
            topLeadingRadius: guideRadius, bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom, topTrailingRadius: trailing
        )
    }

    /// Below this the guide is a phone's: a narrow channel column, shorter rows
    /// and one hour of programmes across the screen.
    static let compactWidth: CGFloat = 650

    // The guide's own vertical rhythm on touch is a step tighter than the
    // TV's: section labels and the time ruler read at arm's length, and every
    // point they give back is guide.
    #if os(iOS)
    static let sectionLabelHeight: CGFloat = 22
    static let rulerHeight: CGFloat = 28
    static let sectionLabelGap: CGFloat = 2
    static let toolbarGuideGap: CGFloat = 4
    static let rulerGap: CGFloat = 4
    #else
    static let sectionLabelHeight: CGFloat = 44
    static let rulerHeight: CGFloat = 44
    static let sectionLabelGap: CGFloat = rowGap
    static let toolbarGuideGap: CGFloat = sectionGap
    static let rulerGap: CGFloat = gap
    #endif
    static let compactStationWidth: CGFloat = 88
    static let compactRowHeight: CGFloat = 64

    static func isCompact(_ width: CGFloat) -> Bool { width < compactWidth }

    /// A phone keeps its short rows and narrow channel column on its side too:
    /// landscape has no more height than portrait has width, so full-size rows
    /// left room for barely one. The extra width goes to programme time
    /// instead (`viewportSeconds` stays width-based).
    static func usesCompactRows(_ width: CGFloat) -> Bool {
        #if os(iOS)
        isCompact(width) || UIDevice.current.userInterfaceIdiom == .phone
        #else
        isCompact(width)
        #endif
    }

    static func stationWidth(for width: CGFloat) -> CGFloat {
        usesCompactRows(width) ? compactStationWidth : stationColumnWidth
    }

    static func rowHeight(for width: CGFloat, scaledHeight: CGFloat) -> CGFloat {
        usesCompactRows(width) ? scaledHeight * compactRowHeight / rowHeight : scaledHeight
    }

    #if os(tvOS)
    static func guideSectionLabelHeight(fontSize: CGFloat) -> CGFloat {
        max(sectionLabelHeight, ceil(UIFont.systemFont(ofSize: fontSize, weight: .medium).lineHeight))
    }
    #endif

    static func timelineWidth(for width: CGFloat) -> CGFloat {
        max(1, width - stationWidth(for: width) - columnGap)
    }

    /// How much programme time the visible timeline spans: two half-hour slots
    /// on a phone, four elsewhere.
    static func viewportSeconds(for width: CGFloat) -> TimeInterval {
        isCompact(width) ? 3_600 : 7_200
    }

    /// The scrollable guide starts with six hours whatever the viewport, and
    /// grows by the same step as the viewer nears its end.
    static let timelineSpanSeconds: TimeInterval = 21_600
    /// A week, matching how far ahead the guide cache keeps listings.
    static let maximumTimelineSpanSeconds: TimeInterval = 7 * 86_400

    /// Horizontal distance for a stretch of programme time.
    static func timelineX(_ seconds: TimeInterval, for width: CGFloat) -> CGFloat {
        timelineWidth(for: width) * seconds / viewportSeconds(for: width)
    }

    static func timelineContentWidth(
        for width: CGFloat, span: TimeInterval = timelineSpanSeconds
    ) -> CGFloat {
        timelineX(span, for: width)
    }

    static func maximumTimelineOffset(
        for width: CGFloat, span: TimeInterval = timelineSpanSeconds
    ) -> CGFloat {
        max(0, timelineContentWidth(for: width, span: span) - timelineWidth(for: width))
    }

    static func hoursCoveringTimelineOffset(_ offset: CGFloat, for width: CGFloat) -> Int {
        let initialHours = Int(timelineSpanSeconds / 3_600)
        guard width > 0, offset.isFinite else { return initialHours }
        let visibleEnd = Double(max(0, offset) / timelineWidth(for: width)) * viewportSeconds(for: width)
            + viewportSeconds(for: width)
        let cappedEnd = min(maximumTimelineSpanSeconds, visibleEnd)
        guard cappedEnd.isFinite else { return Int(maximumTimelineSpanSeconds / 3_600) }
        return max(initialHours, Int(ceil(cappedEnd / timelineSpanSeconds)) * initialHours)
    }

    static func programHeight(in rowHeight: CGFloat) -> CGFloat {
        max(1, rowHeight - programInset * 2)
    }
}

extension LiveTVGuideSection {
    var title: LocalizedStringResource {
        switch self {
        case .recent: "Recently watched"
        case .favorites: "Favorites"
        case .channels: "Channels"
        }
    }
}

struct PrototypeScrollFade: Equatable {
    let leading: CGFloat
    let trailing: CGFloat

    init(before: CGFloat = 0, after: CGFloat = 0, distance: CGFloat = PrototypeLayout.verticalFade) {
        leading = min(1, max(0, before) / max(1, distance))
        trailing = min(1, max(0, after) / max(1, distance))
    }
}

extension LiveTVPrototypeSource {
    var title: Text {
        switch self {
        case .iptv: Text(verbatim: "IPTV")
        case .jellyfin: Text(verbatim: "Jellyfin")
        case .plex: Text(verbatim: "Plex")
        case .emby: Text(verbatim: "Emby")
        case .plozz: Text("Plozz channels")
        }
    }
}

extension LiveTVPrototypeScenario {
    var title: LocalizedStringResource {
        switch self {
        case .noGuide: "No guide"
        case .mixedGuide: "Partial guide"
        case .fullGuide: "Full guide"
        case .staleGuide: "Stale guide"
        case .failedGuide: "Guide unavailable"
        }
    }
}

extension LiveTVPrototypeSort {
    var title: LocalizedStringResource {
        switch self {
        case .channelNumber: "Channel number"
        case .name: "Name"
        }
    }
}

struct PrototypeStationMark: View {
    let channel: LiveTVPrototypeChannel
    var size: CGFloat = PrototypeLayout.stationSize
    var plateSize: CGSize? = nil
    var cornerRadius: CGFloat = PrototypeLayout.logoRadius
    var contentInset: CGFloat? = nil
    var horizontalContentInset: CGFloat? = nil
    var usesControlBackground = false

    private var dimensions: CGSize {
        plateSize ?? CGSize(width: size * 1.75, height: size)
    }

    private var artworkInset: CGFloat {
        contentInset ?? (plateSize == nil ? 6 : PrototypeLayout.stationArtworkInset)
    }

    var body: some View {
        ChannelLogoArtwork(
            name: channel.name, logoURL: channel.logoURL, size: dimensions,
            cornerRadius: cornerRadius, artworkInset: artworkInset,
            horizontalArtworkInset: horizontalContentInset,
            plozzChannelID: channel.source == .plozz ? channel.id : nil,
            plozzChannelMood: channel.plozzChannelMood,
            usesControlBackground: usesControlBackground
        )
    }
}

struct PrototypeFocusOutline: View {
    let cornerRadius: CGFloat
    var color: Color = .white
    var lineWidth: CGFloat = 3.5

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        // A dark inner keyline keeps the white focus edge visible on pale logos.
        shape.strokeBorder(.black.opacity(0.9), lineWidth: lineWidth * 2)
            .overlay { shape.strokeBorder(color, lineWidth: lineWidth) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct PrototypeButtonStyle: ButtonStyle {
    var selected = false
    var padded = true
    var surface: PrototypeButtonSurface = .standard
    var focusChanged: ((Bool) -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        PrototypeButtonBody(
            configuration: configuration, selected: selected, padded: padded,
            surface: surface, focusChanged: focusChanged
        )
    }
}

struct PrototypeGuideButtonStyle: PrimitiveButtonStyle {
    var selected = false
    var surface: PrototypeButtonSurface = .guide
    var focusChanged: ((Bool) -> Void)?
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        #if os(tvOS)
        if focusStyle.usesSystemEffect {
            PrototypeNativeGuideButton(
                configuration: configuration, surface: surface, focusChanged: focusChanged
            )
        } else {
            fallback(configuration)
        }
        #else
        fallback(configuration)
        #endif
    }

    private func fallback(_ configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label
        }
        .buttonStyle(PrototypeButtonStyle(
            selected: selected, padded: false, surface: surface, focusChanged: focusChanged
        ))
        .focusEffectDisabled()
    }
}

#if os(tvOS)
private struct PrototypeNativeGuideButton: View {
    let configuration: PrimitiveButtonStyleConfiguration
    let surface: PrototypeButtonSurface
    let focusChanged: ((Bool) -> Void)?
    var body: some View {
        Button(role: configuration.role, action: configuration.trigger) {
            PrototypeNativeGuideLabel(content: configuration.label, surface: surface, focusChanged: focusChanged)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }
}

struct PrototypeNativeGuideLabel<Content: View>: View {
    let content: Content
    let surface: PrototypeButtonSurface
    let focusChanged: ((Bool) -> Void)?
    @Environment(\.isFocused) private var focused
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        content
            .foregroundStyle(focused ? palette.onAccent : palette.primaryText)
            .background {
                if focused {
                    palette.accent
                } else if surface == .program {
                    palette.fillSubtle.opacity(reduceTransparency || contrast == .increased ? 1 : 0.45)
                }
            }
            .transaction {
                $0.animation = nil
                $0.disablesAnimations = true
            }
            // Observe the native label, without introducing another focus binding.
            .onChange(of: focused, initial: true) { _, value in focusChanged?(value) }
    }
}
#endif

struct PrototypeGuideStationStyle: ViewModifier {
    let focusChanged: ((Bool) -> Void)?
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(tvOS)
        if focusStyle.usesSystemEffect {
            content.buttonStyle(.plain).focusEffectDisabled()
        } else {
            content.buttonStyle(PrototypeGuideButtonStyle(surface: .station, focusChanged: focusChanged))
        }
        #else
        content.buttonStyle(PrototypeGuideButtonStyle(surface: .station, focusChanged: focusChanged))
        #endif
    }
}

enum PrototypeButtonSurface: Equatable {
    case standard, guide, station, program, control, category
}

private struct PrototypeButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let selected: Bool
    let padded: Bool
    let surface: PrototypeButtonSurface
    let focusChanged: ((Bool) -> Void)?
    @Environment(\.isFocused) private var focused
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var solidFocus: Bool {
        focused && surface != .station
            && ((surface != .guide && surface != .program) || reduceTransparency || contrast == .increased)
    }

    private var cornerRadius: CGFloat {
        switch surface {
        case .standard: PrototypeLayout.radius
        case .guide, .station: PrototypeLayout.rowRadius
        case .program: PrototypeLayout.programRadius
        case .control, .category: PrototypeLayout.controlRadius
        }
    }

    private var fill: Color {
        if solidFocus { return palette.accent }
        if focused || selected { return palette.fill }
        switch surface {
        case .standard: return palette.cardSurface
        case .guide, .station: return .clear
        case .program:
            return palette.fillSubtle.opacity(reduceTransparency || contrast == .increased ? 1 : 0.45)
        case .control, .category: return .clear
        }
    }

    /// A tapped guide cell wears the focus outline, since touch has no focus
    /// of its own to show which programme the info bar is describing.
    private var showsTouchSelection: Bool {
        #if os(iOS)
        selected && (surface == .program || surface == .guide)
        #else
        false
        #endif
    }

    var body: some View {
        configuration.label
            .foregroundStyle(solidFocus ? palette.onAccent : palette.primaryText)
            .padding(padded ? PrototypeLayout.gap : 0)
            .background {
                if surface == .category {
                    Capsule(style: .continuous).fill(fill)
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(fill)
                }
            }
            .overlay {
                if (focused || showsTouchSelection) && !solidFocus {
                    PrototypeFocusOutline(
                        cornerRadius: cornerRadius,
                        color: surface == .station ? .white : palette.primaryText,
                        lineWidth: contrast == .increased ? 4 : 3.5
                    )
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(selected && !focused ? palette.accent.opacity(0.35) : .clear, lineWidth: 1)
                }
            }
            .opacity(configuration.isPressed ? 0.75 : 1)
            // Directional entry gates remove candidates without dimming the rail.
            .transaction { $0.animation = nil }
            .onChange(of: focused, initial: true) { _, value in
                #if os(iOS)
                // Touch has no focus to lose: a tapped selection stands until
                // another tap replaces it, even as its row scrolls away and back.
                if value { focusChanged?(value) }
                #else
                focusChanged?(value)
                #endif
            }
    }
}

#if os(tvOS)
struct LiveTVGuidePanel: UIViewRepresentable {
    static let radius = PrototypeLayout.rowRadius + PrototypeLayout.sectionGap
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzReducePanelGlass) private var reduceGlass
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.themePalette) private var palette

    func makeUIView(context: Context) -> UIView {
        let panel = UIView()
        panel.accessibilityIdentifier = "live-tv-guide-panel"
        panel.isUserInteractionEnabled = false
        panel.layer.cornerCurve = .continuous
        panel.layer.cornerRadius = Self.radius
        return panel
    }

    func updateUIView(_ panel: UIView, context: Context) {
        let opaque = reduceTransparency || contrast == .increased
        panel.backgroundColor = opaque ? UIColor(palette.cardOpaqueSurface) : UIColor.black.withAlphaComponent(0.18)
        if #available(tvOS 26, *), !opaque, !reduceGlass {
            guard panel.subviews.isEmpty else { return }
            let effect = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
            effect.accessibilityIdentifier = "live-tv-guide-glass"
            effect.cornerConfiguration = .uniformCorners(radius: .fixed(Self.radius))
            effect.frame = panel.bounds
            effect.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            panel.addSubview(effect)
        } else {
            panel.subviews.first?.removeFromSuperview()
        }
    }
}
#endif

struct PrototypeGuideSurface: View {
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled

    var body: some View {
        Group {
            if reduceTransparency || contrast == .increased {
                Color.clear.plozzSurface(.raised, cornerRadius: 0)
                    .clipShape(PrototypeLayout.guideShape)
            } else if gradientEnabled {
                Color.clear
            } else {
                PrototypeLayout.guideShape
                    .fill(LinearGradient(
                        stops: [
                            .init(color: palette.backgroundBase.opacity(PrototypeLayout.minimumGuideOpacity), location: 0),
                            .init(color: palette.backgroundBase.opacity(0.12), location: 0.2),
                            .init(color: palette.backgroundBase.opacity(0.4), location: 0.55),
                            .init(color: palette.backgroundBase.opacity(0.75), location: 1)
                        ],
                        startPoint: .top, endPoint: .bottom
                    ))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One glass underlay, not a glass layer per programme or a focus-dependent style.
struct PrototypeControlSurface: View {
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzReducePanelGlass) private var reduceGlass

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrototypeLayout.controlGroupRadius, style: .continuous)
        Group {
            if reduceTransparency {
                Color.clear.plozzSurface(.raised, cornerRadius: PrototypeLayout.controlGroupRadius)
            } else if reduceGlass {
                Color.clear.plozzFrostedBackground(shape).plozzFrostedBorder(shape)
            } else {
                Color.clear.plozzGlassPanel(cornerRadius: PrototypeLayout.controlGroupRadius)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum PrototypeSheet: Identifiable {
    case filters, sources, guideTime, addSource, addPlaylist, serverSetup, multiviewFavorites, organization
    case program(LiveTVPrototypeProgram)
    case diagnostics(PlaybackDiagnosticReport)

    var id: String {
        switch self {
        case .filters: "filters"
        case .organization: "organization"
        case .sources: "sources"
        case .addSource: "add-source"
        case .addPlaylist: "add-playlist"
        case .serverSetup: "server-setup"
        case .guideTime: "guide-time"
        case .multiviewFavorites: "multiview-favorites"
        case .program(let program): program.id
        case .diagnostics: "diagnostics"
        }
    }
}
