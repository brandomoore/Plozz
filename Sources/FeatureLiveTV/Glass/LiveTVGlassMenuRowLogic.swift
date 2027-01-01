#if os(tvOS)
import Foundation
import FeatureLiveTVCore

enum LiveTVMenuRowItem: String, Hashable, CaseIterable, Sendable {
    case watch, multiview, favourite, info, search, smartGuide

    var accessibilityIdentifier: String {
        switch self {
        case .smartGuide: "live-tv-heading"
        case .search: "live-tv-heading-search"
        case .multiview: "live-tv-menu-multiview"
        case .favourite: "live-tv-menu-favourite"
        case .info: "live-tv-menu-info"
        case .watch: "live-tv-info-watch"
        }
    }
}

struct LiveTVMenuRowNavigation: Equatable, Sendable {
    var items: [LiveTVMenuRowItem]
    var canOpenSidebar: Bool

    enum Direction: Equatable, Sendable { case leading, trailing, up, down }

    enum Move: Equatable, Sendable {
        case focus(LiveTVMenuRowItem)
        case openSidebar
        case returnToGuide
        case stay
        case native
    }

    func move(from item: LiveTVMenuRowItem, _ direction: Direction) -> Move {
        guard let index = items.firstIndex(of: item) else { return .native }
        switch direction {
        case .up: return .stay
        case .down: return .returnToGuide
        case .leading:
            if index > items.startIndex { return .focus(items[items.index(before: index)]) }
            return canOpenSidebar ? .openSidebar : .native
        case .trailing:
            let next = items.index(after: index)
            return next < items.endIndex ? .focus(items[next]) : .stay
        }
    }

    static func items(
        hasChannel: Bool, showsMultiview: Bool, primary: LiveTVHeroActions.Primary, watchIsEnabled: Bool = true,
        showsSearch: Bool = true
    ) -> [LiveTVMenuRowItem] {
        var items: [LiveTVMenuRowItem] = []
        if hasChannel {
            if primary != .none, watchIsEnabled { items.append(.watch) }
            if showsMultiview { items.append(.multiview) }
            items.append(contentsOf: [.favourite, .info])
        }
        if showsSearch { items.append(.search) }
        items.append(.smartGuide)
        return items
    }
}

enum LiveTVMenuRowHeading {
    static func count(_ channels: Int) -> String { LiveTVGlassFormatting.shortCount(channels) }
}

enum LiveTVWatchTitle: Equatable, Sendable {
    case watch, resume, watchLive

    static func resolve(primary: LiveTVHeroActions.Primary) -> Self? {
        switch primary {
        case let .watch(resumes): resumes ? Self.resume : Self.watch
        case .upcoming: Self.watchLive
        case .none: nil
        }
    }

    var showsTimeLeft: Bool { self != .watchLive }
}

enum LiveTVPlayPauseRoute: Equatable, Sendable {
    case multiviewPlayPause
    case watch
    case ignore

    static func resolve(
        isActive: Bool, showsPreviewIntroduction: Bool, isFullScreenPicture: Bool, isMultiview: Bool,
        ownsGuide: Bool, presentation: LiveTVPrototypeGlassPresentation, hasWatchAction: Bool
    ) -> Self {
        guard isActive, !showsPreviewIntroduction, !isFullScreenPicture || isMultiview else { return .ignore }
        guard !isMultiview, ownsGuide else { return .multiviewPlayPause }
        switch presentation {
        case .none, .rightPanel: return hasWatchAction ? .watch : .multiviewPlayPause
        case .rail, .quickMenu, .filterOptions, .filterMove, .favouriteFilters, .tagPicker, .lineup, .reminderSetup:
            return .multiviewPlayPause
        }
    }
}

enum LiveTVMenuRowReturn: Equatable {
    case item(LiveTVGuideFocusTarget)
    case plate(LiveTVGuideRowID)

    static func resolve(
        last: LiveTVGuideFocusTarget?, isAvailable: Bool, isRowVisible: Bool, rowOnNow: LiveTVGuideFocusTarget?,
        firstVisibleRow: LiveTVGuideRowID?
    ) -> Self? {
        if let last, isRowVisible {
            if isAvailable { return .item(last) }
            if let rowOnNow { return .item(rowOnNow) }
        }
        return firstVisibleRow.map(Self.plate)
    }
}

enum LiveTVContentFocusHandoff {
    static func isRequired(
        guideHoldsFocus: Bool, isPresented: Bool, railActive: Bool, isRestoringFocus: Bool,
        rememberedIsOnSelectedRow: Bool, rememberedIsAvailable: Bool
    ) -> Bool {
        guideHoldsFocus && isPresented && !railActive && !isRestoringFocus && rememberedIsOnSelectedRow
            && !rememberedIsAvailable
    }
}
#endif
