import XCTest
@testable import FeatureLiveTV

final class LiveTVPrototypeGlassStateTests: XCTestCase {
    func testDimmingFollowsThePresentation() {
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.none.dimming(), .none)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.rail.dimming(), .recede)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.rightPanel(channelID: "a").dimming(), .recede)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.quickMenu.dimming(), .deep)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.quickMenu.dimming(isPlaying: true), .none, "the list stands on the lit picture")
    }

    func testBackClosesOnlyOurPresentations() {
        XCTAssertFalse(LiveTVPrototypeGlassPresentation.none.handlesBack)
        XCTAssertFalse(LiveTVPrototypeGlassPresentation.rail.handlesBack)
        for presentation: LiveTVPrototypeGlassPresentation in [
            .quickMenu, .rightPanel(channelID: "a")
        ] {
            XCTAssertTrue(presentation.handlesBack)
            XCTAssertEqual(presentation.backResult, .none)
        }
    }

    func testFocusReturnsToWhereThePresentationOpened() {
        XCTAssertNil(LiveTVPrototypeGlassPresentation.none.focusReturn)
        XCTAssertNil(LiveTVPrototypeGlassPresentation.rail.focusReturn)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.quickMenu.focusReturn, .heading)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.rightPanel(channelID: "a").focusReturn, .plate(channelID: "a"))
    }

    // MARK: - Transition table

    private typealias Presentation = LiveTVPrototypeGlassPresentation
    private typealias Event = LiveTVPrototypeGlassEvent

    private let allStates: [Presentation] = [
        .none, .rail, .quickMenu, .rightPanel(channelID: "a")
    ]

    func testEveryStateAndEventHasTheDocumentedResult() {
        for state in allStates {
            let presented = state != .none && state != .rail
            // Closing events: from a presentation they land on .none, from .none they are no-ops.
            // The rail belongs to the shell, so only `railClosed` ends it.
            for event in [Event.close, .closeForSheet, .reset, .contentUnavailable] {
                XCTAssertEqual(state.applying(event, canPresent: true),
                               state == .none || state == .rail ? nil : Presentation.none, "\(event) in \(state)")
            }
            // The rail opening from anywhere replaces the state; closing it is valid only from .rail.
            XCTAssertEqual(state.applying(.railOpened, canPresent: true), state == .rail ? nil : Presentation.rail)
            XCTAssertEqual(state.applying(.railClosed, canPresent: true), state == .rail ? Presentation.none : nil)
            XCTAssertEqual(state.applying(.back, canPresent: true), state.handlesBack ? Presentation.none : nil, "back in \(state)")
            // Opening needs .none; a presentation never replaces another.
            XCTAssertEqual(state.applying(.toggleQuickMenu, canPresent: true),
                           state == .none ? .quickMenu : (state == .quickMenu ? Presentation.none : nil))
            XCTAssertEqual(state.applying(.openRightPanel(channelID: "b"), canPresent: true),
                           state == .none ? .rightPanel(channelID: "b") : nil)
            XCTAssertEqual(state.trapsFocus, presented)
        }
    }

    // MARK: - Smart Guide pages

    private let filtersPage = Presentation.favouriteFilters
    private let pickerFromTray = Presentation.tagPicker(editing: nil, origin: .tray)
    private let pickerFromPage = Presentation.tagPicker(editing: "f1", origin: .filtersPage)

    func testTrayOpensTheFiltersPageAndThePickerClosingTheTrayFirst() {
        XCTAssertEqual(Presentation.quickMenu.applying(.openFavouriteFilters, canPresent: true), filtersPage)
        XCTAssertEqual(Presentation.quickMenu.applying(.openTagPicker(editing: nil), canPresent: true), pickerFromTray)
        XCTAssertEqual(filtersPage.applying(.openTagPicker(editing: "f1"), canPresent: true), pickerFromPage)
        XCTAssertEqual(filtersPage.applying(.openTagPicker(editing: nil), canPresent: true), .tagPicker(editing: nil, origin: .filtersPage))
    }

    func testFilterPagesOpenOnlyFromTheirParents() {
        for state in allStates + [filtersPage, pickerFromTray, pickerFromPage] {
            XCTAssertEqual(state.applying(.openFavouriteFilters, canPresent: true), state == .quickMenu ? filtersPage : nil, "\(state)")
            let opensPicker = state == .quickMenu || state == filtersPage
            XCTAssertEqual(state.applying(.openTagPicker(editing: nil), canPresent: true) != nil, opensPicker, "\(state)")
        }
        XCTAssertNil(filtersPage.applying(.toggleQuickMenu, canPresent: true))
        XCTAssertNil(pickerFromTray.applying(.toggleQuickMenu, canPresent: true))
    }

    func testBackStepsBackToWhatOpenedThePage() {
        XCTAssertEqual(filtersPage.applying(.back, canPresent: true), Presentation.quickMenu)
        XCTAssertEqual(pickerFromTray.applying(.back, canPresent: true), Presentation.quickMenu, "Save, Delete and Back return to the tray")
        XCTAssertEqual(pickerFromPage.applying(.back, canPresent: true), filtersPage, "…or to the page it came from")
    }

    func testFilterPagesTrapFocusAndReturnItToTheHeading() {
        for state in [filtersPage, pickerFromTray, pickerFromPage] {
            XCTAssertTrue(state.trapsFocus)
            XCTAssertTrue(state.handlesBack)
            XCTAssertEqual(state.focusReturn, .heading)
            for event in [Event.close, .closeForSheet, .reset, .contentUnavailable] {
                XCTAssertEqual(state.applying(event, canPresent: true), Presentation.none, "\(event) in \(state)")
            }
            XCTAssertEqual(state.applying(.railOpened, canPresent: true), Presentation.rail)
            XCTAssertNil(state.applying(.openRightPanel(channelID: "a"), canPresent: true))
            XCTAssertEqual(BackAction.resolve(presentation: state, isFullScreen: false), .closePresentation)
        }
    }

    /// The UI's journeys, one event per press: the tray's Edit row, a filter (hold menu Edit or Select), Save / Delete / Back out of the picker.
    func testFilterJourneysFollowTheMockupsRemote() {
        func run(_ events: [Event], from start: Presentation = .none) -> Presentation? {
            var state = start
            for event in events {
                guard let next = state.applying(event, canPresent: true) else { return nil }
                state = next
            }
            return state
        }
        // Heading → tray → page → picker (edit) → Save (back) → page → Back → tray → Back → guide.
        XCTAssertEqual(run([.toggleQuickMenu, .openFavouriteFilters, .openTagPicker(editing: "f1")]), pickerFromPage)
        XCTAssertEqual(run([.toggleQuickMenu, .openFavouriteFilters, .openTagPicker(editing: "f1"), .back]), filtersPage)
        XCTAssertEqual(run([.toggleQuickMenu, .openFavouriteFilters, .openTagPicker(editing: "f1"), .back, .back]), .quickMenu)
        XCTAssertEqual(run([.toggleQuickMenu, .openFavouriteFilters, .back, .back]), Presentation.none)
        // The tray's New Smart Guide (no filters yet) → picker → Save returns to the tray.
        XCTAssertEqual(run([.toggleQuickMenu, .openTagPicker(editing: nil), .back]), .quickMenu)
        // New from the page, Delete from the picker (dispatched as back), then the page again.
        XCTAssertEqual(run([.toggleQuickMenu, .openFavouriteFilters, .openTagPicker(editing: nil), .back]), filtersPage)
        // Selecting a filter in the tray closes it for good; a picker cannot open another page.
        XCTAssertEqual(run([.toggleQuickMenu, .close]), Presentation.none)
        XCTAssertNil(run([.toggleQuickMenu, .openTagPicker(editing: nil), .openFavouriteFilters]))
        XCTAssertNil(run([.toggleQuickMenu, .openFavouriteFilters, .openTagPicker(editing: nil), .openTagPicker(editing: "f1")]))
    }

    /// Set Up My Channels: tray → the set-up page → Back / Apply (dispatched as back) → tray → Back → guide; nothing opens it but the tray.
    func testLineupJourneyFollowsTheMockupsRemote() {
        func run(_ events: [Event]) -> Presentation? {
            var state = Presentation.none
            for event in events {
                guard let next = state.applying(event, canPresent: true) else { return nil }
                state = next
            }
            return state
        }
        XCTAssertEqual(run([.toggleQuickMenu, .openLineup]), .lineup)
        XCTAssertEqual(run([.toggleQuickMenu, .openLineup, .back]), .quickMenu)
        XCTAssertEqual(run([.toggleQuickMenu, .openLineup, .back, .back]), Presentation.none)
        XCTAssertNil(run([.openLineup]), "not from the guide")
        XCTAssertNil(run([.toggleQuickMenu, .openFavouriteFilters, .openLineup]), "not from another page")
        XCTAssertNil(run([.toggleQuickMenu, .openLineup, .toggleQuickMenu]), "the page traps focus: the heading cannot reopen the tray")
        XCTAssertNil(run([.toggleQuickMenu, .openLineup, .openLineup]))
        for closing in [Event.close, .closeForSheet, .reset, .contentUnavailable] {
            XCTAssertEqual(run([.toggleQuickMenu, .openLineup, closing]), Presentation.none)
        }
        XCTAssertEqual(Presentation.lineup.dimming(), .recede)
        XCTAssertTrue(Presentation.lineup.trapsFocus)
        XCTAssertTrue(Presentation.lineup.handlesBack)
        XCTAssertEqual(Presentation.lineup.focusReturn, .heading)
        XCTAssertEqual(Presentation.lineup.backResult, .quickMenu)
    }

    func testTheFilterPageLeavesTheGuideLitButThePickerRecedesIt() {
        XCTAssertEqual(filtersPage.dimming(), .none)
        XCTAssertEqual(pickerFromTray.dimming(), .recede)
    }

    func testOpeningIsRefusedWhenTheScreenCannotPresent() {
        let none = Presentation.none
        XCTAssertNil(none.applying(.toggleQuickMenu, canPresent: false))
        XCTAssertNil(none.applying(.openRightPanel(channelID: "a"), canPresent: false))
        // Closing is always allowed.
        XCTAssertEqual(Presentation.quickMenu.applying(.toggleQuickMenu, canPresent: false), Presentation.none)
        XCTAssertEqual(Presentation.quickMenu.applying(.reset, canPresent: false), Presentation.none)
    }

    func testEveryPresentedStateHasABackExitThatReturnsFocusToItsAnchor() {
        for state in allStates where state.trapsFocus {
            XCTAssertEqual(state.applying(.back, canPresent: true), Presentation.none)
            XCTAssertNotNil(state.focusReturn, "\(state) must know where focus returns")
        }
    }

    func testOpeningASheetFromTheTrayClosesTheTrayFirst() {
        XCTAssertEqual(Presentation.quickMenu.applying(.closeForSheet, canPresent: true), Presentation.none)
        XCTAssertEqual(Presentation.rightPanel(channelID: "a").applying(.closeForSheet, canPresent: true), Presentation.none)
    }

    func testContentDisappearingWhilePresentedResetsTheState() {
        for state in allStates where state.trapsFocus {
            XCTAssertEqual(state.applying(.contentUnavailable, canPresent: true), Presentation.none)
        }
    }

    func testSceneTabPlaybackCatalogAndProfileChangesResetThePresentation() {
        for state in allStates where state.trapsFocus {
            XCTAssertEqual(state.applying(.reset, canPresent: false), Presentation.none)
        }
    }

    // MARK: - Back on the guide page (owner, R6: guide -> Smart Guide heading -> rail; a playing picture keeps playing)

    private typealias BackAction = LiveTVPrototypeBackAction

    // MARK: - Back inside the guide browser (owner: Back steps to the filter heading, Back again opens the main menu)

    private func browseBack(
        watch: Bool = false, restoring: Bool = false, searching: Bool = false, multiview: Bool = false, heading: Bool = true
    ) -> LiveTVPrototypeGuideBrowseBack {
        .resolve(hasPendingWatch: watch, isRestoringFocus: restoring, isSearching: searching,
                 isSelectingMultiview: multiview, headingAvailable: heading)
    }

    /// Guards the glass screen: Back on a programme used to request focus for a toolbar the glass screen never shows,
    /// so the press did nothing.
    func testBackInTheGuideStepsToTheHeadingWhenTheGlassScreenHasOne() {
        XCTAssertEqual(browseBack(), .focusHeading)
        XCTAssertEqual(browseBack(heading: false), .focusToolbar)
    }

    func testBackInTheGuideClosesWhatIsOpenBeforeLeavingForTheHeading() {
        XCTAssertEqual(browseBack(watch: true, searching: true, multiview: true), .cancelWatch)
        XCTAssertEqual(browseBack(restoring: true, searching: true), .ignore)
        XCTAssertEqual(browseBack(searching: true, multiview: true), .closeSearch)
        XCTAssertEqual(browseBack(multiview: true), .finishMultiviewSelection)
    }

    /// Guards a reported bug: Back in the guide over a playing picture took the picture full-screen. It now steps to
    /// the heading, and from the heading to the rail, without touching playback.
    func testBackInTheGuideStepsToTheHeadingAndFromTheHeadingToTheRail() {
        XCTAssertEqual(BackAction.resolve(presentation: .none, isFullScreen: false, headingAvailable: true), .focusHeading)
        XCTAssertEqual(
            BackAction.resolve(presentation: .none, isFullScreen: false, headingAvailable: true, isOnHeading: true), .shell)
        XCTAssertEqual(BackAction.resolve(presentation: .none, isFullScreen: false), .shell)
        XCTAssertEqual(BackAction.resolve(presentation: .rail, isFullScreen: false, headingAvailable: true), .shell)
    }

    func testBackOnFocusedRowReachesHeadingWhileLoadingWithoutPlate() {
        func action(focused: Bool, plate: Bool, blocked: Bool = false) -> BackAction {
            let available = BackAction.canReachHeading(
                guideFocused: focused, hasPlate: plate, holdingEntryFocus: true, blocked: blocked)
            return BackAction.resolve(presentation: .none, isFullScreen: false, headingAvailable: available)
        }
        XCTAssertEqual(action(focused: true, plate: false), .focusHeading)
        XCTAssertEqual(action(focused: true, plate: true), .focusHeading)
        XCTAssertEqual(action(focused: false, plate: true), .shell)
        XCTAssertEqual(action(focused: true, plate: false, blocked: true), .shell)
    }

    func testBackCancelsOnlyAWatchStillWaitingForItsFirstFrame() {
        XCTAssertEqual(
            BackAction.resolve(presentation: .none, isStartingWatch: true, isFullScreen: false, headingAvailable: true),
            .cancelStartingWatch)
        XCTAssertEqual(BackAction.resolve(presentation: .quickMenu, isStartingWatch: true, isFullScreen: false), .closePresentation)
    }

    /// One Back closes the top panel only: it steps to what opened it (or to nothing), never past it, and the quick menu returns
    /// focus to the heading that opened it. The sidebar is the shell's, reached only by a later press (`TVBackConsumption`).
    func testOneBackClosesOnlyTheTopPanelForEveryPanel() {
        let panels: [Presentation] = [
            .quickMenu, .favouriteFilters, .lineup, .rightPanel(channelID: "a"),
            .tagPicker(editing: nil, origin: .tray), .tagPicker(editing: "f", origin: .filtersPage),
        ]
        for panel in panels {
            XCTAssertTrue(panel.handlesBack, "\(panel)")
            let next = panel.applying(.back, canPresent: true)
            XCTAssertEqual(next, panel.backResult, "\(panel)")
            XCTAssertNotEqual(next, .rail, "\(panel)")
        }
        XCTAssertEqual(Presentation.quickMenu.applying(.back, canPresent: true), Presentation.none)
        XCTAssertEqual(Presentation.quickMenu.focusReturn, .heading)
        XCTAssertEqual(Presentation.favouriteFilters.applying(.back, canPresent: true), .quickMenu)
        XCTAssertEqual(Presentation.lineup.applying(.back, canPresent: true), .quickMenu)
        XCTAssertEqual(Presentation.tagPicker(editing: nil, origin: .tray).applying(.back, canPresent: true), .quickMenu)
    }

    func testBackClosesAnOpenPresentationBeforeAnythingElseWhetherOrNotPlaying() {
        for state in allStates where state.handlesBack {
            for isStartingWatch in [true, false] {
                XCTAssertEqual(
                    BackAction.resolve(presentation: state, isStartingWatch: isStartingWatch, isFullScreen: false,
                                       headingAvailable: true),
                    .closePresentation, "\(state) starting=\(isStartingWatch)")
            }
        }
    }

    func testBackFromTheRailWhileAWatchStartsGoesToTheShell() {
        XCTAssertEqual(BackAction.resolve(presentation: .rail, isStartingWatch: true, isFullScreen: false), .shell)
    }

    func testBackInFullScreenVideoBelongsToThePlayer() {
        for state in allStates {
            XCTAssertEqual(BackAction.resolve(presentation: state, isStartingWatch: true, isFullScreen: true), .player)
        }
    }

    func testEveryStateHasExactlyOneBackAction() {
        for state in allStates {
            for isStartingWatch in [true, false] {
                for isFullScreen in [true, false] {
                    let action = BackAction.resolve(
                        presentation: state, isStartingWatch: isStartingWatch, isFullScreen: isFullScreen, headingAvailable: true)
                    XCTAssertEqual(action == .closePresentation, state.handlesBack && !isFullScreen,
                                   "\(state) \(isStartingWatch) \(isFullScreen)")
                    XCTAssertEqual(action.handledByGuide, action == .closeSearch || action == .closePresentation
                                   || action == .cancelStartingWatch || action == .focusHeading)
                }
            }
        }
    }

    // MARK: - Rail (the shell's expanded rail, mirrored by the page)

    func testBackOpensTheRailAndAnyFocusExitFromItClearsStateAndDimming() {
        var state = Presentation.none
        state = state.applying(.railOpened, canPresent: true) ?? state
        XCTAssertEqual(state, .rail)
        XCTAssertEqual(state.dimming(), .recede)
        XCTAssertFalse(state.trapsFocus, "Focus is in the rail, so the page must not trap it")
        // →, selecting Live TV again or focus entering content all collapse the rail.
        state = state.applying(.railClosed, canPresent: true) ?? state
        XCTAssertEqual(state, .none)
        XCTAssertEqual(state.dimming(), .none)
    }

    func testBackFromTheRailIsTheShellsAndGoesHome() {
        XCTAssertFalse(Presentation.rail.handlesBack, "Back from the rail is the shell's: it goes Home")
        XCTAssertNil(Presentation.rail.applying(.back, canPresent: true))
    }

    func testOpeningTheRailClosesAPresentationItLeft() {
        for state in allStates where state.trapsFocus {
            XCTAssertEqual(state.applying(.railOpened, canPresent: true), Presentation.rail)
            XCTAssertEqual(Presentation.rail.applying(.railClosed, canPresent: true), Presentation.none)
        }
    }

    func testNothingOpensWhileTheRailIsOpenAndReopeningIsANoOp() {
        let rail = Presentation.rail
        XCTAssertNil(rail.applying(.toggleQuickMenu, canPresent: true))
        XCTAssertNil(rail.applying(.openRightPanel(channelID: "a"), canPresent: true))
        XCTAssertNil(rail.applying(.railOpened, canPresent: true))
        XCTAssertNil(Presentation.none.applying(.railClosed, canPresent: true))
    }

    // MARK: Select / Back are never silently stuck

    /// Open the channel panel, Back, then Select on the plate opens it again.
    func testPanelBackThenPlateSelectOpensThePanelAgain() {
        var state = LiveTVPrototypeGlassPresentation.none
        state = state.applying(.openRightPanel(channelID: "a"), canPresent: true) ?? state
        XCTAssertEqual(state, .rightPanel(channelID: "a"))
        state = state.applying(.back, canPresent: true) ?? state
        XCTAssertEqual(state, .none)
        XCTAssertEqual(state.applying(.openRightPanel(channelID: "a"), canPresent: true), .rightPanel(channelID: "a"))
    }

    /// A rail the shell no longer shows must not refuse Select on a plate: reconciling drops it.
    func testStaleRailIsDroppedSoPlateSelectOpensAfterReturningFromTheSidebar() {
        let stuck = LiveTVPrototypeGlassPresentation.rail
        XCTAssertNil(stuck.applying(.openRightPanel(channelID: "a"), canPresent: true), "the validating table refuses it")
        XCTAssertEqual(stuck.dropReason(of: .openRightPanel(channelID: "a"), canPresent: true), "rail-open")
        let live = stuck.reconciled(railIsExpanded: false)
        XCTAssertEqual(live, .none)
        XCTAssertEqual(live.applying(.openRightPanel(channelID: "a"), canPresent: true), .rightPanel(channelID: "a"))
        XCTAssertEqual(stuck.reconciled(railIsExpanded: true), .rail, "a rail that is open stays")
    }

    /// While a sheet, picture or multiview owns the screen the open is refused, and the reason says why.
    func testRefusedOpenNamesItsReason() {
        XCTAssertNil(LiveTVPrototypeGlassPresentation.none.applying(.openRightPanel(channelID: "a"), canPresent: false))
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.none.dropReason(of: .openRightPanel(channelID: "a"), canPresent: false), "cannot-present")
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.quickMenu.dropReason(of: .openRightPanel(channelID: "a"), canPresent: true), "another-presentation-open")
        XCTAssertNil(LiveTVPrototypeGlassPresentation.none.dropReason(of: .reset, canPresent: true), "resetting nothing is quiet")
    }

    /// Guide import: a reset of nothing leaves a following Select working; a panel opened during the import survives a quiet reset.
    func testImportResetBetweenOpenAndSelectLeavesPlateSelectWorking() {
        var state = LiveTVPrototypeGlassPresentation.none
        state = state.applying(.reset, canPresent: true) ?? state
        XCTAssertEqual(state.applying(.openRightPanel(channelID: "a"), canPresent: true), .rightPanel(channelID: "a"))
    }

    /// Set Up My Channels, one Back at a time: the first closes only that panel and shows the tray, the second closes the tray to the
    /// guide. The rail never opens in between, and no step is dropped.
    func testSetUpMyChannelsBackChainClosesOnePanelPerPress() {
        var state = Presentation.none
        func step(_ event: LiveTVPrototypeGlassEvent, _ expected: Presentation, line: UInt = #line) {
            let next = state.applying(event, canPresent: true)
            XCTAssertEqual(next, expected, line: line)
            state = next ?? state
            XCTAssertNotEqual(state, .rail, line: line)
        }
        step(.toggleQuickMenu, .quickMenu)
        step(.openLineup, .lineup)
        step(.back, .quickMenu)
        step(.back, .none)
        XCTAssertNil(Presentation.none.applying(.back, canPresent: true), "a Back with no panel is the shell's, not a panel's")
        XCTAssertFalse(Presentation.none.trapsFocus)
    }

    /// Back and Apply from Set Up My Channels, the tag picker, Search and a deleted filter return to the list with focus on the row
    /// that opened them.
    func testListReturnsFocusToTheRowThatOpenedAPage() {
        typealias List = LiveTVFilterList
        XCTAssertEqual(List.returnFocusID(afterOpening: .myChannels), "all")
        XCTAssertEqual(List.returnFocusID(afterOpening: .filter("f1")), "filter:f1")
        XCTAssertEqual(List.returnFocusID(afterOpening: .newFilter), "newFilter")
        XCTAssertEqual(List.returnFocusID(afterOpening: .search), "search")
    }

    /// Regression: pressing Back/Escape while Search is open must close Search, never expand a background channel to fullscreen.
    func testBackWhileSearchingClosesSearchInsteadOfShowingFullScreenVideo() {
        for state in allStates {
            for isStartingWatch in [true, false] {
                let action = BackAction.resolve(
                    presentation: state, isStartingWatch: isStartingWatch, isFullScreen: false, isSearching: true
                )
                XCTAssertEqual(action, .closeSearch, "\(state) starting=\(isStartingWatch)")
                XCTAssertTrue(action.handledByGuide)
            }
            XCTAssertEqual(
                BackAction.resolve(presentation: state, isFullScreen: true, isSearching: true),
                .player
            )
        }
    }

    /// Regression: Smart Guide (.quickMenu) -> Search -> Escape returns to Smart Guide focused on Search,
    /// and a second Escape closes Smart Guide to the guide (never expanding background playback on the first press).
    func testSearchOpenedFromFavouriteFilterReturnsToQuickMenuFocusedOnSearch() {
        XCTAssertEqual(
            LiveTVSearchCloseDestination.resolve(openedFromQuickMenu: true, canPresentQuickMenu: true),
            .quickMenu(focusEntryID: LiveTVFilterListRow.search.entryID)
        )
        XCTAssertEqual(
            LiveTVSearchCloseDestination.resolve(openedFromQuickMenu: false, canPresentQuickMenu: true),
            .guide
        )
        XCTAssertEqual(
            LiveTVSearchCloseDestination.resolve(openedFromQuickMenu: true, canPresentQuickMenu: false),
            .guide
        )

        var state = Presentation.none
        // Open Smart Guide list
        state = state.applying(.toggleQuickMenu, canPresent: true) ?? state
        XCTAssertEqual(state, .quickMenu)
        // Choose Search: list closes for inline Search
        state = state.applying(.closeForSheet, canPresent: true) ?? state
        XCTAssertEqual(state, .none)
        // Press Back/Escape while Search is active over background playback: closes Search, not fullscreen video
        XCTAssertEqual(
            BackAction.resolve(presentation: state, isFullScreen: false, isSearching: true),
            .closeSearch
        )
        // Closing Search reopens Smart Guide focused on Search
        guard case let .quickMenu(focusID) = LiveTVSearchCloseDestination.resolve(
            openedFromQuickMenu: true, canPresentQuickMenu: true
        ) else {
            return XCTFail("Expected Search opened from Smart Guide to return to quickMenu")
        }
        XCTAssertEqual(focusID, "search")
        state = state.applying(.toggleQuickMenu, canPresent: true) ?? state
        XCTAssertEqual(state, .quickMenu)
        // A second Back/Escape closes Smart Guide cleanly
        XCTAssertEqual(
            BackAction.resolve(presentation: state, isFullScreen: false, isSearching: false),
            .closePresentation
        )
        state = state.applying(.back, canPresent: true) ?? state
        XCTAssertEqual(state, .none)
    }

    // MARK: Filter list: options and move (L6, O1, O2, M1, M2)

    func testHoldOnAListRowOpensItsOptionsAndBackReturnsToTheList() {
        let options = Presentation.filterOptions(rowID: "filter:f1")
        XCTAssertEqual(Presentation.quickMenu.applying(.openFilterOptions(rowID: "filter:f1"), canPresent: true), options, "L6")
        XCTAssertEqual(options.applying(.back, canPresent: true), .quickMenu, "O2 Back or Left returns to the list")
        XCTAssertTrue(options.showsFilterList)
        XCTAssertTrue(options.trapsFocus)
        XCTAssertEqual(options.focusReturn, .heading)
        XCTAssertEqual(options.dimming(), .deep)
    }

    func testOptionsOpenOnlyFromTheList() {
        for state in [Presentation.none, .rail, .favouriteFilters, .lineup, .rightPanel(channelID: "a"),
                      .tagPicker(editing: nil, origin: .tray),
                      .filterOptions(rowID: "filter:f1"), .filterMove(rowID: "filter:f1")] {
            XCTAssertNil(state.applying(.openFilterOptions(rowID: "filter:f1"), canPresent: true), "\(state)")
        }
    }

    func testMoveStartsFromTheOptionsAndEveryEndReturnsToTheList() {
        let options = Presentation.filterOptions(rowID: "filter:f1")
        let moving = Presentation.filterMove(rowID: "filter:f1")
        XCTAssertEqual(options.applying(.beginFilterMove, canPresent: true), moving, "O1 Move")
        XCTAssertNil(Presentation.quickMenu.applying(.beginFilterMove, canPresent: true))
        XCTAssertNil(moving.applying(.beginFilterMove, canPresent: true))
        XCTAssertEqual(moving.applying(.back, canPresent: true), .quickMenu, "M2 Back, Select, Hold and Left end move mode")
        XCTAssertTrue(moving.showsFilterList)
        XCTAssertEqual(moving.focusReturn, .heading)
    }

    func testOptionsOfMyChannelsOpenTheLineupAndAFilterEditsInTheTagPicker() {
        let options = Presentation.filterOptions(rowID: "all")
        XCTAssertEqual(options.applying(.openLineup, canPresent: true), .lineup, "O1 Set Up My Channels")
        XCTAssertEqual(Presentation.lineup.applying(.back, canPresent: true), .quickMenu)
        XCTAssertEqual(options.applying(.openTagPicker(editing: "f1"), canPresent: true), .tagPicker(editing: "f1", origin: .tray), "O1 Edit")
        XCTAssertEqual(Presentation.tagPicker(editing: "f1", origin: .tray).applying(.back, canPresent: true), .quickMenu)
        XCTAssertNil(Presentation.filterMove(rowID: "all").applying(.openLineup, canPresent: true), "no page opens from move mode")
        XCTAssertNil(Presentation.filterMove(rowID: "f").applying(.openTagPicker(editing: nil), canPresent: true))
    }

    func testListOptionsAndMoveCloseLikeTheListAndBackClosesInSteps() {
        for state in [Presentation.filterOptions(rowID: "x"), .filterMove(rowID: "x")] {
            for closing in [LiveTVPrototypeGlassEvent.close, .closeForSheet, .reset] {
                XCTAssertEqual(state.applying(closing, canPresent: true), Presentation.none, "\(state) \(closing)")
            }
            XCTAssertNil(state.applying(.toggleQuickMenu, canPresent: true), "the list's heading cannot be toggled underneath")
            XCTAssertNil(state.applying(.openRightPanel(channelID: "a"), canPresent: true))
            XCTAssertTrue(state.handlesBack)
            XCTAssertTrue(state.showsFilterList)
        }
        var state = Presentation.none
        for event in [Event.toggleQuickMenu, .openFilterOptions(rowID: "filter:f1"), .beginFilterMove, .back, .back] {
            state = state.applying(event, canPresent: true) ?? state
        }
        XCTAssertEqual(state, Presentation.none, "list, options, move, then Back to the list, then Back to the guide")
    }

    /// Over a playing picture the tray leaves only the picture and the popup; the guide's own pages are below.
    func testGuideChromeHidesOnlyForTrayAndPanelOverPlayback() {
        XCTAssertFalse(Presentation.quickMenu.showsGuideChrome(isPlaying: true))
        XCTAssertTrue(Presentation.quickMenu.showsGuideChrome(isPlaying: false))
        XCTAssertFalse(Presentation.rightPanel(channelID: "a").showsGuideChrome(isPlaying: true))
        XCTAssertTrue(Presentation.rightPanel(channelID: "a").showsGuideChrome(isPlaying: false))
        XCTAssertTrue(Presentation.none.showsGuideChrome(isPlaying: true))
        XCTAssertTrue(Presentation.rail.showsGuideChrome(isPlaying: true))
        // Multiview is never "playing behind the guide", so it reads as not playing and keeps its chrome.
        XCTAssertTrue(Presentation.quickMenu.showsGuideChrome(isPlaying: false))
    }

    /// The shell sidebar hides exactly when the guide chrome does (popup over playback), and never otherwise.
    func testSidebarHidesExactlyWhenGuideChromeDoes() {
        let all: [Presentation] = [.none, .rail, .quickMenu, .rightPanel(channelID: "a"),
                                   .lineup, .favouriteFilters, .tagPicker(editing: nil, origin: .tray)]
        for presentation in all {
            for playing in [true, false] {
                XCTAssertEqual(presentation.hidesAppSidebar(isPlaying: playing), !presentation.showsGuideChrome(isPlaying: playing))
            }
        }
        XCTAssertTrue(Presentation.quickMenu.hidesAppSidebar(isPlaying: true))
        XCTAssertFalse(Presentation.quickMenu.hidesAppSidebar(isPlaying: false))
        XCTAssertFalse(Presentation.none.hidesAppSidebar(isPlaying: true))
        XCTAssertFalse(Presentation.rail.hidesAppSidebar(isPlaying: true))
    }

    /// Watch from the guide keeps the guide up until the channel's first frame is on screen, so the full-screen
    /// player never stands empty and black while a stream starts; after that the player's own channel changes
    /// do not bring the guide back.
    func testWatchShowsTheGuideUntilTheChannelsFirstFrame() {
        let channel = UUID(), next = UUID()
        func holds(expanded: Bool = true, multiview: Bool = false, revealed: Bool = false,
                   current: UUID? = channel, framed: UUID? = nil) -> Bool {
            LiveTVFirstFrameHold.holdsGuide(
                isExpanded: expanded, isMultiview: multiview, playerRevealed: revealed,
                preparationID: current, framedPreparationID: framed)
        }
        // Watch pressed, stream connecting: the guide stays.
        XCTAssertTrue(holds())
        XCTAssertTrue(holds(current: nil))
        // The previous channel's picture does not count for the new one.
        XCTAssertTrue(holds(current: next, framed: channel))
        // First frame on screen: the player takes over.
        XCTAssertFalse(holds(framed: channel))
        // Already shown full screen: a channel change there waits in the player, not the guide.
        XCTAssertFalse(holds(revealed: true, current: next, framed: channel))
        // Nothing asked for full screen, or multiview owns the picture.
        XCTAssertFalse(holds(expanded: false))
        XCTAssertFalse(holds(multiview: true))
    }

    /// The rule for the guide's own pages: the Smart Guides page, the filter editor (new and edit, from the tray or the
    /// page) and Set Up My Channels leave only themselves and the playing picture, or the plain background when nothing plays. No
    /// guide, hero, heading or app menu, whether or not something is playing.
    func testFilterPagesEditorAndLineupShowOnlyThemselves() {
        let pages: [Presentation] = [
            .favouriteFilters, .lineup,
            .tagPicker(editing: nil, origin: .tray), .tagPicker(editing: nil, origin: .filtersPage),
            .tagPicker(editing: "f", origin: .tray), .tagPicker(editing: "f", origin: .filtersPage)
        ]
        for page in pages {
            for playing in [true, false] {
                XCTAssertFalse(page.showsGuideChrome(isPlaying: playing), "\(page) playing=\(playing) still draws the guide chrome")
                XCTAssertTrue(page.hidesAppSidebar(isPlaying: playing), "\(page) playing=\(playing) keeps the app menu")
                XCTAssertTrue(page.trapsFocus, "\(page) lets focus reach the hidden guide")
            }
        }
    }
}
