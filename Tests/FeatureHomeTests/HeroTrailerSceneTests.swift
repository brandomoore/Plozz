#if os(tvOS)
import CoreModels
@testable import CoreUI
@testable import HeroUI
import SharedRendering
import SwiftUI
import UIKit
import XCTest
@testable import FeatureHome
import FeatureHomeCore

@MainActor
final class HeroTrailerSceneTests: XCTestCase {
    func testNoTrailerIsPreparedUntilTheAppHasBeenInFront() async throws {
        let model = Model()
        let host = UIHostingController(rootView: Fixture(model: model))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.rootViewController = host
        window.isHidden = false
        defer { model.trailer.stop(); window.isHidden = true; window.rootViewController = nil }
        host.view.layoutIfNeeded()

        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(model.lookups, 0, "Home mounted in the background must not look for a trailer.")
        XCTAssertNil(model.trailer.currentItemID)

        model.phase = .active
        for _ in 0..<200 where model.lookups == 0 { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(model.lookups, 1, "It starts once the app is in front.")

        model.phase = .inactive
        try await Task.sleep(for: .milliseconds(300))
        model.phase = .active
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.lookups, 1, "A short interruption restarts nothing.")
    }

    @MainActor @Observable
    final class Model {
        var phase = ScenePhase.background
        @ObservationIgnored var lookups = 0
        @ObservationIgnored let trailer = HeroTrailerController()
    }

    private struct Fixture: View {
        let model: Model
        @Namespace private var focus
        @State private var recede = HomeHeroRecedeModel()

        var body: some View {
            HomeHeroView(
                items: [MediaItem(id: "film", title: "Film", kind: .movie)],
                settings: .default, backgroundSettings: .default, trailerController: model.trailer,
                trailerResolver: { item in
                    await MainActor.run { model.lookups += 1 }
                    // Never becomes ready: the lookup and the queued item are what matters here.
                    return HeroTrailerSource(
                        ownerItemID: item.id, trailerItemID: "trailer",
                        url: URL(string: "https://fixture.invalid/trailer.mp4")!, duration: 30)
                },
                isFrontmost: true, spoilerSettings: .default, navigationStyle: .rail,
                focusScope: focus, onSelect: { _ in }, onPlay: { _ in }, recedeModel: recede
            )
            .environment(\.scenePhase, model.phase)
        }
    }
}
#endif
