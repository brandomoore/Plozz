#if canImport(UIKit)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit

/// Presentation values copied from SwiftUI's environment into the pure UIKit EPG.
/// Equatable so unchanged updates skip cell re-configuration completely.
struct UIKitGuideEnvironment: Equatable {
    let palette: ThemePalette
    let reduceTransparency: Bool
    let cardFocusStyle: CardFocusStyle
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast
    let direction: LayoutDirection
    let dynamicType: DynamicTypeSize
    let locale: Locale
    let calendar: Calendar
    let timeZone: TimeZone
    let isEnabled: Bool
    let reduceMotion: Bool
    let voiceOver: Bool
    let scaledRowHeight: CGFloat
    let scaledGuideFontSize: CGFloat
    let scaledSectionFontSize: CGFloat
    let scaledRulerHeight: CGFloat

    var isRTL: Bool { direction == .rightToLeft }

    var usesSystemFocus: Bool {
        #if os(tvOS)
        cardFocusStyle.usesSystemEffect
        #else
        false
        #endif
    }

    init(
        _ environment: EnvironmentValues,
        scaledRowHeight: CGFloat,
        scaledGuideFontSize: CGFloat,
        scaledSectionFontSize: CGFloat,
        scaledRulerHeight: CGFloat
    ) {
        palette = environment.themePalette
        reduceTransparency = environment.plozzReduceTransparency
        cardFocusStyle = environment.plozzCardFocusStyle
        colorScheme = environment.colorScheme
        contrast = environment.colorSchemeContrast
        direction = environment.layoutDirection
        dynamicType = environment.dynamicTypeSize
        locale = environment.locale
        calendar = environment.calendar
        timeZone = environment.timeZone
        isEnabled = environment.isEnabled
        reduceMotion = environment.accessibilityReduceMotion
        voiceOver = environment.accessibilityVoiceOverEnabled
        self.scaledRowHeight = scaledRowHeight
        self.scaledGuideFontSize = scaledGuideFontSize
        self.scaledSectionFontSize = scaledSectionFontSize
        self.scaledRulerHeight = scaledRulerHeight
    }
}

/// Shared layout geometry for the UIKit EPG across tvOS and iOS.
struct UIKitGuideMetrics: Equatable {
    let canvasWidth: CGFloat
    let scaledRowHeight: CGFloat
    let scaledGuideFontSize: CGFloat
    let scaledSectionFontSize: CGFloat
    let scaledRulerHeight: CGFloat
    let isCompact: Bool
    let usesCompactRows: Bool
    let stationWidth: CGFloat
    let timelineWidth: CGFloat
    let rowContentHeight: CGFloat
    let rowGap: CGFloat
    let sectionHeaderHeight: CGFloat
    let sectionHeaderTopPadding: CGFloat
    let sectionHeaderBottomGap: CGFloat
    let viewportSeconds: TimeInterval

    var totalRowHeight: CGFloat { rowContentHeight + rowGap }
    var totalSectionHeight: CGFloat { sectionHeaderTopPadding + sectionHeaderHeight + sectionHeaderBottomGap }
    var programHeight: CGFloat { PrototypeLayout.programHeight(in: rowContentHeight) }
    var rowRadius: CGFloat { PrototypeLayout.rowRadius }
    var programRadius: CGFloat { PrototypeLayout.programRadius }

    init(width: CGFloat, environment: UIKitGuideEnvironment) {
        let safeWidth = max(0, width)
        canvasWidth = safeWidth
        scaledRowHeight = environment.scaledRowHeight
        scaledGuideFontSize = environment.scaledGuideFontSize
        scaledSectionFontSize = environment.scaledSectionFontSize
        scaledRulerHeight = environment.scaledRulerHeight
        isCompact = PrototypeLayout.isCompact(safeWidth)
        usesCompactRows = PrototypeLayout.usesCompactRows(safeWidth)
        stationWidth = PrototypeLayout.stationWidth(for: safeWidth)
        timelineWidth = PrototypeLayout.timelineWidth(for: safeWidth)
        rowContentHeight = PrototypeLayout.rowHeight(for: safeWidth, scaledHeight: environment.scaledRowHeight)
        rowGap = PrototypeLayout.rowGap
        viewportSeconds = PrototypeLayout.viewportSeconds(for: safeWidth)
        #if os(tvOS)
        sectionHeaderHeight = PrototypeLayout.guideSectionLabelHeight(fontSize: environment.scaledSectionFontSize)
        sectionHeaderTopPadding = PrototypeLayout.smallGap
        sectionHeaderBottomGap = PrototypeLayout.sectionLabelGap
        #else
        sectionHeaderHeight = max(
            PrototypeLayout.sectionLabelHeight,
            ceil(UIFont.systemFont(ofSize: environment.scaledSectionFontSize, weight: .medium).lineHeight)
        )
        sectionHeaderTopPadding = 0
        sectionHeaderBottomGap = PrototypeLayout.sectionLabelGap
        #endif
    }

