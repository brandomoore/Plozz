#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit

struct PrototypeGlassHeroInputs {
    var headingTitle: String
    var isFiltered = false
    var isHeadingOpen: Bool
    var openHeading: () -> Void
    var openSearch: (() -> Void)? = nil
    var reportSmartGuideFrame: ((CGRect) -> Void)? = nil
    var focusScope: Namespace.ID?
    var prefersFocus = false
    var navigation: PrototypeGuideMenuRowNavigation?
    var isPlaying: Bool
    var now: Date
    var isFavorite: Bool
    var toggleFavorite: () -> Void
    var multiview: (() -> Void)?
    var info: () -> Void
    var hasReminder = false
    var glassBacking = false
    var hidesDetails = false
    var awaitsListings = false
    var showsSmartGuide = true
    var showsDescription = true
}

struct PrototypeGlassHero: View {
    let channel: LiveTVChannel?
    let program: LiveTVProgram?
    let layout: LiveTVPreviewLayout
    let inputs: PrototypeGlassHeroInputs
    let watch: () -> Void
    var watchTitle: LocalizedStringResource?
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @Environment(\.liveTVGlassLayout) private var glass

    static let columnWidth: CGFloat = 680
    static let buttonHeight: CGFloat = 60
    static let buttonFontSize: CGFloat = 27
    static let buttonSecondaryOpacity = 0.62
    static func bottomInset(_ glass: LiveTVGlassLayout) -> CGFloat { glass.guideTop - glass.heroBlockBottom - LiveTVLayout.sectionGap }

    struct Shade: Equatable {
        var vertical: CGFloat, horizontal: CGFloat, cornerRadius: CGFloat, blur: CGFloat
        static let opacity = 0.5
    }
    static func shade(_ glass: LiveTVGlassLayout) -> Shade {
        Shade(vertical: glass.ui(70), horizontal: glass.ui(90), cornerRadius: glass.ui(120), blur: glass.ui(46))
    }
    static func headingDropPoints(_ glass: LiveTVGlassLayout) -> CGFloat {
        PrototypeGlassHeading.centerY(glass) + glass.ui(PrototypeGlassHeading.height) / 2 - glass.heroBlockBottom
    }
    static func headingLeadingInset(_ layout: LiveTVPreviewLayout, glass: LiveTVGlassLayout, onSheet: Bool) -> CGFloat {
        guard onSheet else { return layout.glassHeadingLeadingInset }
        let screenX = glass.leadingInset - PrototypePlayingGlass.sheetPadding * glass.pixelScale
        return screenX - (layout.contentFrame.minX - layout.bounds.minX)
    }

