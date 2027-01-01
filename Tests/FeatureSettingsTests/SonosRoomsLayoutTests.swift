#if os(tvOS)
import CoreModels
import CoreNetworking
import SwiftUI
import UIKit
import XCTest

@testable import FeatureSettings

private struct ManyRooms: SonosDiscovering, SonosControlling, SonosSoundProfilesStoring {
    func discover(timeout: Duration) async throws -> [SonosPlayer] {
        (1...6).map {
            SonosPlayer(id: "RINCON_\($0)", roomName: "Room \($0)", modelName: $0 == 1 ? "Beam" : "Era 100",
                        host: "192.0.2.\($0):1400", isHomeTheater: $0 == 1)
        }
    }
    func state(of player: SonosPlayer) async throws -> SonosLiveState { SonosLiveState(volume: 10) }
    func set(_ setting: SonosSetting, to value: Int, on player: SonosPlayer) async throws {}
    func load() -> SonosSoundProfiles { .default }
    func save(_ profiles: SonosSoundProfiles) {}
}

@MainActor
final class SonosRoomsLayoutTests: XCTestCase {
    func testMoreRoomsThanFitTheScreenCanBeScrolled() async throws {
        let rooms = ManyRooms()
        let model = SonosSettingsModel(discovery: rooms, control: rooms, store: rooms)
        await model.runSearch()
        let host = UIHostingController(rootView: SonosStartFlowView(model: model, onProfiles: {}, onDone: {}))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let scroll = try XCTUnwrap(Self.scrollView(in: host.view), "six rooms are wider than the screen")
        XCTAssertGreaterThanOrEqual(scroll.contentSize.width, 6 * 420)
        XCTAssertLessThanOrEqual(scroll.contentOffset.x, 420, "the first room, the TV's, is on screen")
    }

    private static func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.contentSize.width > scroll.bounds.width { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}
#endif
