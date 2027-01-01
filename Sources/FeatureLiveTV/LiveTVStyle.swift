#if os(tvOS)
import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

enum LiveTVLayout {
    static let sidebarAnimation = Animation.easeInOut(duration: 0.28)
    static let gap = PlozzTheme.Spacing.medium
    static let smallGap = PlozzTheme.Spacing.xSmall
    static let guideVisibleRows = 9
    static var guideLead: CGFloat { min(smallGap, rowGap) }
    static let radius = PlozzTheme.Metrics.cornerRadius
    static let sectionGap = PlozzTheme.Spacing.large
    static var cellGap: CGFloat { LiveTVGlassLayout.active.cellGap }
    static var rowGap: CGFloat { LiveTVGlassLayout.active.rowGap }
    static var columnGap: CGFloat { LiveTVGlassLayout.active.cellGap }
    static let rowInset = PlozzTheme.Spacing.medium
    static let logoRadius = PlozzTheme.Metrics.Radius.content
    static var rowRadius: CGFloat {
        LiveTVGlassLayout.active.cellRadius
    }
    static let programInset: CGFloat = 0
    static let minimumCellWidth: CGFloat = 64
    static var programRadius: CGFloat { rowRadius - programInset }
    static let horizontalFade = PrototypeGuideEdgeFade.rampWidth
    static let timelineShiftAnimation = Animation.timingCurve(0, 0, 0.58, 1, duration: 0.1)
    static let verticalFade = PlozzTheme.Spacing.xLarge
    static let minimumGuideOpacity = 0.05
    static let guideInset = PlozzTheme.Metrics.Radius.inset
    static let stationArtworkInset = guideInset + 8
    static let guideTrailingInset = guideInset
    static var guideRadius: CGFloat { rowRadius + guideInset }
    static let controlRadius = PlozzTheme.Metrics.Radius.control
    static let controlInset = PlozzTheme.Spacing.xSmall
    static let controlGroupRadius = controlRadius + controlInset
    static let inset = PlozzTheme.Spacing.xLarge
    static let stationSize: CGFloat = 96
    static let controlHeight: CGFloat = 56
    static var guideFontSize: CGFloat { LiveTVGlassLayout.active.cellFontSize }
    static let sectionFontSize: CGFloat = 22
    static let rowTextVerticalInset: CGFloat = 20
    static var rowHeight: CGFloat { LiveTVGlassLayout.active.rowHeight }
    static var stationColumnWidth: CGFloat { LiveTVGlassLayout.active.plateWidth }
    static var plateLeadingInset: CGFloat { LiveTVGlassLayout.active.plateLeadingInset }
    static var plateLogoTrailingInset: CGFloat { LiveTVGlassLayout.active.plateLogoTrailingInset }
    static let cellInset: CGFloat = 24
    static var rulerFontSize: CGFloat { LiveTVGlassLayout.active.rulerFontSize }
    static let rulerLabelInset: CGFloat = 6
    static let guideStationArtworkInset: CGFloat = 4
    static let guideStationHorizontalArtworkInset: CGFloat? = 20
    static var guideShape: UnevenRoundedRectangle {
        let bottom: CGFloat = 0
        let trailing: CGFloat = 0
        return UnevenRoundedRectangle(
            topLeadingRadius: guideRadius, bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom, topTrailingRadius: trailing
        )
    }

    static let compactWidth: CGFloat = 650

    static let sectionLabelHeight: CGFloat = 44
    static let sectionLabelGap: CGFloat = rowGap
    static let toolbarGuideGap: CGFloat = sectionGap
    static var rulerHeight: CGFloat { LiveTVGlassLayout.active.rulerHeight }
    static var rulerGap: CGFloat { LiveTVGlassLayout.active.rulerRowGap - guideLead }
    static let compactStationWidth: CGFloat = 88
    static let compactRowHeight: CGFloat = 57

    static func isCompact(_ width: CGFloat) -> Bool { width < compactWidth }

    static func usesCompactRows(_ width: CGFloat) -> Bool {
        isCompact(width)
    }

    static func stationWidth(for width: CGFloat) -> CGFloat {
        usesCompactRows(width) ? compactStationWidth : stationColumnWidth
    }

    static func baseRowHeight(for width: CGFloat) -> CGFloat {
        usesCompactRows(width) ? compactRowHeight : rowHeight
    }

    static func rowHeight(for width: CGFloat, scaledHeight: CGFloat) -> CGFloat {
        scaledHeight * baseRowHeight(for: width) / rowHeight
    }