    static func columnLeadingInset(_ layout: LiveTVPreviewLayout, glass: LiveTVGlassLayout) -> CGFloat {
        headingLeadingInset(layout, glass: glass, onSheet: false) + glass.ui(PrototypeGlassHeading.horizontalPadding)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            PrototypeGlassSmartGuideCaption(title: inputs.headingTitle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Self.columnLeadingInset(layout, glass: glass))
                .offset(y: Self.headingDropPoints(glass))
            column
                .frame(width: glass.ui(Self.columnWidth), alignment: .leading)
                .background { if inputs.glassBacking { backing } }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Self.columnLeadingInset(layout, glass: glass))
        }
        .padding(.bottom, Self.bottomInset(glass))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    static var watchIsSolidAtRest: Bool {
        false
    }

    static let mobileBottomGap: CGFloat = 14

    static func buttonSide(_ glass: LiveTVGlassLayout) -> CGFloat {
        glass.ui(buttonHeight)
    }

    static func mobileBlockHeight(_ glass: LiveTVGlassLayout, showsDetails: Bool = true, showsDescription: Bool) -> CGFloat {
        guard showsDetails else { return (buttonSide(glass) + mobileBottomGap).rounded(.up) }
        let line: (CGFloat) -> CGFloat = { glass.ui($0) * 1.22 }
        let title = line(52)
        let meta = glass.ui(6) + max(line(25), glass.ui(30))
        let description = showsDescription ? glass.ui(12) + 2 * line(25) + glass.ui(25) * 0.3 : 0
        return (title + meta + description + glass.ui(26) + buttonSide(glass) + mobileBottomGap).rounded(.up)
    }

    private var backing: some View {
        let shade = Self.shade(glass)
        return RoundedRectangle(cornerRadius: shade.cornerRadius, style: .continuous)
            .fill(Color.black.opacity(Shade.opacity))
            .padding(.vertical, -shade.vertical)
            .padding(.horizontal, -shade.horizontal)
            .blur(radius: shade.blur)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: 0) {
            details
            buttons
                .padding(.top, inputs.hidesDetails ? 0 : glass.ui(26))
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.45), radius: glass.ui(10), y: 1)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var details: some View {
        if inputs.hidesDetails {
        } else if let program {
            Text(verbatim: program.title)
                .font(PlozzTypography.font(size: glass.ui(52), weight: .bold))
                .tracking(-0.022 * glass.ui(52))
                .lineLimit(1)
            metaLine(for: program)
            if inputs.showsDescription, let description = Self.description(of: program) {
                Text(verbatim: description)
                    .font(PlozzTypography.font(size: glass.ui(25), weight: .regular))
                    .lineSpacing(glass.ui(25) * 0.3)
                    .foregroundStyle(.white.opacity(PrototypePlayingGlass.heroDescriptionOpacity))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, glass.ui(12))
            }
        } else if let channel {
            Group {
                if inputs.awaitsListings && channel.eventSlot?.isIdle != true {
                    Text(verbatim: channel.name)
                } else {
                    Text(channel.eventSlot?.isIdle == true ? "No event" : "No guide information")
                }
            }
            .font(PlozzTypography.font(size: glass.ui(25), weight: .regular))
            .foregroundStyle(.white.opacity(0.88))
            .lineLimit(1)
        }
    }

    @ViewBuilder
    private func metaLine(for program: LiveTVProgram) -> some View {
        let words = Self.metaWords(for: program, now: inputs.now, ended: actions.showsEndedLabel, locale: locale, timeZone: timeZone)
        let labels = Self.programmeLabels(for: program, channel: channel)
        let hasReminder = inputs.hasReminder && program.start > inputs.now
        if words != nil || labels.category != nil || !labels.badges.isEmpty || hasReminder {
            HStack(spacing: glass.ui(12)) {
                if let words {
                    Text(verbatim: words)
                        .font(PlozzTypography.font(size: glass.ui(25), weight: .regular))
                        .foregroundStyle(.white.opacity(PrototypePlayingGlass.heroMetaOpacity))
                        .lineLimit(1)
                        .layoutPriority(-1)
                }
                if let category = labels.category {
                    Text(verbatim: category)
                        .font(PlozzTypography.font(size: glass.ui(25), weight: .regular))
                        .foregroundStyle(.white.opacity(PrototypePlayingGlass.heroMetaOpacity))
                        .lineLimit(1)
                }
                if !labels.badges.isEmpty {
                    LiveTVGlassTagRow(texts: labels.badges, languages: labels.languages, size: .hero, glass: glass)
                }
                if hasReminder {
                    Image(systemName: "bell.fill")
                        .font(PlozzTypography.font(size: glass.ui(25), weight: .semibold))
                        .fixedSize()
                        .accessibilityLabel(Text("Reminder set"))
                        .accessibilityIdentifier("live-tv-hero-reminder")
                }
            }
            .padding(.top, glass.ui(6))
        }
    }

    static func metaWords(
        for program: LiveTVProgram, now: Date, ended: Bool, locale: Locale, timeZone: TimeZone = .current
    ) -> String? {
        if program.isContinuousLoop { return LiveTVProgram.loopTag }
        let isOnNow = program.start <= now && now < program.end
        var timeStyle = Date.FormatStyle.dateTime.hour().minute()
        timeStyle.locale = locale
        timeStyle.timeZone = timeZone
        let range = isOnNow && !ended ? "" :
            "\(program.start.formatted(timeStyle)) – \(program.end.formatted(timeStyle))"
        let parts = [ended ? LiveTVDisplayText.resolve("Ended", locale: locale) : "", range, program.subtitle].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func programmeLabels(
        for program: LiveTVProgram, channel: LiveTVChannel?
    ) -> (category: String?, badges: [String], languages: Set<String>) {
        let category = program.details?.categories.lazy
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        guard let channel else { return (category, [], []) }
        let tags = channel.tags.filter { if case .country = $0 { false } else { true } }
        return (category, IPTVChannelTag.displayTexts(for: tags, measured: channel.measuredResolution()),
                Set(tags.compactMap(\.language)))
    }

    static func description(of program: LiveTVProgram) -> String? {
        guard let text = program.details?.description?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    private var actions: LiveTVHeroActions {
        LiveTVHeroActions(program: program, isPlayingChannel: inputs.isPlaying, now: inputs.now)
    }

    private var menuItems: [LiveTVMenuRowItem] {
        LiveTVMenuRowNavigation.items(
            hasChannel: channel != nil,
            showsMultiview: actions.showsMultiview && inputs.multiview != nil,
            primary: actions.primary,
            watchIsEnabled: channel?.eventSlot?.isIdle != true,
            showsSearch: inputs.openSearch != nil)
    }

    private var smartGuideReservedWidth: CGFloat {
        PrototypeGlassSmartGuideButton.expandedWidth(title: inputs.headingTitle, glass: glass)
    }

    private var buttons: some View {
        PrototypeGuideMenuRowFocus(
            content: HStack(spacing: glass.ui(16)) {
                if channel != nil {
                    if actions.primary != .none {
                        watchButton(now: inputs.now).menuRowFocus(.watch, inputs.navigation)
                    }
                    if menuItems.contains(.multiview), let multiview = inputs.multiview {
                        PrototypeGlassIconButton(
                            symbol: "rectangle.split.2x2", label: "Add to Multiview", glass: glass, action: multiview)
                            .accessibilityIdentifier(LiveTVMenuRowItem.multiview.accessibilityIdentifier)
                            .menuRowFocus(.multiview, inputs.navigation)
                    }
                    PrototypeGlassIconButton(
                        symbol: inputs.isFavorite ? "star.fill" : "star",
                        label: inputs.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                        glass: glass, action: inputs.toggleFavorite)
                        .accessibilityIdentifier(LiveTVMenuRowItem.favourite.accessibilityIdentifier)
                        .menuRowFocus(.favourite, inputs.navigation)
                    PrototypeGlassIconButton(
                        symbol: "info.circle", label: "Channel Details", glass: glass, action: inputs.info)
                        .accessibilityIdentifier(LiveTVMenuRowItem.info.accessibilityIdentifier)
                        .menuRowFocus(.info, inputs.navigation)
                }
                if let openSearch = inputs.openSearch {
                    PrototypeGlassIconButton(symbol: "magnifyingglass", label: "Search", glass: glass, action: openSearch)
                        .accessibilityIdentifier(LiveTVMenuRowItem.search.accessibilityIdentifier)
                        .menuRowFocus(.search, inputs.navigation)
                }
                if inputs.showsSmartGuide {
                    PrototypeGlassSmartGuideButton(
                        title: inputs.headingTitle, isFiltered: inputs.isFiltered, glass: glass, action: inputs.openHeading)
                        .opacity(inputs.isHeadingOpen ? 0 : 1)
                        .frame(width: smartGuideReservedWidth, alignment: .leading)
                        .menuRowFocus(.smartGuide, inputs.navigation)
                }
            },
            navigation: inputs.navigation, items: menuItems)
        .modifier(PrototypeGlassHeadingFocusPreference(scope: inputs.focusScope, prefers: inputs.prefersFocus))
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: Self.buttonSide(glass))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { host in
            inputs.reportSmartGuideFrame?(CGRect(
                x: host.maxX - smartGuideReservedWidth, y: host.minY, width: smartGuideReservedWidth, height: host.height))
        }
    }

    private func watchButton(now: Date) -> some View {
        let title = watchTitle == nil ? LiveTVWatchTitle.resolve(primary: actions.primary) : nil
        let isOnNow = program.map { $0.start <= now && now < $0.end } ?? false
        let left = title?.showsTimeLeft == true && isOnNow && program?.isContinuousLoop != true ? program.flatMap {
            LiveTVGlassFormatting.leftShort(remaining: $0.end.timeIntervalSince(now))
        } : nil
        return Button(action: watch) {
            HStack(spacing: glass.ui(10)) {
                Image(systemName: watchTitle == nil ? "play.fill" : "rectangle.split.2x2")
                    .font(PlozzTypography.font(size: glass.ui(24), weight: .semibold))
                if let watchTitle {
                    Text(watchTitle)
                } else if let title {
                    Self.text(for: title)
                    if let left {
                        Text(left).opacity(Self.buttonSecondaryOpacity)
                    }
                }
            }
            .font(PlozzTypography.font(size: glass.ui(Self.buttonFontSize), weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, glass.ui(28))
            .frame(minWidth: Self.buttonSide(glass), minHeight: Self.buttonSide(glass))
        }
        .transaction(value: "\(watchTitle ?? "")|\(String(describing: title))|\(left ?? "")") { $0.animation = nil }
        .disabled(channel?.eventSlot?.isIdle == true)
        .buttonStyle(PrototypeGlassHeroButtonStyle(isPrimary: Self.watchIsSolidAtRest))
        .accessibilityLabel(watchTitle.map { Text($0) } ?? title.map { Self.text(for: $0) } ?? Text("Watch"))
        .accessibilityIdentifier(LiveTVMenuRowItem.watch.accessibilityIdentifier)
    }

    private static func text(for title: LiveTVWatchTitle) -> Text {
        switch title {
        case .watch: Text("Watch")
        case .resume: Text("Resume")
        case .watchLive: Text("Watch Live")
        }
    }
}

struct PrototypeGlassHeroButtonStyle: ButtonStyle {
    var isPrimary = false
    @Environment(\.isFocused) private var focused
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    private var isFocused: Bool { focused || isPrimary }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isFocused ? Color.black : Color.white)
            .background { PrototypeGlassPillBackground(isSolid: isFocused, reduceTransparency: reduceTransparency) }
            .scaleEffect(focused ? 1.07 : (configuration.isPressed ? 0.97 : 1))
            .animation(.easeOut(duration: 0.18), value: isFocused)
    }
}

