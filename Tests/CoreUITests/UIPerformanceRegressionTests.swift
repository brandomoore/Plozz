#if os(tvOS)
import CoreModels
@testable import CoreUI
import Observation
import SwiftUI
import UIKit
import XCTest

/// Regression coverage for the tvOS Home/Showcase navigation UI (NEON point 4)
/// and the season chip backing (NEON point 5) that live in CoreUI.
@MainActor
final class UIPerformanceRegressionTests: XCTestCase {
    // MARK: - Poster update gating

    func testUnchangedPosterUpdateKeepsHostedOverlayAndItsRasterization() throws {
        let harness = PosterHarnessState()
        let fixture = try host(PosterHarness(
            state: harness, token: NativePosterOverlayContentToken("stable-overlay")
        ))
        defer { fixture.tearDown() }
        let overlayLayer = try XCTUnwrap(fixture.hostedOverlay()?.layer)
        XCTAssertTrue(overlayLayer.shouldRasterize)
        let parentBodies = harness.parentBodies
        let overlayBodies = harness.overlayBodies
        XCTAssertGreaterThan(overlayBodies, 0, "The overlay must have rendered once.")

        for tick in 1...3 {
            harness.tick = tick
            fixture.settle()
        }

        XCTAssertGreaterThan(harness.parentBodies, parentBodies, "The parent must re-run to reach updateUIView.")
        XCTAssertEqual(
            harness.overlayBodies, overlayBodies,
            "An unchanged poster must keep its hosted overlay instead of re-rendering it."
        )
        XCTAssertTrue(fixture.hostedOverlay()?.layer === overlayLayer)
        XCTAssertTrue(overlayLayer.shouldRasterize, "The overlay keeps its rasterized bitmap.")
    }

    func testPosterOverlayIsReHostedWhenItsContentTokenChanges() throws {
        let harness = PosterHarnessState()
        let fixture = try host(PosterHarness(state: harness, tokenFollowsTick: true))
        defer { fixture.tearDown() }
        let overlayBodies = harness.overlayBodies

        harness.tick = 1
        fixture.settle()

        XCTAssertGreaterThan(harness.overlayBodies, overlayBodies, "Changed overlay content must reach the poster.")
    }

    func testPosterOverlayWithoutContentTokenKeepsReHostingOnEveryUpdate() throws {
        let harness = PosterHarnessState()
        let fixture = try host(PosterHarness(state: harness, token: nil))
        defer { fixture.tearDown() }
        let overlayBodies = harness.overlayBodies

        harness.tick = 1
        fixture.settle()

        XCTAssertGreaterThan(
            harness.overlayBodies, overlayBodies,
            "Opaque overlay content cannot be compared, so it must stay on the old always-re-host path."
        )
    }

    func testOverlayContentTokenComparesWrappedValuesAcrossTypes() {
        XCTAssertEqual(NativePosterOverlayContentToken(1), NativePosterOverlayContentToken(1))
        XCTAssertNotEqual(NativePosterOverlayContentToken(1), NativePosterOverlayContentToken(2))
        XCTAssertNotEqual(NativePosterOverlayContentToken(1), NativePosterOverlayContentToken("1"))
        XCTAssertEqual(AnyHashable(NativePosterOverlayContentToken.empty), AnyHashable(NativePosterOverlayContentToken.empty))
    }

    func testRasterizationWritesOnlyRealChanges() {
        let layer = RasterizationRecordingLayer()
        NativeTVPoster<EmptyView>.applyRasterization(to: layer, rasterizes: true, scale: 1)
        NativeTVPoster<EmptyView>.applyRasterization(to: layer, rasterizes: true, scale: 1)
        NativeTVPoster<EmptyView>.applyRasterization(to: layer, rasterizes: true, scale: 1)
        XCTAssertEqual(layer.rasterizeWrites, 1)
        XCTAssertEqual(layer.scaleWrites, 0, "The default scale already matches.")
        NativeTVPoster<EmptyView>.applyRasterization(to: layer, rasterizes: true, scale: 2)
        XCTAssertEqual(layer.scaleWrites, 1)
    }

    // MARK: - Legacy flat compositing