    static func pixelAligned(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        scale > 0 && value.isFinite ? (value * scale).rounded() / scale : value
    }

    static func guideSectionLabelHeight(fontSize: CGFloat) -> CGFloat {
        max(sectionLabelHeight, ceil(UIFont.systemFont(ofSize: fontSize, weight: .medium).lineHeight))
    }

    static func timelineWidth(for width: CGFloat) -> CGFloat {
        max(1, width - stationWidth(for: width) - columnGap)
    }

    static func viewportSeconds(for width: CGFloat) -> TimeInterval {
        if isCompact(width) { return 3_600 }
        return LiveTVGlassLayout.active.windowSeconds
    }

    static let timelineSpanSeconds: TimeInterval = 21_600
    static let maximumTimelineSpanSeconds: TimeInterval = 7 * 86_400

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
        case .airing: "Airing"
        }
    }
}

struct LiveTVScrollFade: Equatable {
    let leading: CGFloat
    let trailing: CGFloat

    init(before: CGFloat = 0, after: CGFloat = 0, distance: CGFloat = LiveTVLayout.verticalFade) {
        leading = min(1, max(0, before) / max(1, distance))
        trailing = min(1, max(0, after) / max(1, distance))
    }
}

extension LiveTVSource {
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

extension LiveTVScenario {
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

extension LiveTVSort {
    var title: LocalizedStringResource {
        switch self {
        case .channelNumber: "Channel number"
        case .name: "Name"
        }
    }
}

struct LiveTVStationMark: View {
    let channel: LiveTVChannel
    @Environment(LiveTVModel.self) private var logoModel: LiveTVModel?
    var size: CGFloat = LiveTVLayout.stationSize
    var plateSize: CGSize? = nil
    var cornerRadius: CGFloat = LiveTVLayout.logoRadius
    var contentInset: CGFloat? = nil
    var horizontalContentInset: CGFloat? = nil
    var usesControlBackground = false
    var usesBareLogo = false
    var qualityBadge: String?
    var usesSyncedMarks = false
    @Environment(\.liveTVGuideStationMarks) private var stationMarks

    private var dimensions: CGSize {
        plateSize ?? CGSize(width: size * 1.75, height: size)
    }

    private var artworkInset: CGFloat {
        contentInset ?? (plateSize == nil ? 6 : LiveTVLayout.stationArtworkInset)
    }

    var body: some View {
        let synced = usesSyncedMarks ? stationMarks.read(channel) : .unsynced
        if synced != .unsynced {
            syncedMark(synced)
        } else {
            modelMark
        }
    }

    @ViewBuilder
    private func syncedMark(_ read: LiveTVGuideStationMarkRead) -> some View {
        switch read {
        case .glyph(let symbol):
            PrototypeSportsGlyph(symbol: symbol, size: dimensions, cornerRadius: cornerRadius, bare: usesBareLogo)
        case .logo(let identity, let regionLabel):
            ChannelLogoArtwork(
                name: channel.name, logoURL: identity.url, size: dimensions,
                cornerRadius: cornerRadius, artworkInset: artworkInset,
                style: usesBareLogo ? .bare(qualityBadge: qualityBadge) : .plate,
                logoNeedsDarkBackground: identity.providerRequestsDarkBackground,
                regionLabel: usesBareLogo && qualityBadge == nil ? regionLabel : nil,
                preparedArtworkCache: stationMarks.cache
            )
        case .name, .unsynced:
            Text(verbatim: channel.name)
                .font(PlozzTypography.font(size: max(10, dimensions.height * 0.23), weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 6)
                .frame(width: dimensions.width, height: dimensions.height)
        }
    }

    @ViewBuilder
    private var modelMark: some View {
        switch logoModel?.sportsComposition(for: channel) {
        case .twoCrests?, .oneCrest?:
            artwork
        case .broadcaster(_, let glyph)?:
            artwork.overlay(alignment: .bottomTrailing) {
                if let glyph { PrototypeSportsGlyphChip(symbol: glyph.symbolName, plateHeight: dimensions.height) }
            }
        case .leagueBadge?, .glyph?:
            if let symbol = logoModel?.sportsGlyphSymbol(for: channel) {
                PrototypeSportsGlyph(symbol: symbol, size: dimensions, cornerRadius: cornerRadius, bare: usesBareLogo)
            } else {
                artwork
            }
        case .text?, nil:
            artwork
        }
    }

    private var artwork: some View {
        ChannelLogoArtwork(
            name: channel.name,
            logoURL: logoModel.map { $0.effectiveLogoURL(for: channel) } ?? channel.displayedLogoURL, size: dimensions,
            cornerRadius: cornerRadius, artworkInset: artworkInset,
            horizontalArtworkInset: horizontalContentInset,
            plozzChannelID: channel.source == .plozz ? channel.id : nil,
            plozzChannelMood: channel.plozzChannelMood,
            usesControlBackground: usesControlBackground,
            style: usesBareLogo ? .bare(qualityBadge: qualityBadge) : .plate,
            logoNeedsDarkBackground: channel.logoNeedsDarkBackground,
            placeholderScreeningKey: logoModel?.placeholderScreeningKey(for: channel),
            regionLabel: usesBareLogo && qualityBadge == nil ? logoModel?.regionLabel(for: channel) : nil
        )
    }
}

struct PrototypeSportsGlyph: View {
    let symbol: String
    let size: CGSize
    let cornerRadius: CGFloat
    let bare: Bool

