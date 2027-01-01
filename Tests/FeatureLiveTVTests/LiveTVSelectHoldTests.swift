#if os(tvOS)
import FeatureLiveTVCore
import SwiftUI
import UIKit
import XCTest
@testable import CoreModels
@testable import FeatureLiveTV

/// Holding Select anywhere on the Live TV page opens the Smart Guide list.
@MainActor
final class LiveTVSelectHoldTests: XCTestCase {
    private typealias Presentation = LiveTVPrototypeGlassPresentation
    private typealias Conditions = LiveTVSelectHold.Conditions

    private let everyPresentation: [Presentation] = [
        .none, .rail, .quickMenu, .filterOptions(rowID: "filter:f1"), .filterMove(rowID: "filter:f1"), .favouriteFilters,
        .tagPicker(editing: nil, origin: .tray), .lineup, .rightPanel(channelID: "a"),
        .reminderSetup(channelID: "a", programID: "p", origin: .guide)
    ]

    // MARK: Where a hold opens the list

    func testAHoldOpensTheListFromTheGuideAndTheInfoPanelOnly() {
        for presentation in everyPresentation {
            let opens = presentation == .none || presentation == .rightPanel(channelID: "a")
            XCTAssertEqual(
                LiveTVSelectHold.resolve(Conditions(), presentation: presentation), opens ? .opensSmartGuide : .ignored, "\(presentation)")
            XCTAssertEqual(presentation.applying(.holdSelect, canPresent: true), opens ? .quickMenu : nil, "\(presentation)")
            XCTAssertNil(presentation.applying(.holdSelect, canPresent: false), "\(presentation)")
        }
    }

    func testFullScreenIsLeftAlone() {
        for presentation in everyPresentation {
            XCTAssertEqual(LiveTVSelectHold.resolve(Conditions(isFullScreen: true), presentation: presentation), .ignored)
            XCTAssertEqual(LiveTVSelectHold.resolve(Conditions(isFullScreen: true, isBusy: true), presentation: presentation), .ignored)
        }
    }

    func testSheetsAlertsLoadingAndErrorScreensAreLeftAlone() {
        XCTAssertEqual(LiveTVSelectHold.resolve(Conditions(isCovered: true), presentation: .none), .ignored)
        XCTAssertEqual(LiveTVSelectHold.resolve(Conditions(showsGuide: false), presentation: .none), .ignored)
    }

    func testSearchGivesTheHoldToTheKeyboardAndTheListToTheResults() {
        XCTAssertEqual(LiveTVSelectHold.resolve(Conditions(isSearching: true), presentation: .none), .ignored)
        XCTAssertEqual(
            LiveTVSelectHold.resolve(Conditions(isSearching: true, searchResultsHaveFocus: true), presentation: .none), .opensSmartGuide)
        XCTAssertEqual(
            LiveTVSelectHold.resolve(Conditions(isSearching: true), presentation: .rightPanel(channelID: "a")), .opensSmartGuide)
    }

    func testAHoldThatCannotOpenTheListYetIsSpentAndNotASelect() {
        XCTAssertEqual(LiveTVSelectHold.resolve(Conditions(isBusy: true), presentation: .none), .spendsPress)
    }

    // MARK: Back

    func testBackReturnsToWhereTheHoldWasMade() {
        typealias Return = LiveTVSelectHold.Return
        for item in LiveTVMenuRowItem.allCases {
            XCTAssertEqual(Return.resolve(presentation: .none, guideHasFocus: false, menuRowFocus: item, isSearching: false), .menuRow(item))
        }
        XCTAssertEqual(Return.resolve(presentation: .none, guideHasFocus: true, menuRowFocus: nil, isSearching: false), .guideItem)
        XCTAssertEqual(Return.resolve(presentation: .none, guideHasFocus: true, menuRowFocus: nil, isSearching: true), .searchResults)
        XCTAssertEqual(
            Return.resolve(presentation: .rightPanel(channelID: "a"), guideHasFocus: false, menuRowFocus: .info, isSearching: false),
            .infoPanel(channelID: "a"))
        XCTAssertEqual(
            Return.resolve(presentation: .none, guideHasFocus: true, menuRowFocus: .watch, isSearching: false), .guideItem,
            "the row still remembers the button Down was pressed on")
    }

    func testTheInfoPanelComesBackOnlyFromTheList() {
        for presentation in everyPresentation {
            XCTAssertEqual(
                presentation.applying(.returnToRightPanel(channelID: "a"), canPresent: true),
                presentation == .quickMenu ? .rightPanel(channelID: "a") : nil, "\(presentation)")
        }
    }

    func testTheReturnIsKeptThroughThePagesOfTheListAndNoFurther() {
        for presentation in everyPresentation {
            let keeps: Bool = switch presentation {
            case .quickMenu, .filterOptions, .filterMove, .favouriteFilters, .tagPicker, .lineup: true
            case .none, .rail, .rightPanel, .reminderSetup: false
            }
            XCTAssertEqual(presentation.isSmartGuideList, keeps, "\(presentation)")
        }
    }

    // MARK: The press

