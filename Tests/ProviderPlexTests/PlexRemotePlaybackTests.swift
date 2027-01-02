import CoreModels
import Synchronization
import XCTest
@testable import ProviderPlex

final class PlexRemotePlaybackTests: XCTestCase {
    private let session = UserSession(
        server: .init(id: "s", name: "S", baseURL: URL(string: "https://plex.test:32400")!, provider: .plex),
        userID: "u", userName: "U", deviceID: "d", accessToken: "fixture")

    func testRunsAndAnswersEachCommand() async {
        let stub = StubHTTPClient()
        stub.stubSequence(pathSuffix: "/player/proxy/poll", jsons: [
            #"{"MediaContainer":{"Command":[{"path":"/player/playback/seekTo","queryOffset":"5000","commandID":7}]}}"#,
            #"{"MediaContainer":{"Command":[{"path":"/player/playback/skipNext","commandID":8}]}}"#,
            ""
        ])
        stub.stub(pathSuffix: "/player/proxy/response", json: "")
        let commands = Mutex<[RemotePlaybackCommand]>([])
        let remote = RemotePlayback(sessionID: "a") { command in
            commands.withLock { $0.append(command) }
            return command != .next
        }
        do {
            try await PlexProvider(session: session, http: stub).receiveRemoteCommands(for: remote)
            XCTFail("An instant empty answer must end the connection so the listener can back off")
        } catch {}

        XCTAssertEqual(commands.withLock { $0 }, [.seek(5), .next])
        func sent(_ path: String) -> [String?] {
            zip(stub.sentPaths, stub.sentQueryItems).filter { $0.0 == path }
                .map { $0.1.first { $0.name == "commandID" }?.value }
        }
        XCTAssertEqual(sent("/player/proxy/poll"), ["0", "7", "8"])
        XCTAssertEqual(sent("/player/proxy/response"), ["7", "8"])
    }

    func testOnlyAnAdministratorStopEndsThisPlayback() async throws {
        for (code, session, stops) in [(2006, "a", 1), (2005, "a", 0), (2006, "b", 0)] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/:/timeline", json: #"{"MediaContainer":{"terminationCode":\#(code)}}"#)
            let provider = PlexProvider(session: self.session, http: stub)
            let received = Mutex(0)
            provider.client.setRemotePlayback(RemotePlayback(sessionID: "a") {
                if $0 == .stop { received.withLock { $0 += 1 } }
                return true
            })
            let progress = PlaybackProgress(itemID: "1", playSessionID: session, positionSeconds: 9, isPaused: false)
            try await provider.reportPlayback(progress, event: .progress)
            try await provider.reportPlayback(progress, event: .stop)
            XCTAssertEqual(received.withLock { $0 }, stops)
        }
    }
}
