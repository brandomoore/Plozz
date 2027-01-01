import CoreModels
import XCTest
@testable import ProviderJellyfin

final class MediaBrowserRemotePlaybackTests: XCTestCase {
    func testCommands() {
        func command(_ name: String, ticks: String = "null") -> RemotePlaybackCommand? {
            MediaBrowserRemoteMessage.command(in: Data(
                #"{"MessageType":"Playstate","Data":{"Command":"\#(name)","SeekPositionTicks":\#(ticks)}}"#.utf8))
        }
        XCTAssertEqual(command("PlayPause"), .togglePlayPause)
        XCTAssertEqual(command("Pause"), .pause)
        XCTAssertEqual(command("Unpause"), .play)
        XCTAssertEqual(command("Stop"), .stop)
        XCTAssertEqual(command("NextTrack"), .next)
        XCTAssertEqual(command("Seek", ticks: "900000000"), .seek(90))
        XCTAssertNil(command("Seek"))
        XCTAssertNil(MediaBrowserRemoteMessage.command(in: Data(#"{"MessageType":"ForceKeepAlive","Data":60}"#.utf8)))
    }

    func testConnectionDeclaresControlWithoutOfferingToStartTitles() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/Sessions/Capabilities/Full", json: "")
            let provider = JellyfinProvider(session: .init(
                server: .init(id: "s", name: "S", baseURL: URL(string: "https://example.test/media")!, provider: kind),
                userID: "u", userName: "U", deviceID: "device", accessToken: "fixture"
            ), http: stub)
            let request = try await provider.client.openRemoteControl()
            XCTAssertEqual(stub.sentPaths, ["/Sessions/Capabilities/Full"])
            XCTAssertEqual(request.url?.absoluteString, kind == .emby
                ? "wss://example.test/media/embywebsocket?api_key=fixture&deviceId=device"
                : "wss://example.test/media/socket")
            XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))

            stub.stub(pathSuffix: "/Sessions/Playing", json: "")
            try await provider.reportPlayback(
                .init(itemID: "1", playSessionID: nil, positionSeconds: 1, isPaused: false), event: .start)
            let headers = stub.sentHeaders.compactMap { $0["Authorization"] }
            XCTAssertEqual(headers.count, 2)
            XCTAssertTrue(headers.allSatisfy { $0.contains("DeviceId=\"device\"") })
            XCTAssertTrue(headers.allSatisfy { $0.contains("Client=") == (kind == .jellyfin) },
                          "Emby must find the sign-in's own session, whatever name it was saved under")
        }
    }
}