    private func makeInput(
        _ outcome: @escaping () -> LiveTVSelectHold, open: @escaping () -> Void = {}
    ) throws -> (UIWindow, LiveTVSelectHoldInput.AnchorView, LiveTVSelectHoldInput.HoldRecognizer) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1_920, height: 1_080))
        window.rootViewController = UIViewController()
        let view = LiveTVSelectHoldInput.AnchorView()
        view.resolve = outcome
        view.open = open
        window.addSubview(view)
        return (window, view, try XCTUnwrap(view.recognizer))
    }

    func testAShortPressIsNeitherDelayedNorConsumedAndOnlySelectIsWatched() throws {
        let (window, view, recognizer) = try makeInput({ .opensSmartGuide })
        XCTAssertTrue(window.gestureRecognizers?.contains(recognizer) == true, "one recogniser for the whole page")
        XCTAssertEqual(recognizer.minimumPressDuration, 0.45)
        XCTAssertEqual(recognizer.allowedPressTypes, [NSNumber(value: UIPress.PressType.select.rawValue)])
        XCTAssertTrue(recognizer.allowedTouchTypes.isEmpty, "a resting thumb is not a hold")
        XCTAssertFalse(recognizer.delaysTouchesBegan)
        XCTAssertFalse(recognizer.delaysTouchesEnded)
        view.removeFromSuperview()
        XCTAssertFalse(window.gestureRecognizers?.contains(recognizer) == true, "gone with the page")
    }

    func testARecognisedHoldCancelsThePressForEverythingElse() throws {
        let (_, _, recognizer) = try makeInput({ .opensSmartGuide })
        XCTAssertTrue(recognizer.cancelsTouchesInView, "the focused cell gets a cancel, not a release")
        XCTAssertTrue(recognizer.canPrevent(UITapGestureRecognizer()))
        XCTAssertFalse(recognizer.canBePrevented(by: UITapGestureRecognizer()), "the press that wakes a faded guide can go on to be a hold")
    }

    /// A SwiftUI button's recogniser has begun by the time the hold is recognised, so it is cancelled, not prevented.
    func testAHoldCancelsTheRecognisersThatAlreadyFollowThePress() throws {
        final class Following: UIGestureRecognizer {
            var cancels = 0
            override var isEnabled: Bool { didSet { if !isEnabled { cancels += 1 } } }
        }
        let (window, _, own) = try makeInput({ .opensSmartGuide })
        let button = Following(), onWindow = Following(), off = Following()
        let host = UIView()
        host.addGestureRecognizer(button)
        host.addGestureRecognizer(off)
        off.isEnabled = false
        window.addGestureRecognizer(onWindow)
        LiveTVSelectHoldInput.AnchorView.cancel([own, button, onWindow, off], except: own)
        XCTAssertEqual(button.cancels, 1)
        XCTAssertTrue(button.isEnabled, "ready for the next press")
        XCTAssertEqual(onWindow.cancels, 0, "the page's own window recognisers go on")
        XCTAssertFalse(off.isEnabled, "one that was off stays off")
        XCTAssertTrue(own.isEnabled)
    }

    func testAnIgnoredPressNeverReachesTheRecogniser() throws {
        var outcome = LiveTVSelectHold.ignored
        let (window, view, recognizer) = try makeInput({ outcome })
        XCTAssertFalse(view.gestureRecognizer(recognizer, shouldReceive: UIPress()))
        for owned in [LiveTVSelectHold.opensSmartGuide, .spendsPress] {
            outcome = owned
            XCTAssertTrue(view.gestureRecognizer(recognizer, shouldReceive: UIPress()))
            XCTAssertTrue(view.gestureRecognizerShouldBegin(recognizer))
        }
        // Full screen took over while the button was down.
        outcome = .ignored
        XCTAssertFalse(view.gestureRecognizerShouldBegin(recognizer))
        window.isHidden = true
    }

    // MARK: What the old channel menu offered

    func testWatchFromStartAndGuideTimeAreInTheInfoPanel() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func channel(replay: LiveTVReplayAvailability?) -> LiveTVChannel {
            LiveTVChannel(
                id: "a", number: 1, name: "Harbor News", category: "News", symbol: "tv", accent: 0, source: .iptv, tagline: "",
                replayAvailability: replay)
        }
        func program(from start: TimeInterval) -> LiveTVProgram {
            LiveTVProgram(
                id: "p", channelID: "a", title: "Morning", subtitle: "",
                start: now.addingTimeInterval(start), end: now.addingTimeInterval(start + 3_600))
        }
        typealias Content = LiveTVGlassChannelPanelContent
        let recorded = channel(replay: try XCTUnwrap(LiveTVReplayAvailability(retentionDays: 3)))
        XCTAssertTrue(Content.canWatchFromStart(channel: recorded, headline: program(from: -600), now: now))
        XCTAssertFalse(Content.canWatchFromStart(channel: recorded, headline: program(from: 600), now: now), "not on yet")
        XCTAssertFalse(Content.canWatchFromStart(channel: recorded, headline: nil, now: now))
        XCTAssertFalse(Content.canWatchFromStart(channel: channel(replay: nil), headline: program(from: -600), now: now))
        XCTAssertTrue(Content.offersGuideTime(channel: recorded, isSearching: false))
        XCTAssertFalse(Content.offersGuideTime(channel: recorded, isSearching: true))
        XCTAssertFalse(Content.offersGuideTime(channel: channel(replay: nil), isSearching: false))
    }

    func testTheInfoPanelMakesRoomForTheRecordingButtons() {
        typealias Layout = LiveTVGlassChannelPanelLayout
        XCTAssertEqual(
            Layout.reservedHeight(.init(titleLines: 1, hasReplayActions: true)), Layout.reservedHeight(.init(titleLines: 1)) + 76)
    }
}
#endif
