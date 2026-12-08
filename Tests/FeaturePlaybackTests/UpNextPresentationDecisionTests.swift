#if canImport(AVFoundation)
import CoreModels
import SwiftUI
import XCTest

@testable import FeaturePlayback

/// Pins the Up Next card's per-mode presentation policy — the binge auto-advance
/// timing and the grace-window passive-present that must never hijack a seek.
final class UpNextPresentationDecisionTests: XCTestCase {
    @MainActor
    func testOnlyTerminalCreditsOwnUpNextAndSkipPreferencesRemainIntact() {
        let controls = PlayerControlsModel()
        controls.duration = 300
        controls.upNextCard.info = UpNextInfo(
            episode: .init(id: "next", title: "Next", kind: .episode),
            showName: Text(verbatim: "Show"), metaLine: nil, thumbnailURLs: [], blurThumbnail: false
        )
        controls.skipSegments.segments = [
            .init(id: "first", kind: .credits, start: 100, end: 200),
            .init(id: "last", kind: .credits, start: 250, end: 300)
        ]
        for mode in SkipIntrosMode.allCases {
            controls.skipModes = SkipMarkerModes(base: mode)
            controls.currentSeconds = 120
            XCTAssertFalse(controls.upNextActive)
            XCTAssertFalse(controls.creditsOwnedByUpNext)
            XCTAssertEqual(controls.skipMode, mode)
            XCTAssertEqual(controls.skipButtonVisible, mode == .on || mode == .autoDelay)
            controls.currentSeconds = 225
            XCTAssertFalse(controls.upNextActive)
            XCTAssertNil(controls.activeSkipSegment)
            controls.currentSeconds = 260
            XCTAssertTrue(controls.upNextActive, "Up Next can return for actual final credits.")
        }
        controls.skipSegments.segments = [.init(kind: .credits, start: 100, end: 296)]
        controls.currentSeconds = 120
        XCTAssertFalse(controls.upNextActive, "Four unmarked seconds are not proof of empty padding.")
        controls.currentSeconds = 298
        XCTAssertFalse(controls.upNextActive, "The time fallback must not cover an unmarked scene.")
        controls.duration = 0
        controls.currentSeconds = 120
        XCTAssertFalse(controls.creditsOwnedByUpNext, "Unknown duration cannot prove terminal credits.")
    }


    @MainActor
    func testAlwaysShowOpensAtLastCreditsOrLeadTimeWhicheverComesFirst() {
        let controls = PlayerControlsModel()
        controls.duration = 300
        controls.upNextCard.leadSeconds = 30
        controls.upNextCard.info = UpNextInfo(
            episode: .init(id: "next", title: "Next", kind: .episode),
            showName: Text(verbatim: "Show"), metaLine: nil, thumbnailURLs: [], blurThumbnail: false
        )
        controls.skipModes = SkipMarkerModes(base: .on)
        // Credits stop four seconds short of EOF: withheld by default.
        controls.skipSegments.segments = [
            .init(id: "first", kind: .credits, start: 100, end: 150),
            .init(id: "last", kind: .credits, start: 200, end: 296)
        ]
        controls.currentSeconds = 210
        XCTAssertFalse(controls.upNextActive)
        XCTAssertTrue(controls.skipButtonVisible)

        controls.upNextCard.alwaysShow = true
        controls.currentSeconds = 120
        XCTAssertFalse(controls.upNextActive, "An earlier credits window keeps its Skip Credits behavior.")
        XCTAssertTrue(controls.skipButtonVisible)
        controls.currentSeconds = 210
        XCTAssertTrue(controls.upNextActive, "The last credits marker opens the window.")
        XCTAssertTrue(controls.creditsOwnedByUpNext)
        XCTAssertFalse(controls.skipButtonVisible)
        controls.currentSeconds = 298
        XCTAssertTrue(controls.upNextActive, "The unmarked tail stays covered.")

        // Advancing keeps the credits: Skip Credits must not flash before the next episode.
        controls.currentSeconds = 210
        controls.upNextCard.disposition = .advancing
        XCTAssertFalse(controls.upNextActive)
        XCTAssertTrue(controls.creditsOwnedByUpNext)
        XCTAssertFalse(controls.skipButtonVisible)
        controls.upNextCard.disposition = .available

        // Dismissing the card hands the last credits back to Skip Credits.
        controls.upNextCard.dismissed = true
        XCTAssertFalse(controls.upNextActive)
        XCTAssertFalse(controls.creditsOwnedByUpNext)
        XCTAssertTrue(controls.skipButtonVisible)
        controls.upNextCard.dismissed = false

        // A deliberate deep seek into the last credits is respected.
        controls.skipSegments.seekLanding = SkipSeekLanding(segmentID: "last", isWithinGrace: false)
        XCTAssertFalse(controls.upNextActive)
        controls.skipSegments.seekLanding = SkipSeekLanding(segmentID: "last", isWithinGrace: true)
        XCTAssertTrue(controls.upNextActive, "A grace-window landing still offers the card.")
        controls.skipSegments.seekLanding = nil

        // A deep seek into the last credits is respected even inside the lead time.
        controls.currentSeconds = 285
        controls.skipSegments.seekLanding = SkipSeekLanding(segmentID: "last", isWithinGrace: false)
        XCTAssertFalse(controls.upNextActive)
        controls.skipSegments.seekLanding = nil

        // Lead time wins when it comes before the last credits marker.
        controls.skipSegments.segments = [.init(id: "late", kind: .credits, start: 290, end: 296)]
        controls.currentSeconds = 275
        XCTAssertTrue(controls.upNextActive)

        // No credits marker at all: lead time only.
        controls.skipSegments.segments = []
        controls.currentSeconds = 260
        XCTAssertFalse(controls.upNextActive)
        controls.currentSeconds = 275
        XCTAssertTrue(controls.upNextActive)

        controls.upNextCard.dismissed = true
        XCTAssertFalse(controls.upNextActive, "A dismissed card stays dismissed.")
        controls.upNextCard.dismissed = false
        controls.upNextCard.info = nil
        XCTAssertFalse(controls.upNextActive, "Movies and final episodes never get the card.")
    }

