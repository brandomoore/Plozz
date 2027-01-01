#if os(tvOS)
import SwiftUI

enum LiveTVPrototypeGlassPresentation: Equatable {
    case none
    case rail
    case quickMenu
    case filterOptions(rowID: String)
    case filterMove(rowID: String)
    case favouriteFilters
    case tagPicker(editing: String?, origin: TagPickerOrigin)
    case lineup
    case rightPanel(channelID: String)
    case reminderSetup(channelID: String, programID: String, origin: ReminderSetupOrigin)

    enum TagPickerOrigin: Equatable {
        case tray
        case filtersPage
    }

    enum ReminderSetupOrigin: Equatable {
        case guide
        case info
    }

    enum Dimming: Equatable {
        case none
        case recede
        case deep

        var opacity: Double {
            switch self {
            case .none: 0
            case .recede: 0.4
            case .deep: 0.6
            }
        }
    }

    func dimming(isPlaying: Bool = false) -> Dimming {
        switch self {
        case .none, .favouriteFilters: .none
        case .quickMenu, .filterOptions, .filterMove: isPlaying ? .none : .deep
        case .rail, .rightPanel, .tagPicker, .lineup, .reminderSetup: .recede
        }
    }

    enum FocusReturn: Equatable {
        case heading
        case plate(channelID: String)
        case cell(channelID: String, programID: String?)
    }

    var backResult: LiveTVPrototypeGlassPresentation {
        switch self {
        case .favouriteFilters: .quickMenu
        case let .tagPicker(_, origin): origin == .tray ? .quickMenu : .favouriteFilters
        case .lineup, .filterOptions, .filterMove: .quickMenu
        case let .reminderSetup(channelID, _, origin): origin == .info ? .rightPanel(channelID: channelID) : .none
        case .none, .rail, .quickMenu, .rightPanel: .none
        }
    }

    var handlesBack: Bool {
        switch self {
        case .none, .rail: false
        case .quickMenu, .filterOptions, .filterMove, .favouriteFilters, .tagPicker, .lineup, .rightPanel, .reminderSetup: true
        }
    }

    var showsFilterList: Bool {
        switch self {
        case .quickMenu, .filterOptions, .filterMove: true
        default: false
        }
    }

    var isSmartGuideList: Bool { focusReturn == .heading }

    var focusReturn: FocusReturn? {
        switch self {
        case .none, .rail: nil
        case .quickMenu, .filterOptions, .filterMove, .favouriteFilters, .tagPicker, .lineup: .heading
        case let .rightPanel(channelID): .plate(channelID: channelID)
        case let .reminderSetup(channelID, programID, _): .cell(channelID: channelID, programID: programID)
        }
    }
}

enum LiveTVPrototypeGlassEvent: Equatable {
    case toggleQuickMenu
    case openRightPanel(channelID: String)
    case holdSelect
    case returnToRightPanel(channelID: String)
    case openFavouriteFilters
    case openTagPicker(editing: String?)
    case openLineup
    case openReminderSetup(channelID: String, programID: String)
    case openFilterOptions(rowID: String)
    case beginFilterMove
    case back
    case close
    case closeForSheet
    case reset
    case contentUnavailable
    case railOpened
    case railClosed
}

extension LiveTVPrototypeGlassPresentation {
    func applying(_ event: LiveTVPrototypeGlassEvent, canPresent: Bool) -> LiveTVPrototypeGlassPresentation? {
        let closed = LiveTVPrototypeGlassPresentation.none
        switch event {
        case .railOpened:
            return self == .rail ? nil : .rail
        case .railClosed:
            return self == .rail ? closed : nil
        case .reset, .contentUnavailable, .close, .closeForSheet:
            return self == closed || self == .rail ? nil : closed
        case .back:
            return handlesBack ? backResult : nil
        case .toggleQuickMenu:
            switch self {
            case .none: return canPresent ? .quickMenu : nil
            case .quickMenu: return closed
            case .rail, .filterOptions, .filterMove, .favouriteFilters, .tagPicker, .lineup, .rightPanel, .reminderSetup: return nil
            }
        case let .openReminderSetup(channelID, programID):
            switch self {
            case .none: return canPresent ? .reminderSetup(channelID: channelID, programID: programID, origin: .guide) : nil
            case let .rightPanel(panelChannelID):
                return panelChannelID == channelID
                    ? .reminderSetup(channelID: channelID, programID: programID, origin: .info) : nil
            default: return nil
            }
        case .openLineup:
            if case .filterOptions = self { return .lineup }
            return self == .quickMenu ? .lineup : nil
        case let .openFilterOptions(rowID):
            return self == .quickMenu ? .filterOptions(rowID: rowID) : nil
        case .beginFilterMove:
            if case let .filterOptions(rowID) = self { return .filterMove(rowID: rowID) }
            return nil
        case .openFavouriteFilters:
            return self == .quickMenu ? .favouriteFilters : nil
        case let .openTagPicker(editing):
            switch self {
            case .quickMenu, .filterOptions: return .tagPicker(editing: editing, origin: .tray)
            case .favouriteFilters: return .tagPicker(editing: editing, origin: .filtersPage)
            default: return nil
            }
        case let .openRightPanel(channelID):
            return self == .none && canPresent ? .rightPanel(channelID: channelID) : nil
        case .holdSelect:
            switch self {
            case .none, .rightPanel: return canPresent ? .quickMenu : nil
            default: return nil
            }
        case let .returnToRightPanel(channelID):
            return self == .quickMenu ? .rightPanel(channelID: channelID) : nil
        }
    }

