#if os(tvOS)
import CoreModels
@testable import CoreUI
@testable import FeatureHome
import FeatureHomeCore
import Observation
import SwiftUI
import UIKit
import XCTest

/// NEON point 5: instant, hitch-free tvOS Series & Season detail presentation.
@MainActor
final class SeriesDetailPresentationUITests: XCTestCase {
    func testExtraArtworkFallsBackToCurrentMovieWithoutChangingPlayback() throws {
        let backdrop = try XCTUnwrap(URL(string: "https://fixture.invalid/movie.jpg"))
        let thumbnail = try XCTUnwrap(URL(string: "https://fixture.invalid/clip.jpg"))
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie, backdropURL: backdrop, sourceAccountID: "a")
        var extra = MediaExtra(item: MediaItem(id: "clip", title: "Trailer", kind: .video, sourceAccountID: "a"), kind: .trailer)
        func candidates() -> [URL] {
            ExtrasRowView.cardItem(for: extra, parent: movie).artworkCandidates(for: .landscape, artworkPolicy: .extra)
        }
        XCTAssertEqual(candidates(), [backdrop])
        XCTAssertNil(extra.playbackItem.backdropURL)
        extra.item.posterURL = thumbnail
        XCTAssertEqual(candidates(), [thumbnail, backdrop])
        extra = extra.taggingSource("b")
        XCTAssertEqual(candidates(), [thumbnail])
    }

    /// A hero↔browser recede flips `isReceded`. Read in a leaf modifier, that
    /// must move the browser column without re-running the page body above it.
    func testRecedeOffsetMovesTheColumnWithoutReevaluatingItsParent() throws {
        let probe = RecedeProbe()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let controller = UIHostingController(rootView: RecedeParent(probe: probe))
        controller.safeAreaRegions = []
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        settle(controller)
        let parentBodies = probe.parentBodies
        let restingY = try XCTUnwrap(probe.minY)

        let receded = try XCTUnwrap(probe.receded)
        receded.wrappedValue = true
        settle(controller)

        XCTAssertEqual(probe.parentBodies, parentBodies, "The recede must not re-run the page body.")
        let recededY = try XCTUnwrap(probe.minY)
        XCTAssertEqual(restingY - recededY, 120, accuracy: 0.5, "The column still travels its resting drop.")

        receded.wrappedValue = false
        settle(controller)
        XCTAssertEqual(probe.parentBodies, parentBodies)
        XCTAssertEqual(try XCTUnwrap(probe.minY), restingY, accuracy: 0.5)
    }

    func testRecedeGatesOpenBrowserControlsOnlyWhenEligible() throws {
        func enabled(holds: Bool, receded: Bool, eligible: Bool) throws -> Bool {
            let probe = EnabledProbe()
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
            let controller = UIHostingController(rootView: EnabledProbeView(probe: probe)
                .modifier(SeriesRecedeEnabled(isReceded: .constant(receded), browserHoldsFocus: holds, isEligible: eligible)))
            window.rootViewController = controller
            window.isHidden = false
            defer { window.isHidden = true; window.rootViewController = nil }
            settle(controller)
            return try XCTUnwrap(probe.isEnabled)
        }
        XCTAssertFalse(try enabled(holds: false, receded: false, eligible: true), "Resting hero keeps chips out of focus.")
        XCTAssertTrue(try enabled(holds: true, receded: false, eligible: true))
        XCTAssertTrue(try enabled(holds: false, receded: true, eligible: true))
        XCTAssertFalse(try enabled(holds: true, receded: true, eligible: false), "Non-active chips stay gated.")
    }

    func testEntranceReleasesNavigationAtControlsOnlyOnceContentIsReady() {
        let stages: [DetailEntranceStage] = [.artwork, .logo, .metadata, .controls, .episodes, .complete]
        for stage in stages {
            XCTAssertFalse(SeriesEntranceEarlyRelease.releasesNavigation(stage: stage, contentReady: false))
            XCTAssertEqual(
                SeriesEntranceEarlyRelease.releasesNavigation(stage: stage, contentReady: true),
                stage >= .controls, "stage=\(stage)"
            )
        }
    }

    func testLegacyHardwareEntranceUsesLegacyTimingAndEarlyNavigation() {
        let legacy = TVDetailEntranceSession.make(usesZoom: true, hardwareTier: .legacy)
        XCTAssertEqual(legacy.timing, .legacy)
        XCTAssertTrue(legacy.allowsEarlyNavigation)
        XCTAssertTrue(legacy.usesZoom)
        XCTAssertTrue(legacy.blocksNavigation, "Navigation still starts locked until the controls stage.")

        let standard = TVDetailEntranceSession.make(usesZoom: false, hardwareTier: .standard)
        XCTAssertEqual(standard.timing, DetailEntranceTiming(), "Standard hardware keeps today's entrance.")
        XCTAssertFalse(standard.allowsEarlyNavigation)
        XCTAssertFalse(standard.usesZoom)
    }

    func testEarlyReleaseViewUnlocksAnOpenSessionWithoutClosingIt() {
        let session = TVDetailEntranceSession.make(usesZoom: false, hardwareTier: .standard)
        XCTAssertTrue(session.blocksNavigation)
        session.releaseNavigation()
        XCTAssertFalse(session.blocksNavigation)
        XCTAssertFalse(session.isClosing)
        session.releaseNavigation()
        XCTAssertFalse(session.blocksNavigation, "Release is idempotent.")
    }

    private func settle(_ controller: UIViewController) {
        for _ in 0..<4 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
        }
    }
}

private final class RecedeProbe {
    var receded: Binding<Bool>?
    var parentBodies = 0
    var minY: CGFloat?
}

private struct RecedeParent: View {
    @State private var isReceded = false
    let probe: RecedeProbe

    var body: some View {
        let _ = { probe.parentBodies += 1; probe.receded = $isReceded }()
        VStack(spacing: 0) {
            Color.blue.frame(height: 200)
            Color.red
                .frame(width: 200, height: 100)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { probe.minY = $0 }
                .modifier(SeriesRecedeOffset(isReceded: $isReceded, restingOffset: 120))
        }
        .transaction { $0.animation = nil }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private final class EnabledProbe {
    var isEnabled: Bool?
}

private struct EnabledProbeView: View {
    let probe: EnabledProbe
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let _ = { probe.isEnabled = isEnabled }()
        Color.clear.frame(width: 10, height: 10)
    }
}
#endif
