import CoreModels
import XCTest
@testable import ProviderSilo

final class SiloRemotePlaybackTests: XCTestCase {
    private func message(_ name: String, payload: String = "{}") -> SiloRemoteMessage? {
        SiloRemoteMessage(Data(
            #"{"type":"command","command_id":"c1","session_id":"s1","name":"\#(name)","payload":\#(payload)}"#.utf8))
    }

    func testCommands() {
        XCTAssertEqual(message("pause")?.playback, .pause)
        XCTAssertEqual(message("unpause")?.playback, .play)
        XCTAssertEqual(message("play_pause")?.playback, .togglePlayPause)
        XCTAssertEqual(message("terminate")?.playback, .stop)
        XCTAssertEqual(message("seek", payload: #"{"position":42.5}"#)?.playback, .seek(42.5))
        XCTAssertNil(message("seek")?.playback)
        XCTAssertNil(message("set_volume")?.playback)
        XCTAssertNil(SiloRemoteMessage(Data(#"{"type":"event","session_id":"s1","name":"markers_updated"}"#.utf8)))
    }

    func testAcceptsThenReportsTheResult() throws {
        let replies = try XCTUnwrap(message("pause")).replies(succeeded: false)
        let decoded = try replies.map { try JSONDecoder().decode([String: String].self, from: Data($0.utf8)) }
        XCTAssertEqual(decoded.map { $0["type"] }, ["ack", "result"])
        XCTAssertEqual(decoded.map { $0["status"] }, ["accepted", "rejected"])
        XCTAssertEqual(decoded.map { $0["command_id"] }, ["c1", "c1"])
    }

    func testRemembersCommandsAcrossConnections() async throws {
        let sessions = SiloPlaybackSessions()
        try await sessions.insert(.init(
            itemID: "1", sourceID: "2", installationID: "server", expiry: nil,
            streamURL: URL(string: "https://silo.test/1")!, resources: [:]), id: "s1")
        await sessions.recordRemoteResult(true, commandID: "c1", session: "s1")
        let repeated = await sessions.remoteResult("c1", session: "s1")
        let other = await sessions.remoteResult("c2", session: "s1")
        XCTAssertEqual(repeated, true)
        XCTAssertNil(other)
        _ = try await sessions.report(id: "s1", itemID: "1", stopping: true)
        let installation = await sessions.installationID("s1")
        XCTAssertNil(installation)
    }
}