    var body: some View {
        Image(systemName: symbol)
            .resizable()
            .scaledToFit()
            .foregroundStyle(.white)
            .padding(min(size.width, size.height) * 0.18)
            .frame(width: size.width, height: size.height)
            .background {
                if !bare {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.white.opacity(0.12))
                }
            }
            .accessibilityHidden(true)
    }
}

struct PrototypeSportsGlyphChip: View {
    let symbol: String
    let plateHeight: CGFloat

    var body: some View {
        Image(systemName: symbol)
            .resizable()
            .scaledToFit()
            .foregroundStyle(.white)
            .padding(plateHeight * 0.06)
            .frame(width: plateHeight * 0.36, height: plateHeight * 0.36)
            .background(Circle().fill(.black.opacity(0.55)))
            .accessibilityHidden(true)
    }
}

struct LiveTVFocusOutline: View {
    let cornerRadius: CGFloat
    var color: Color = .white
    var lineWidth: CGFloat = 3.5

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.strokeBorder(.black.opacity(0.9), lineWidth: lineWidth * 2)
            .overlay { shape.strokeBorder(color, lineWidth: lineWidth) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct LiveTVButtonStyle: ButtonStyle {
    var selected = false
    var padded = true
    var surface: LiveTVButtonSurface = .standard
    var focusChanged: ((Bool) -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        LiveTVButtonBody(
            configuration: configuration, selected: selected, padded: padded,
            surface: surface, focusChanged: focusChanged
        )
    }
}

struct LiveTVGuideButtonStyle: PrimitiveButtonStyle {
    var selected = false
    var surface: LiveTVButtonSurface = .guide
    var focusChanged: ((Bool) -> Void)?
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if focusStyle.usesSystemEffect {
            LiveTVNativeGuideButton(
                configuration: configuration, surface: surface, focusChanged: focusChanged
            )
        } else {
            fallback(configuration)
        }
    }

    private func fallback(_ configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label
        }
        .buttonStyle(LiveTVButtonStyle(
            selected: selected, padded: false, surface: surface, focusChanged: focusChanged
        ))
        .focusEffectDisabled()
    }
}

private struct LiveTVNativeGuideButton: View {
    let configuration: PrimitiveButtonStyleConfiguration
    let surface: LiveTVButtonSurface
    let focusChanged: ((Bool) -> Void)?
    var body: some View {
        Button(role: configuration.role, action: configuration.trigger) {
            LiveTVNativeGuideLabel(content: configuration.label, surface: surface, focusChanged: focusChanged)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }
}

struct LiveTVNativeGuideLabel<Content: View>: View {
    let content: Content
    let surface: LiveTVButtonSurface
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
            .onChange(of: focused, initial: true) { _, value in focusChanged?(value) }
    }
}

struct LiveTVGuideStationStyle: ViewModifier {
    let focusChanged: ((Bool) -> Void)?
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    @ViewBuilder
    func body(content: Content) -> some View {
        if focusStyle.usesSystemEffect {
            content.buttonStyle(.plain).focusEffectDisabled()
        } else {
            content.buttonStyle(LiveTVGuideButtonStyle(surface: .station, focusChanged: focusChanged))
        }
    }
}

enum LiveTVButtonSurface: Equatable {
    case standard, guide, station, program, control, category
}

private struct LiveTVButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let selected: Bool
    let padded: Bool
    let surface: LiveTVButtonSurface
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
        case .standard: LiveTVLayout.radius
        case .guide, .station: LiveTVLayout.rowRadius
        case .program: LiveTVLayout.programRadius
        case .control, .category: LiveTVLayout.controlRadius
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

