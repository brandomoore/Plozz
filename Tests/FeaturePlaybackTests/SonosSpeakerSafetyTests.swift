import CoreModels
import CoreNetworking
import XCTest

@testable import FeaturePlayback

private actor StubSpeaker: SonosControlling {
    private(set) var live: SonosLiveState
    init(_ live: SonosLiveState) { self.live = live }

    func state(of player: SonosPlayer) async throws -> SonosLiveState { live }

    func set(_ setting: SonosSetting, to value: Int, on player: SonosPlayer) async throws {
        switch setting {
        case .volume: live.volume = value
        case .nightMode: live.nightMode = value == 1
        case .subLevel: live.subLevel = value
        case .speechEnhancement: live.speechLevel = min(value, 1)  // a speaker that only knows off and on
        default: break
        }
    }

    func moveSub(to value: Int) { live.subLevel = value }
}

private let lounge = SonosPlayer(
    id: "RINCON_1", roomName: "Lounge", modelName: "Beam", host: "192.0.2.10:1400", isHomeTheater: true)

@MainActor
final class SonosManualChangeTests: XCTestCase {
    private let changes = [
        SonosPlaybackChange(setting: .subLevel, value: -4), SonosPlaybackChange(setting: .nightMode, value: 1),
        SonosPlaybackChange(setting: .speechEnhancement, value: 3)
    ]

    func testASettingChangedByHandDuringATitleIsKept() async {
        let speaker = StubSpeaker(SonosLiveState(volume: 12, nightMode: false, subLevel: 0, speechLevel: 0))
        let session = SonosPlaybackSession(player: lounge, controller: speaker)
        await session.apply(kind: .movies, changes: changes)
        await speaker.moveSub(to: 5)
        await session.finish()
        let live = await speaker.live
        XCTAssertEqual(live.subLevel, 5, "changed by hand")
        XCTAssertEqual(live.nightMode, false, "still Plozz's value, so put back")
        XCTAssertEqual(live.speechLevel, 0, "the speaker stored On for Plozz's High, which nobody changed")
    }
}

/// Answers for a speaker at the remembered address, without a network.
private final class AnotherSpeakerURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let id = request.url?.host == "192.0.2.10" ? "RINCON_2" : "RINCON_1"
        let body = request.url?.path == "/xml/device_description.xml"
            ? "<root><device><modelName>Era 100</modelName><UDN>uuid:\(id)</UDN></device></root>"
            : "<Envelope><Body><GetVolumeResponse><CurrentVolume>12</CurrentVolume></GetVolumeResponse></Body></Envelope>"
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private struct ChosenRoom: SonosSoundProfilesStoring {
    func load() -> SonosSoundProfiles { SonosSoundProfiles(selectedPlayerID: "RINCON_1") }
    func save(_ profiles: SonosSoundProfiles) {}
}

private struct FoundRoom: SonosDiscovering {
    let player: SonosPlayer
    func discover(timeout: Duration) async throws -> [SonosPlayer] { [player] }
}

@MainActor
final class SonosSpeakerAddressTests: XCTestCase {
    override func setUp() { SonosKnownPlayers.forget() }
    override func tearDown() { SonosKnownPlayers.forget() }

    func testAnotherSpeakerAtTheRememberedAddressIsNotUsed() async {
        SonosKnownPlayers.remember([lounge])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AnotherSpeakerURLProtocol.self]
        let moved = SonosPlayer(
            id: "RINCON_1", roomName: "Lounge", modelName: "Beam", host: "192.0.2.11:1400", isHomeTheater: true)
        let session = await SonosPlaybackStart.launch(
            kind: .movies, store: ChosenRoom(), discovery: FoundRoom(player: moved),
            controller: SonosClient(session: URLSession(configuration: configuration)))
        XCTAssertEqual(session?.player.host, "192.0.2.11:1400")
    }
}

#if canImport(UIKit)
import SwiftUI
import UIKit

@MainActor
final class SonosBackgroundTests: XCTestCase {
    private func player(_ holder: SonosPlaybackHolder, _ speaker: StubSpeaker, _ phase: ScenePhase) -> some View {
        Color.clear
            .sonosPlayback(holder, kind: .movies, transportVisible: false, hostsToast: false) { _ in
                let session = SonosPlaybackSession(
                    player: lounge, controller: speaker,
                    nightChanges: [SonosPlaybackChange(setting: .nightMode, value: 1)])
                await session.apply(kind: .movies, changes: [
                    SonosPlaybackChange(setting: .subLevel, value: -4), SonosPlaybackChange(setting: .volume, value: 20)
                ])
                return session
            }
            .environment(\.scenePhase, phase)
    }

    private func wait(_ condition: () async -> Bool) async throws {
        for _ in 0..<60 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    func testLeavingTheAppPutsTheSpeakerBackAndReturningAppliesTheProfileAgain() async throws {
        let speaker = StubSpeaker(SonosLiveState(volume: 30, nightMode: false, subLevel: 0))
        let holder = SonosPlaybackHolder()
        let host = UIHostingController(rootView: AnyView(player(holder, speaker, .active)))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 960, height: 540))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        try await wait { holder.session != nil }
        await holder.session?.setNight(true)
        var live = await speaker.live
        XCTAssertEqual([live.volume, live.subLevel, live.nightMode == true ? 1 : 0], [20, -4, 1])

        host.rootView = AnyView(player(holder, speaker, .background))
        try await wait { await speaker.live.volume == 30 }
        live = await speaker.live
        XCTAssertEqual([live.volume, live.subLevel, live.nightMode == true ? 1 : 0], [30, 0, 0])

        host.rootView = AnyView(player(holder, speaker, .active))
        try await wait { holder.session?.isNightOn == true }
        live = await speaker.live
        XCTAssertEqual([live.volume, live.subLevel, live.nightMode == true ? 1 : 0], [20, -4, 1], "Night turned on by hand comes back too")
    }
}
#endif
