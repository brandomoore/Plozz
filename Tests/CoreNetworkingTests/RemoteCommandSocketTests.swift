import CoreModels
import Network
import Synchronization
import XCTest
@testable import CoreNetworking

final class RemoteCommandSocketTests: XCTestCase {
    func testAddressKeepsServerPathAndSecurity() throws {
        let secure = try RemoteCommandSocket.url(URL(string: "https://example.test/media")!, path: "socket")
        XCTAssertEqual(secure.absoluteString, "wss://example.test/media/socket")
        let local = try RemoteCommandSocket.url(
            URL(string: "http://10.0.0.2:8096")!, path: "/embywebsocket", query: [.init(name: "deviceId", value: "a b")])
        XCTAssertEqual(local.absoluteString, "ws://10.0.0.2:8096/embywebsocket?deviceId=a%20b")
    }

    func testGreetsAnswersAndReturnsWhenTheServerHangsUp() async throws {
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        let listener = try NWListener(using: parameters)
        defer { listener.cancel() }
        let heard = Mutex<[String]>([])
        let text = NWConnection.ContentContext(
            identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        listener.newConnectionHandler = { connection in
            @Sendable func read() {
                connection.receiveMessage { data, _, _, error in
                    guard let data, error == nil else { return }
                    let count = heard.withLock { $0.append(String(decoding: data, as: UTF8.self)); return $0.count }
                    if count == 1 {
                        connection.send(content: Data("command".utf8), contentContext: text, completion: .idempotent)
                        read()
                    } else {
                        connection.cancel()
                    }
                }
            }
            connection.start(queue: .global())
            read()
        }
        let ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        await fulfillment(of: [ready], timeout: 3)
        let port = try XCTUnwrap(listener.port?.rawValue)

        do {
            try await RemoteCommandSocket.run(
                URLRequest(url: URL(string: "ws://127.0.0.1:\(port)")!), greeting: "hello"
            ) { ["answer to " + String(decoding: $0, as: UTF8.self)] }
            XCTFail("A dropped connection must be reported")
        } catch {}
        XCTAssertEqual(heard.withLock { $0 }, ["hello", "answer to command"])
    }

    func testOfflineModeBlocksTheConnection() async {
        OfflineMode.shared.setEnabled(true)
        defer { OfflineMode.shared.setEnabled(false) }
        do {
            try await RemoteCommandSocket.run(URLRequest(url: URL(string: "ws://127.0.0.1:9")!)) { _ in [] }
            XCTFail("Offline mode must block the connection")
        } catch {
            XCTAssertEqual(error as? OfflineModeError, .networkUnavailable)
        }
    }
}