    func timelineX(for seconds: TimeInterval) -> CGFloat {
        guard viewportSeconds > 0 else { return 0 }
        return timelineWidth * seconds / viewportSeconds
    }

    func timelineContentWidth(span: TimeInterval) -> CGFloat {
        timelineX(for: span)
    }

    func maximumTimelineOffset(span: TimeInterval) -> CGFloat {
        max(0, timelineContentWidth(span: span) - timelineWidth)
    }

    func slotWidth(_ slot: LiveTVGuideSlot) -> CGFloat {
        timelineX(for: slot.end.timeIntervalSince(slot.start))
    }

    func cellWidth(_ slot: LiveTVGuideSlot) -> CGFloat {
        let full = slotWidth(slot)
        return max(0, full - min(PrototypeLayout.cellGap, full / 4))
    }
}

@MainActor
final class UIKitGuideSectionLabel: UILabel {
    func configure(_ section: LiveTVGuideSection, environment: UIKitGuideEnvironment) {
        text = UIKitGuideLocalization.resolve(section.title, locale: environment.locale)
        font = .systemFont(ofSize: environment.scaledSectionFontSize, weight: .medium)
        textColor = UIColor(environment.palette.secondaryText)
        textAlignment = environment.isRTL ? .right : .left
        accessibilityTraits = .header
    }

    func place(in bounds: CGRect) {
        frame = bounds.insetBy(dx: PrototypeLayout.rowInset, dy: 0)
    }
}

/// Snapshot of one guide row's data, equatable so unchanged visible rows do zero work on updates.
struct UIKitGuideRowSnapshot: Equatable {
    let rowID: LiveTVGuideRowID
    let channel: LiveTVPrototypeChannel
    let section: LiveTVGuideSection
    let showsSectionHeader: Bool
    let programs: [LiveTVPrototypeProgram]
    let favorite: Bool
    let playing: Bool
    let gapState: LiveTVGuideGapState
    let selectionAction: LocalizedStringResource?
    let selectionMarked: Bool
    let canHide: Bool
    let canOfferReplay: Bool
    let gatesFocus: Bool
    let returnTarget: LiveTVGuideFocusTarget?
    let focusPolicy: LiveTVGuideRowFocusPolicy
    let selectedTarget: LiveTVGuideFocusTarget?
    let start: Date
    let span: TimeInterval
    let now: Date

    var currentLibraryItem: LibraryChannelItem? {
        guard channel.source == .plozz else { return nil }
        return programs.first { $0.start <= now && now < $0.end }?.libraryItem
    }

    func isFocusGated(for target: LiveTVGuideFocusTarget) -> Bool {
        #if os(iOS)
        return false
        #else
        if gatesFocus { return returnTarget != target }
        return !focusPolicy.allows(target)
        #endif
    }
}

/// Action callbacks from the UIKit EPG back into the Live TV coordinator.
@MainActor
struct UIKitGuideActions {
    let tune: (LiveTVGuideRowID) -> Void
    let details: (LiveTVPrototypeProgram) -> Void
    let replay: ((LiveTVPrototypeProgram) -> Void)?
    let toggleFavorite: (String) -> Void
    let openControls: () -> Void
    let openSources: () -> Void
    let openGuideTime: () -> Void
    let openLibraryItem: ((LibraryChannelItem) -> Void)?
    let hideChannel: ((LiveTVPrototypeChannel, LiveTVGuideRowID) -> Void)?
    let goToTop: () -> Void
    let goToNow: () -> Void
    let selectForPreview: ((LiveTVGuideRowID) -> Void)?
    let focusChanged: (LiveTVGuideFocusTarget, Bool) -> Void
    let horizontalNavigation: () -> Void
    let leadingExit: (() -> Void)?
    let onBackAtCurrentTime: (() -> Void)?
    let timelineMoved: (CGFloat) -> Void
    let timelineSettled: (CGFloat) -> Void
    let visibleTopRowChanged: (LiveTVGuideRowID?) -> Void
    let mountedRowsChanged: (LiveTVGuideRowID, Bool) -> Void
}