    @MainActor
    func testWholeSecondCreditsRecognizeFractionalEOFUnlessContentFollows() {
        let controls = PlayerControlsModel()
        controls.upNextCard.info = UpNextInfo(
            episode: .init(id: "next", title: "Next", kind: .episode),
            showName: Text(verbatim: "Show"), metaLine: nil, thumbnailURLs: [], blurThumbnail: false
        )
        controls.skipModes = SkipMarkerModes(base: .on)
        let credits = MediaSegment(kind: .credits, start: 850, end: 900)
        controls.skipSegments.segments = [credits]
        controls.currentSeconds = 860
        XCTAssertFalse(controls.upNextActive)
        controls.duration = 900.792
        XCTAssertTrue(controls.upNextActive)
        XCTAssertFalse(controls.skipButtonVisible)
        controls.duration = 901
        XCTAssertFalse(controls.upNextActive)
        controls.duration = 900.792
        controls.infoCard.chapters = [.init(start: 900.1)]
        XCTAssertFalse(controls.upNextActive)
        controls.infoCard.chapters = []
        controls.skipSegments.segments = [credits].normalizedSkipMarkers(
            protecting: .init(kind: .unknown, start: 900, end: 900.792)
        ).normalizedSkipMarkers(duration: controls.duration)
        XCTAssertFalse(controls.upNextActive)
        XCTAssertTrue(controls.skipButtonVisible)
    }

    private func decide(
        skipMode: SkipIntrosMode,
        wasSeekEntered: Bool = false,
        presentingCard: Bool = false,
        focusIsSurface: Bool = true,
        isScrubbing: Bool = false,
        autoDelayDeadlineReached: Bool = false,
        autoPlayEnabled: Bool = true
    ) -> UpNextPresentationDecision.Action {
        UpNextPresentationDecision.action(
            skipMode: skipMode,
            wasSeekEntered: wasSeekEntered,
            presentingCard: presentingCard,
            focusIsSurface: focusIsSurface,
            isScrubbing: isScrubbing,
            autoDelayDeadlineReached: autoDelayDeadlineReached,
            autoPlayEnabled: autoPlayEnabled)
    }

    // MARK: Grace-window seek → passive present, never auto

    func testSeekEnteredPresentsPassively() {
        XCTAssertEqual(decide(skipMode: .autoInstant, wasSeekEntered: true), .presentPassive)
    }

    func testSeekEnteredNeverStealsWhenAlreadyPresenting() {
        XCTAssertEqual(decide(skipMode: .on, wasSeekEntered: true, presentingCard: true), .none)
    }