    private var showsTouchSelection: Bool {
        false
    }

    var body: some View {
        configuration.label
            .foregroundStyle(solidFocus ? palette.onAccent : palette.primaryText)
            .padding(padded ? LiveTVLayout.gap : 0)
            .background {
                if surface == .category {
                    Capsule(style: .continuous).fill(fill)
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(fill)
                }
            }
            .overlay {
                if (focused || showsTouchSelection) && !solidFocus {
                    LiveTVFocusOutline(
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
            .transaction { $0.animation = nil }
            .onChange(of: focused, initial: true) { _, value in
                focusChanged?(value)
            }
    }
}

struct LiveTVGuidePanel: UIViewRepresentable {
    static let radius = LiveTVLayout.rowRadius + LiveTVLayout.sectionGap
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

struct LiveTVGuideSurface: View {
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled

    private static var isFlat: Bool {
        true
    }

    var body: some View {
        Group {
            if reduceTransparency || contrast == .increased {
                Color.clear.plozzSurface(.raised, cornerRadius: 0)
                    .clipShape(LiveTVLayout.guideShape)
            } else if gradientEnabled || Self.isFlat {
                Color.clear
            } else {
                LiveTVLayout.guideShape
                    .fill(LinearGradient(
                        stops: [
                            .init(color: palette.backgroundBase.opacity(LiveTVLayout.minimumGuideOpacity), location: 0),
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

struct LiveTVControlSurface: View {
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzReducePanelGlass) private var reduceGlass

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LiveTVLayout.controlGroupRadius, style: .continuous)
        Group {
            if reduceTransparency {
                Color.clear.plozzSurface(.raised, cornerRadius: LiveTVLayout.controlGroupRadius)
            } else if reduceGlass {
                Color.clear.plozzFrostedBackground(shape).plozzFrostedBorder(shape)
            } else {
                Color.clear.plozzGlassPanel(cornerRadius: LiveTVLayout.controlGroupRadius)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct RenameChannelKey: EnvironmentKey {
    static let defaultValue: ((LiveTVChannel) -> Void)? = nil
}

extension EnvironmentValues {
    var renameGuideChannel: ((LiveTVChannel) -> Void)? {
        get { self[RenameChannelKey.self] }
        set { self[RenameChannelKey.self] = newValue }
    }
}

private struct ChangeChannelLogoKey: EnvironmentKey {
    static let defaultValue: ((LiveTVChannel) -> Void)? = nil
}

extension EnvironmentValues {
    var changeChannelLogo: ((LiveTVChannel) -> Void)? {
        get { self[ChangeChannelLogoKey.self] }
        set { self[ChangeChannelLogoKey.self] = newValue }
    }
}

enum LiveTVSheet: Identifiable {
    case filters, sources, guideTime, addSource, addPlaylist, serverSetup, multiviewFavorites, organization
    case program(LiveTVProgram)
    case diagnostics(PlaybackDiagnosticReport)
    case renameChannel(String)
    case changeLogo(LiveTVChannel)
    case smartGuides
    case smartGuideEditor(String?)
    case myChannelsLineup
    case channelInfo(String)
    case reminderSetup(LiveTVProgram)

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
        case .renameChannel(let id): "rename-channel-\(id)"
        case .changeLogo(let channel): "change-logo-\(channel.id)"
        case .smartGuides: "smart-guides"
        case .smartGuideEditor(let id): "smart-guide-editor-\(id ?? "new")"
        case .myChannelsLineup: "my-channels-lineup"
        case .channelInfo(let id): "channel-info-\(id)"
        case .reminderSetup(let program): "reminder-setup-\(program.id)"
        }
    }
}


extension EnvironmentValues {
    @Entry var showGuideChannelDetails: ((LiveTVChannel) -> Void)?
    @Entry var addGuideChannelToMultiview: (() -> Void)?
    @Entry var liveTVGuideDensity: LiveTVGuideDensity = .dense
    @Entry var liveTVRulerShowsLeadingTime = false
    @Entry var liveTVGuideHeadingTitle: String?
    @Entry var liveTVGuideMotion: LiveTVGuideMotionGate?
}

extension LiveTVGuideDensity {
    static let denseFontScale: CGFloat = 0.86

    func cellFontSize(_ base: CGFloat) -> CGFloat { self == .dense ? (base * Self.denseFontScale).rounded() : base }

    var titleLines: Int { self == .dense ? 2 : 1 }
}
#endif
