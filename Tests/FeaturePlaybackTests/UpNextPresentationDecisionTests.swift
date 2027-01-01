#if canImport(AVFoundation)
import CoreModels
import SwiftUI
import XCTest

@testable import FeaturePlayback

@MainActor
final class UpNextPresentationDecisionTests: XCTestCase {
    private func controls(_ credits: [MediaSegment]) -> PlayerControlsModel {
        let controls = PlayerControlsModel()
        controls.duration = 300
        controls.upNextCard.info = UpNextInfo(
            item: .init(id: "next", title: "Next", kind: .episode),
            showName: Text(verbatim: "Show"), metaLine: nil, thumbnailURLs: [], blurThumbnail: false
        )
        controls.skipSegments.segments = credits
        return controls
    }

    func testOfferStartsAtFinalCreditsAndSurvivesTheirPreview() {
        let model = controls([
            .init(id: "early", kind: .credits, start: 100, end: 150),
            .init(id: "final", kind: .credits, start: 200, end: 240)
        ])
        model.skipModes = .init(base: .on)
        model.currentSeconds = 120
        XCTAssertFalse(model.upNextActive)
        XCTAssertTrue(model.skipButtonVisible)
        model.currentSeconds = 200
        XCTAssertTrue(model.upNextActive)
        XCTAssertFalse(model.skipButtonVisible, "Do not show Skip even before the next presentation tick")
        XCTAssertFalse(model.isInTerminalCredits)
        model.currentSeconds = 245
        XCTAssertTrue(model.upNextActive)
        XCTAssertFalse(model.skipButtonVisible)
        model.upNextCard.dismissed = true
        model.currentSeconds = 280
        XCTAssertFalse(model.upNextActive)
    }

    func testKnownCreditsDoNotWaitForTheEngineDurationOrFlashSkipDuringSelection() {
        let model = controls([.init(kind: .credits, start: 200, end: 240)])
        model.skipModes = .init(base: .on)
        model.duration = 0
        model.currentSeconds = 199
        XCTAssertFalse(model.upNextActive)
        model.currentSeconds = 200
        XCTAssertTrue(model.upNextActive)
        XCTAssertFalse(model.skipButtonVisible)
        model.upNextCard.disposition = .advancing
        XCTAssertFalse(model.upNextActive)
        XCTAssertFalse(model.skipButtonVisible)
    }

    func testFiveSecondAndMissingCreditsBothUseTheConfiguredLeadTime() {
        for markers: [MediaSegment] in [[], [.init(id: "short", kind: .credits, start: 295, end: 300)]] {
            let model = controls(markers)
            for lead in [15.0, 30, 60] {
                model.upNextCard.leadSeconds = lead
                model.currentSeconds = 300 - lead - 1
                XCTAssertFalse(model.upNextActive)
                model.currentSeconds += 1
                XCTAssertTrue(model.upNextActive)
                XCTAssertNil(model.activeSkipSegment)
            }
            model.upNextCard.info = nil
            XCTAssertFalse(model.upNextActive)
        }
    }

    func testDeliberateSeekIntoFinalCreditsDoesNotReopenTheCard() {
        let model = controls([.init(id: "credits", kind: .credits, start: 240, end: 300)])
        model.currentSeconds = 280
        model.skipSegments.seekLanding = .init(segmentID: "credits", isWithinGrace: false)
        XCTAssertFalse(model.upNextActive)
        XCTAssertFalse(model.isInTerminalCredits)
        model.skipSegments.seekLanding = .init(segmentID: "credits", isWithinGrace: true)
        XCTAssertTrue(model.upNextActive)
        XCTAssertTrue(model.shouldPresentUpNextPassively)
    }

    func testRoundingEndCreditsForWatchProgressNeverRoundsAcrossKnownContent() {
        let credits = MediaSegment(kind: .credits, start: 250, end: 300)
        let model = controls([credits])
        model.currentSeconds = 280
        model.duration = 300.75
        XCTAssertTrue(model.isInTerminalCredits)
        model.infoCard.chapters = [.init(start: 300.1)]
        XCTAssertFalse(model.isInTerminalCredits)
        model.infoCard.chapters = []
        model.skipSegments.segments = [credits].normalizedSkipMarkers(
            protecting: .init(kind: .unknown, start: 300, end: 300.75)
        ).normalizedSkipMarkers(duration: model.duration)
        XCTAssertFalse(model.isInTerminalCredits)
        XCTAssertTrue(model.upNextActive)
    }
}
#endif