    func testSeekEnteredDefersOffSurfaceAndWhileScrubbing() {
        XCTAssertEqual(decide(skipMode: .on, wasSeekEntered: true, focusIsSurface: false), .none)
        XCTAssertEqual(decide(skipMode: .on, wasSeekEntered: true, isScrubbing: true), .none)
    }

    // MARK: Manual modes

    func testOffAndOnPresentManualCard() {
        XCTAssertEqual(decide(skipMode: .off), .presentManual)
        XCTAssertEqual(decide(skipMode: .on), .presentManual)
    }

    func testManualDefersWhenAlreadyPresentingOrScrubbingOrOffSurface() {
        XCTAssertEqual(decide(skipMode: .on, presentingCard: true), .none)
        XCTAssertEqual(decide(skipMode: .on, isScrubbing: true), .none)
        XCTAssertEqual(decide(skipMode: .on, focusIsSurface: false), .none)
    }

    // MARK: Auto-instant (binge)

    func testAutoInstantAdvancesImmediately() {
        XCTAssertEqual(decide(skipMode: .autoInstant), .advance)
    }

    func testAutoInstantDefersWhileScrubbing() {
        XCTAssertEqual(decide(skipMode: .autoInstant, isScrubbing: true), .none)
    }

    // MARK: Auto-delay countdown

    func testAutoDelayArmsThenAdvancesAtDeadline() {
        // Not yet presenting → arm the countdown + present.
        XCTAssertEqual(decide(skipMode: .autoDelay), .beginAutoDelay)
        // Presenting, deadline reached → advance.
        XCTAssertEqual(
            decide(skipMode: .autoDelay, presentingCard: true, autoDelayDeadlineReached: true),
            .advance)
        // Presenting, deadline not reached → hold.
        XCTAssertEqual(
            decide(skipMode: .autoDelay, presentingCard: true, autoDelayDeadlineReached: false),
            .none)
    }

    func testAutoDelayDeadlineDoesNotFireWhileScrubbing() {
        XCTAssertEqual(
            decide(skipMode: .autoDelay, presentingCard: true, isScrubbing: true, autoDelayDeadlineReached: true),
            .none)
    }

    func testAutoDelayArmDefersOffSurface() {
        XCTAssertEqual(decide(skipMode: .autoDelay, focusIsSurface: false), .none)
    }
    // MARK: Autoplay off (#22) — never advance on its own, still offer the card

    /// The whole point of the setting: no mode may advance without being asked.
    func testAutoPlayOffNeverAdvancesInAnyMode() {
        for mode in SkipIntrosMode.allCases {
            XCTAssertNotEqual(
                decide(skipMode: mode, autoPlayEnabled: false), .advance,
                "mode: \(mode)")
            XCTAssertNotEqual(
                decide(skipMode: mode, autoPlayEnabled: false), .beginAutoDelay,
                "mode: \(mode)")
        }
    }

    /// The auto modes degrade to the manual card rather than vanishing — the
    /// viewer keeps the one-press shortcut, they just aren't moved along.
    func testAutoPlayOffTurnsAutoModesIntoTheManualCard() {
        XCTAssertEqual(decide(skipMode: .autoInstant, autoPlayEnabled: false), .presentManual)
        XCTAssertEqual(decide(skipMode: .autoDelay, autoPlayEnabled: false), .presentManual)
    }

    /// Even with the card already up and its countdown elapsed, an autoplay-off
    /// profile holds — the deadline is an automatic advance like any other.
    func testAutoPlayOffIgnoresAnElapsedAutoDelayDeadline() {
        XCTAssertEqual(
            decide(
                skipMode: .autoDelay,
                presentingCard: true,
                autoDelayDeadlineReached: true,
                autoPlayEnabled: false),
            .none)
    }

    /// Autoplay doesn't change the grace-window rule: a deliberate seek into
    /// credits still presents passively and still steals nothing.
    func testAutoPlayOffKeepsTheSeekGraceBehaviour() {
        XCTAssertEqual(
            decide(skipMode: .autoInstant, wasSeekEntered: true, autoPlayEnabled: false),
            .presentPassive)
    }

    /// And with autoplay on, every existing behaviour is untouched.
    func testAutoPlayOnLeavesTheAutoModesAlone() {
        XCTAssertEqual(decide(skipMode: .autoInstant, autoPlayEnabled: true), .advance)
        XCTAssertEqual(decide(skipMode: .autoDelay, autoPlayEnabled: true), .beginAutoDelay)
    }
}
#endif