private struct PrototypeGlassPillBackground: View {
    let isSolid: Bool
    let reduceTransparency: Bool

    @ViewBuilder var body: some View {
        if isSolid {
            Capsule().fill(Color.white)
        } else if reduceTransparency {
            Capsule().fill(Color.white.opacity(0.22))
        } else if #available(iOS 26.0, tvOS 26.0, *) {
            Capsule().fill(.clear).glassEffect(.regular, in: Capsule())
        } else {
            Capsule().fill(.ultraThinMaterial)
        }
    }
}

private struct PrototypeGlassIconButton: View {
    let symbol: String
    let label: LocalizedStringKey
    let glass: LiveTVGlassLayout
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(PlozzTypography.font(size: glass.ui(26), weight: .semibold))
                .frame(width: PrototypeGlassHero.buttonSide(glass), height: PrototypeGlassHero.buttonSide(glass))
        }
        .buttonStyle(PrototypeGlassHeroButtonStyle())
        .accessibilityLabel(Text(label))
    }
}

enum PrototypeGlassHeading {
    static let fontSize: CGFloat = 30
    static let countFontSize: CGFloat = 22
    static let countGap: CGFloat = 6
    static let height = PrototypeGlassHero.buttonHeight
    static let chevronGap: CGFloat = 8
    static let chevronSize: CGFloat = 20
    static let horizontalPadding: CGFloat = 22
    static func centerY(_ glass: LiveTVGlassLayout) -> CGFloat { glass.guideTop + glass.rulerHeight / 2 }