    func reconciled(railIsExpanded: Bool) -> LiveTVPrototypeGlassPresentation {
        self == .rail && !railIsExpanded ? .none : self
    }

    func dropReason(of event: LiveTVPrototypeGlassEvent, canPresent: Bool) -> String? {
        switch event {
        case .reset, .contentUnavailable, .close, .closeForSheet, .railOpened, .railClosed:
            return self == .none && (event == .reset || event == .contentUnavailable) ? nil : "invalid-in-state"
        case .openRightPanel, .holdSelect, .toggleQuickMenu:
            if self != .none { return self == .rail ? "rail-open" : "another-presentation-open" }
            return canPresent ? "invalid-in-state" : "cannot-present"
        case .back, .openLineup, .openFavouriteFilters, .openTagPicker, .openFilterOptions, .beginFilterMove, .openReminderSetup, .returnToRightPanel:
            return "invalid-in-state"
        }
    }

    func showsGuideChrome(isPlaying: Bool) -> Bool {
        switch self {
        case .quickMenu, .filterOptions, .filterMove, .rightPanel, .reminderSetup: !isPlaying
        case .favouriteFilters, .tagPicker, .lineup: false
        case .none, .rail: true
        }
    }

    func hidesAppSidebar(isPlaying: Bool) -> Bool { !showsGuideChrome(isPlaying: isPlaying) }

    var trapsFocus: Bool {
        switch self {
        case .none, .rail: false
        case .quickMenu, .filterOptions, .filterMove, .favouriteFilters, .tagPicker, .lineup, .rightPanel, .reminderSetup: true
        }
    }
}

enum LiveTVPrototypeBackAction: Equatable {
    case closeSearch
    case closePresentation
    case cancelStartingWatch
    case focusHeading
    case shell
    case player

    static func canReachHeading(guideFocused: Bool, hasPlate: Bool, holdingEntryFocus: Bool, blocked: Bool) -> Bool {
        !blocked && (guideFocused || (hasPlate && !holdingEntryFocus))
    }

    static func resolve(
        presentation: LiveTVPrototypeGlassPresentation, isStartingWatch: Bool = false, isFullScreen: Bool,
        isSearching: Bool = false, headingAvailable: Bool = false, isOnHeading: Bool = false
    ) -> LiveTVPrototypeBackAction {
        if isFullScreen { return .player }
        if isSearching { return .closeSearch }
        if presentation.handlesBack { return .closePresentation }
        guard presentation == .none else { return .shell }
        if isStartingWatch { return .cancelStartingWatch }
        if headingAvailable, !isOnHeading { return .focusHeading }
        return .shell
    }

    var handledByGuide: Bool {
        self == .closeSearch || self == .closePresentation || self == .cancelStartingWatch || self == .focusHeading
    }
}

enum LiveTVSearchCloseDestination: Equatable {
    case quickMenu(focusEntryID: String)
    case guide

    static func resolve(openedFromQuickMenu: Bool, canPresentQuickMenu: Bool) -> Self {
        if openedFromQuickMenu, canPresentQuickMenu {
            return .quickMenu(focusEntryID: LiveTVFilterListRow.search.entryID)
        }
        return .guide
    }
}

enum LiveTVFirstFrameHold {
    static func holdsGuide(
        isExpanded: Bool, isMultiview: Bool, playerRevealed: Bool, preparationID: UUID?, framedPreparationID: UUID?
    ) -> Bool {
        guard isExpanded, !isMultiview, !playerRevealed else { return false }
        guard let preparationID else { return true }
        return preparationID != framedPreparationID
    }
}

enum LiveTVPrototypeGuideBrowseBack: Equatable {
    case cancelWatch
    case ignore
    case closeSearch
    case finishMultiviewSelection
    case focusHeading
    case focusToolbar

    static func resolve(
        hasPendingWatch: Bool, isRestoringFocus: Bool, isSearching: Bool, isSelectingMultiview: Bool, headingAvailable: Bool
    ) -> LiveTVPrototypeGuideBrowseBack {
        if hasPendingWatch { return .cancelWatch }
        if isRestoringFocus { return .ignore }
        if isSearching { return .closeSearch }
        if isSelectingMultiview { return .finishMultiviewSelection }
        return headingAvailable ? .focusHeading : .focusToolbar
    }
}

struct LiveTVPrototypeGlassScrim: View {
    let dimming: LiveTVPrototypeGlassPresentation.Dimming
    let reduceTransparency: Bool

    var body: some View {
        Color.black.opacity(dimming.opacity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