/// Imperative handle allowing `PrototypeBrowser` to command scrolling, focus, and timeline offsets
/// directly on `UIKitGuideViewController` without bouncing through SwiftUI state.
@MainActor
final class UIKitGuideControllerHandle {
    weak var controller: UIKitGuideViewController?

    func scrollTo(_ row: LiveTVGuideRowID, anchor: UnitPoint) {
        controller?.scrollTo(row, anchor: anchor)
    }

    func requestFocus(_ target: LiveTVGuideFocusTarget) {
        controller?.requestFocus(target)
    }

    func setTimelineOffset(_ offset: CGFloat, animated: Bool = false) {
        controller?.applyExternalTimelineOffset(offset, animated: animated)
    }

    var currentTimelineOffset: CGFloat {
        controller?.timelineOffset ?? 0
    }

    var isRowMounted: (LiveTVGuideRowID) -> Bool {
        { [weak self] row in self?.controller?.isRowMounted(row) ?? false }
    }
}

/// Resolves `LocalizedStringResource` at the UIKit `String` boundary using the current environment locale.
enum UIKitGuideLocalization {
    static func resolve(_ resource: LocalizedStringResource, locale: Locale) -> String {
        var localized = resource
        localized.locale = locale
        return String(localized: localized) // l10n:content — UIKit boundary resolved in the current environment locale
    }
}

/// Builds lazy UIKit context menus matching the guide's channel and program actions.
@MainActor
enum UIKitGuideMenuBuilder {
    static func menu(
        for snapshot: UIKitGuideRowSnapshot,
        program: LiveTVPrototypeProgram?,
        actions: UIKitGuideActions,
        locale: Locale
    ) -> UIMenu {
        var elements: [UIMenuElement] = []

        if let program {
            if snapshot.canOfferReplay, let replay = actions.replay, snapshot.channel.canReplay(program, at: snapshot.now) {
                let ended = program.end <= snapshot.now
                elements.append(UIAction(
                    title: UIKitGuideLocalization.resolve(ended ? "Replay" : "Watch from Start", locale: locale),
                    image: UIImage(systemName: ended ? "play" : "backward.end")
                ) { _ in replay(program) })
            }
            elements.append(UIAction(
                title: UIKitGuideLocalization.resolve("Program details", locale: locale),
                image: UIImage(systemName: "info.circle")
            ) { _ in
                actions.details(program)
            })
        }

        let isSelection = snapshot.selectionAction != nil
        let primaryResource: LocalizedStringResource
        if let selectionAction = snapshot.selectionAction {
            primaryResource = snapshot.selectionMarked ? "Show in Multiview" : selectionAction
        } else {
            primaryResource = "Play channel"
        }

        let favoriteResource: LocalizedStringResource = snapshot.favorite
            ? "Remove from Favorites"
            : "Add to Favorites"
        var primaryGroup: [UIMenuElement] = [
            UIAction(
                title: UIKitGuideLocalization.resolve(primaryResource, locale: locale),
                image: UIImage(systemName: isSelection ? "rectangle.split.2x2" : "play.fill")
            ) { _ in
                actions.tune(snapshot.rowID)
            },
            UIAction(
                title: UIKitGuideLocalization.resolve(favoriteResource, locale: locale),
                image: UIImage(systemName: snapshot.favorite ? "star.slash" : "star")
            ) { _ in
                actions.toggleFavorite(snapshot.channel.id)
            }
        ]

        let libraryItem = program?.libraryItem ?? snapshot.currentLibraryItem
        if !isSelection, snapshot.channel.source == .plozz, let libraryItem, let openLibrary = actions.openLibraryItem {
            primaryGroup.append(UIAction(
                title: UIKitGuideLocalization.resolve(libraryItem.navigationTitle, locale: locale),
                image: UIImage(systemName: libraryItem.kind == .movie ? "film" : "tv")
            ) { _ in
                openLibrary(libraryItem)
            })
        }

        if snapshot.canHide, let hide = actions.hideChannel {
            primaryGroup.append(UIAction(
                title: UIKitGuideLocalization.resolve("Hide channel", locale: locale),
                image: UIImage(systemName: "eye.slash")
            ) { _ in
                hide(snapshot.channel, snapshot.rowID)
            })
        }

        if isSelection && program == nil {
            return UIMenu(children: primaryGroup)
        }

        elements.append(UIMenu(options: .displayInline, children: primaryGroup))

        var navigationGroup: [UIMenuElement] = [
            UIAction(
                title: UIKitGuideLocalization.resolve("Search channels", locale: locale),
                image: UIImage(systemName: "magnifyingglass")
            ) { _ in
                actions.openControls()
            },
            UIAction(
                title: UIKitGuideLocalization.resolve(SettingsCopy.tvSources, locale: locale),
                image: UIImage(systemName: "antenna.radiowaves.left.and.right")
            ) { _ in
                actions.openSources()
            }
        ]

        if !snapshot.programs.isEmpty || program != nil {
            navigationGroup.append(UIAction(
                title: UIKitGuideLocalization.resolve("Guide time", locale: locale),
                image: UIImage(systemName: "calendar")
            ) { _ in
                actions.openGuideTime()
            })
        }

        navigationGroup.append(UIAction(
            title: UIKitGuideLocalization.resolve("Back to top", locale: locale),
            image: UIImage(systemName: "arrow.up.to.line")
        ) { _ in
            actions.goToTop()
        })

        if program != nil {
            navigationGroup.append(UIAction(
                title: UIKitGuideLocalization.resolve("Now", locale: locale),
                image: UIImage(systemName: "clock")
            ) { _ in
                actions.goToNow()
            })
        }

        elements.append(UIMenu(options: .displayInline, children: navigationGroup))
        return UIMenu(children: elements)
    }
}