    static let captionFontSize: CGFloat = 21
    static func captionX(_ glass: LiveTVGlassLayout) -> CGFloat { glass.headingLeadingX + glass.ui(horizontalPadding) }
    private static func timelineX(_ glass: LiveTVGlassLayout) -> CGFloat { glass.leadingInset + glass.plateWidth + glass.cellGap }
    static func firstTimeX(_ glass: LiveTVGlassLayout) -> CGFloat { timelineX(glass) + LiveTVLayout.rulerLabelInset }
    static func secondTimeX(_ glass: LiveTVGlassLayout, canvasWidth: CGFloat = 1_920) -> CGFloat {
        let x = timelineX(glass)
        return x + (canvasWidth - glass.trailingInset - x) * 1_800 / glass.windowSeconds + LiveTVLayout.rulerLabelInset
    }
    private static func captionGap(_ glass: LiveTVGlassLayout) -> CGFloat { glass.ui(PrototypeGuideCellMetrics.rulerLabelGap) }

    static func captionLeavesFirstTime(_ title: String, glass: LiveTVGlassLayout) -> Bool {
        let width = LiveTVGlassTextMeasure.width(title, size: glass.ui(captionFontSize), weight: .semibold)
        return captionX(glass) + width + captionGap(glass) <= firstTimeX(glass)
    }