    func testAmbientMeshSnapsPaletteChangesOnlyOnLegacyHardware() {
        XCTAssertTrue(AmbientGradientBackground.animatesPaletteChange(
            restoresWithoutAnimation: false, prefersFlatCompositing: false
        ))
        XCTAssertFalse(AmbientGradientBackground.animatesPaletteChange(
            restoresWithoutAnimation: false, prefersFlatCompositing: true
        ))
        XCTAssertFalse(AmbientGradientBackground.animatesPaletteChange(
            restoresWithoutAnimation: true, prefersFlatCompositing: false
        ), "Reduce Motion keeps winning over the tier.")
    }

    // MARK: - Season chips

    func testOnlyTheSelectedSeasonChipMountsAGlassBacking() throws {
        XCTAssertTrue(PlozzSeasonTabStyle.mountsBasePill(isSelected: true))
        XCTAssertFalse(PlozzSeasonTabStyle.mountsBasePill(isSelected: false))
        // A hosted layer census cannot tell the two apart: SwiftUI materializes
        // no layers for the old zero-opacity glass in an offscreen window, so
        // the census passed with the fix reverted. The predicate above is the
        // single switch `TabBody.pill` mounts `basePill` behind.
    }

    // MARK: - Hosting helpers

    private func host<Content: View>(_ content: Content) throws -> HostedFixture {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let controller = UIHostingController(rootView: AnyView(content))
        controller.safeAreaRegions = []
        window.rootViewController = controller
        window.isHidden = false
        let fixture = HostedFixture(window: window, controller: controller)
        fixture.settle()
        return fixture
    }
}

@MainActor
private struct HostedFixture {
    let window: UIWindow
    let controller: UIViewController

    func settle() {
        for _ in 0..<4 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
        }
    }

    func hostedOverlay() -> UIView? {
        first(in: controller.view) { ($0 as? NativePosterButton)?.hostedOverlay != nil }
            .flatMap { ($0 as? NativePosterButton)?.hostedOverlay }
    }

    private func first(in view: UIView, where predicate: (UIView) -> Bool) -> UIView? {
        if predicate(view) { return view }
        for subview in view.subviews {
            if let match = first(in: subview, where: predicate) { return match }
        }
        return nil
    }

    func tearDown() {
        window.isHidden = true
        window.rootViewController = nil
    }
}

@MainActor
@Observable
private final class PosterHarnessState {
    var tick = 0
    @ObservationIgnored var parentBodies = 0
    @ObservationIgnored var overlayBodies = 0
}

private struct PosterHarness: View {
    let state: PosterHarnessState
    var token: NativePosterOverlayContentToken? = nil
    var tokenFollowsTick = false
    @PlozzCardFocus private var focused: Bool

    var body: some View {
        let tick = state.tick
        let _ = { state.parentBodies += 1 }()
        NativeTVPoster(
            image: nil, treatment: .original, aspectRatio: 2.0 / 3.0, fallbackWidth: 200,
            title: .content("Poster"), subtitle: nil,
            // The closure makes the overlay value incomparable, exactly like the
            // production overlays, so only the gate can keep it from re-rendering.
            overlay: CountingOverlay(onBody: { state.overlayBodies += 1 }, label: tokenFollowsTick ? "\(tick)" : "stable"),
            overlayContentToken: tokenFollowsTick ? NativePosterOverlayContentToken(tick) : token,
            focus: $focused, action: {}
        )
        .frame(width: 200, height: 300)
    }
}

private struct CountingOverlay: View {
    let onBody: () -> Void
    let label: String

    var body: some View {
        let _ = onBody()
        Text(verbatim: label).foregroundStyle(.white)
    }
}

private final class RasterizationRecordingLayer: CALayer {
    var rasterizeWrites = 0
    var scaleWrites = 0

    override var shouldRasterize: Bool {
        get { super.shouldRasterize }
        set { rasterizeWrites += 1; super.shouldRasterize = newValue }
    }

    override var rasterizationScale: CGFloat {
        get { super.rasterizationScale }
        set { scaleWrites += 1; super.rasterizationScale = newValue }
    }
}
#endif