/// Applies horizontal or vertical soft edge fades via a single `CAGradientLayer` mask.
@MainActor
final class UIKitEdgeFadeMask {
    let layer = CAGradientLayer()
    private var lastBounds: CGRect = .zero
    private var lastLeading: CGFloat = -1
    private var lastTrailing: CGFloat = -1
    private var lastFadeSize: CGFloat = -1
    private var lastHorizontal = true
    private var lastRTL = false

    func update(
        bounds: CGRect,
        fadeSize: CGFloat,
        leadingStrength: CGFloat,
        trailingStrength: CGFloat,
        horizontal: Bool,
        isRTL: Bool = false
    ) {
        let clampedLeading = min(1, max(0, leadingStrength))
        let clampedTrailing = min(1, max(0, trailingStrength))
        if lastBounds == bounds,
           abs(lastLeading - clampedLeading) < 0.005,
           abs(lastTrailing - clampedTrailing) < 0.005,
           abs(lastFadeSize - fadeSize) < 0.5,
           lastHorizontal == horizontal,
           lastRTL == isRTL {
            return
        }
        lastBounds = bounds
        lastLeading = clampedLeading
        lastTrailing = clampedTrailing
        lastFadeSize = fadeSize
        lastHorizontal = horizontal
        lastRTL = isRTL

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        layer.frame = bounds
        let axisLength = horizontal ? bounds.width : bounds.height
        guard axisLength > 1, (clampedLeading > 0.005 || clampedTrailing > 0.005) else {
            layer.colors = [UIColor.black.cgColor, UIColor.black.cgColor]
            layer.locations = [0, 1]
            return
        }

        if horizontal {
            layer.startPoint = isRTL ? CGPoint(x: 1, y: 0.5) : CGPoint(x: 0, y: 0.5)
            layer.endPoint = isRTL ? CGPoint(x: 0, y: 0.5) : CGPoint(x: 1, y: 0.5)
        } else {
            layer.startPoint = CGPoint(x: 0.5, y: 0)
            layer.endPoint = CGPoint(x: 0.5, y: 1)
        }

        let fraction = min(0.45, fadeSize / axisLength)
        let leadingEdge = UIColor.black.withAlphaComponent(1 - clampedLeading).cgColor
        let trailingEdge = UIColor.black.withAlphaComponent(1 - clampedTrailing).cgColor
        let opaque = UIColor.black.cgColor
        layer.colors = [leadingEdge, opaque, opaque, trailingEdge]
        layer.locations = [
            0 as NSNumber,
            (clampedLeading > 0.005 ? fraction : 0) as NSNumber,
            (clampedTrailing > 0.005 ? 1 - fraction : 1) as NSNumber,
            1 as NSNumber
        ]
    }
}
#endif