    static func captionMaxWidth(_ glass: LiveTVGlassLayout) -> CGFloat {
        max(0, secondTimeX(glass) - captionGap(glass) - captionX(glass))
    }
}

private struct PrototypeGlassSmartGuideCaption: View {
    let title: String
    @Environment(\.liveTVGlassLayout) private var glass

    var body: some View {
        Text(verbatim: title)
            .font(PlozzTypography.font(size: glass.ui(PrototypeGlassHeading.captionFontSize), weight: .semibold))
            .foregroundStyle(.white.opacity(0.6))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: PrototypeGlassHeading.captionMaxWidth(glass), alignment: .leading)
            .frame(height: glass.ui(PrototypeGlassHeading.height))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct PrototypeGlassSmartGuideButton: View {
    let title: String
    let isFiltered: Bool
    let glass: LiveTVGlassLayout
    let action: () -> Void

    private static let nameFontSize: CGFloat = 24
    private static let nameMaxWidth: CGFloat = 420
    private static let iconSize: CGFloat = 26
    private static let chevronSize: CGFloat = 20
    private static let leadingPadding: CGFloat = 16
    private static let trailingPadding: CGFloat = 18
    private static let gap: CGFloat = 10

    static func nameWidth(title: String, glass: LiveTVGlassLayout) -> CGFloat {
        min(LiveTVGlassTextMeasure.width(title, size: glass.ui(nameFontSize), weight: .semibold) + 1, glass.ui(nameMaxWidth))
    }

    private static func symbolWidth(_ name: String, size: CGFloat, weight: UIImage.SymbolWeight) -> CGFloat {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))?.size.width ?? size
    }

    static func expandedWidth(title: String, glass: LiveTVGlassLayout) -> CGFloat {
        let icon = symbolWidth("line.3.horizontal.decrease", size: glass.ui(iconSize), weight: .semibold)
        let chevron = symbolWidth("chevron.down", size: glass.ui(chevronSize), weight: .heavy)
        let fixed = glass.ui(leadingPadding + gap + gap + trailingPadding) + icon + chevron
        return max(glass.ui(PrototypeGlassHero.buttonHeight), (fixed + nameWidth(title: title, glass: glass)).rounded(.up))
    }

    var body: some View {
        Button(action: action) {
            Content(title: title, glass: glass)
        }
        .buttonStyle(PrototypeGlassSmartGuideStyle(isFiltered: isFiltered))
        .fixedSize()
        .accessibilityLabel(Text("Smart Guide, \(title)"))
        .accessibilityIdentifier(LiveTVMenuRowItem.smartGuide.accessibilityIdentifier)
    }

    private struct Content: View {
        let title: String
        let glass: LiveTVGlassLayout
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            HStack(spacing: glass.ui(PrototypeGlassSmartGuideButton.gap)) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(PlozzTypography.font(size: glass.ui(PrototypeGlassSmartGuideButton.iconSize), weight: .semibold))
                if isFocused {
                    Text(verbatim: title)
                        .font(PlozzTypography.font(size: glass.ui(PrototypeGlassSmartGuideButton.nameFontSize), weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: PrototypeGlassSmartGuideButton.nameWidth(title: title, glass: glass), alignment: .leading)
                        .transition(reduceMotion ? .identity : .opacity)
                    Image(systemName: "chevron.down")
                        .font(PlozzTypography.font(size: glass.ui(PrototypeGlassSmartGuideButton.chevronSize), weight: .heavy))
                        .opacity(0.5)
                        .transition(reduceMotion ? .identity : .opacity)
                }
            }
            .padding(.leading, isFocused ? glass.ui(PrototypeGlassSmartGuideButton.leadingPadding) : 0)
            .padding(.trailing, isFocused ? glass.ui(PrototypeGlassSmartGuideButton.trailingPadding) : 0)
            .frame(minWidth: glass.ui(PrototypeGlassHero.buttonHeight), minHeight: glass.ui(PrototypeGlassHero.buttonHeight))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isFocused)
        }
    }
}

private struct PrototypeGlassSmartGuideStyle: ButtonStyle {
    let isFiltered: Bool
    @Environment(\.isFocused) private var isFocused
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isFocused ? Color.black : Color.white)
            .background {
                if isFiltered && !isFocused {
                    Capsule().fill(Color.white.opacity(0.24))
                        .overlay { Capsule().strokeBorder(Color.white.opacity(0.9), lineWidth: 2) }
                } else {
                    PrototypeGlassPillBackground(isSolid: isFocused, reduceTransparency: reduceTransparency)
                }
            }
            .scaleEffect(isFocused ? 1.07 : (configuration.isPressed ? 0.97 : 1), anchor: .leading)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isFocused)
    }
}

struct PrototypeGuideMenuRowNavigation {
    let focus: FocusState<LiveTVMenuRowItem?>.Binding
    let openSidebar: (() -> Void)?
    let requestPlate: (PrototypeGuidePlateRequest) -> Void
}

extension View {
    @ViewBuilder fileprivate func menuRowFocus(
        _ item: LiveTVMenuRowItem, _ navigation: PrototypeGuideMenuRowNavigation?
    ) -> some View {
        if let navigation { focused(navigation.focus, equals: item) } else { self }
    }
}

struct PrototypeGuideMenuRowFocus<Content: View>: View {
    let content: Content
    let navigation: PrototypeGuideMenuRowNavigation?
    let items: [LiveTVMenuRowItem]

    @ViewBuilder var body: some View {
        if let navigation {
            PrototypeGuideMenuRowFocusHost(
                content: content.onExitCommand {
                    TVBackConsumption.closePanel("menuRow") {
                        if let openSidebar = navigation.openSidebar { openSidebar() } else { navigation.requestPlate(.lastFocusedItem) }
                    }
                },
                navigation: navigation,
                route: LiveTVMenuRowNavigation(items: items, canOpenSidebar: navigation.openSidebar != nil))
        } else {
            content
        }
    }
}


private struct PrototypeGuideMenuRowFocusHost<Content: View>: UIViewControllerRepresentable {
    let content: Content
    let navigation: PrototypeGuideMenuRowNavigation
    let route: LiveTVMenuRowNavigation

    struct RootView: View {
        let content: Content
        let isEnabled: Bool
        let layoutDirection: LayoutDirection
        let colorScheme: ColorScheme
        let locale: Locale
        let liveTVGlassLayout: LiveTVGlassLayout
        let reduceTransparency: Bool

        var body: some View {
            content
                .environment(\.isEnabled, isEnabled)
                .environment(\.layoutDirection, layoutDirection)
                .environment(\.colorScheme, colorScheme)
                .environment(\.locale, locale)
                .environment(\.liveTVGlassLayout, liveTVGlassLayout)
                .environment(\.plozzReduceTransparency, reduceTransparency)
        }
    }

    private func rootView(for environment: EnvironmentValues) -> RootView {
        RootView(
            content: content,
            isEnabled: environment.isEnabled,
            layoutDirection: environment.layoutDirection,
            colorScheme: environment.colorScheme,
            locale: environment.locale,
            liveTVGlassLayout: environment.liveTVGlassLayout,
            reduceTransparency: environment.plozzReduceTransparency
        )
    }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller(rootView: rootView(for: context.environment))
        controller.safeAreaRegions = []
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        let environment = context.environment
        controller.navigation = environment.isEnabled && !environment.accessibilityVoiceOverEnabled ? navigation : nil
        controller.route = route
        controller.isRTL = environment.layoutDirection == .rightToLeft
        controller.rootView = rootView(for: environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: Controller, context: Context) -> CGSize? {
        uiViewController.sizeThatFits(in: proposal.replacingUnspecifiedDimensions(by: .init(width: 1_920, height: 1_080)))
    }

    final class Controller: UIHostingController<RootView>, HorizontalNavigationInputOwning {
        var navigation: PrototypeGuideMenuRowNavigation?
        var route = LiveTVMenuRowNavigation(items: [], canOpenSidebar: false)
        var isRTL = false
        var ownsHorizontalNavigationInput: Bool { navigation != nil }
        private var pendingMove = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            NotificationCenter.default.addObserver(
                self, selector: #selector(focusMovementFailed(_:)),
                name: UIFocusSystem.movementDidFailNotification, object: nil
            )
        }

        override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
            !redirect(context) && super.shouldUpdateFocus(in: context)
        }

        @objc private func focusMovementFailed(_ notification: Notification) {
            guard let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey]
                    as? UIFocusUpdateContext else { return }
            _ = redirect(context)
        }

        private func direction(of heading: UIFocusHeading) -> LiveTVMenuRowNavigation.Direction? {
            let leading: UIFocusHeading = isRTL ? .right : .left
            let trailing: UIFocusHeading = isRTL ? .left : .right
            switch heading {
            case leading: return .leading
            case trailing: return .trailing
            case .up: return .up
            case .down: return .down
            default: return nil
            }
        }

        private func redirect(_ context: UIFocusUpdateContext) -> Bool {
            guard let navigation, let previous = context.previouslyFocusedItem,
                  NativeFocusRegion.contains(previous, in: view),
                  let direction = direction(of: context.focusHeading),
                  let item = navigation.focus.wrappedValue,
                  let epoch = DetailTransitionNavigation.navigationInputEpoch(in: view) else { return false }
            let action: () -> Void
            switch route.move(from: item, direction) {
            case .native: return false
            case .stay: return true
            case let .focus(next): action = { navigation.focus.wrappedValue = next }
            case .openSidebar:
                guard let openSidebar = navigation.openSidebar else { return false }
                action = openSidebar
            case .returnToGuide: action = { navigation.requestPlate(.lastFocusedItem) }
            }
            guard !pendingMove else { return true }
            pendingMove = true
            DispatchQueue.main.async { [weak self, weak previous] in
                guard let self else { return }
                pendingMove = false
                guard navigation.focus.wrappedValue == item, self.navigation != nil, let previous,
                      UIFocusSystem.focusSystem(for: view)?.focusedItem === previous,
                      DetailTransitionNavigation.navigationInputEpoch(in: view) == epoch else { return }
                action()
            }
            return true
        }
    }
}


struct PrototypeGlassHeadingFocusPreference: ViewModifier {
    let scope: Namespace.ID?
    let prefers: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if let scope { content.prefersDefaultFocus(prefers, in: scope) } else { content }
    }
}

extension LiveTVPreviewLayout {
    var glassHeadingScreenX: CGFloat { glass.headingLeadingX }
    var glassHeroScreenMaxXInset: CGFloat { glass.trailingInset }

    var glassHeadingLeadingInset: CGFloat {
        glassHeadingScreenX - (contentFrame.minX - bounds.minX)
    }

    var glassHeroTrailingInset: CGFloat {
        max(0, contentFrame.maxX - (bounds.maxX - glassHeroScreenMaxXInset))
    }
}
#endif
