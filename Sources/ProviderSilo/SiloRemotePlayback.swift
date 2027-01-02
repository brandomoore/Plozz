import CoreModels
import CoreNetworking
import Foundation

extension SiloProvider: RemotePlaybackControlling {
    public func receiveRemoteCommands(for remote: RemotePlayback) async throws {
        guard let id = remote.sessionID, let installation = await playback.installationID(id) else {
            throw AppError.notFound
        }
        struct Body: Encodable { let installation_id: String }
        struct Ticket: Decodable, Sendable { let ticket: String }
        let path = "/playback/sessions/\(try SiloAPI.pathComponent(id))/control/ws"
        let ticket: Ticket = try await client.request(
            path + "-ticket", method: .post, body: JSONEncoder().encode(Body(installation_id: installation))
        )
        var request = URLRequest(url: try RemoteCommandSocket.url(client.baseURL, path: "/api/v2" + path))
        request.setValue("silo.playback-control.v2, silo.ticket.\(ticket.ticket)", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        try await RemoteCommandSocket.run(request, greeting: SiloRemoteMessage.hello(session: id)) { [playback] data in
            guard let message = SiloRemoteMessage(data), message.session_id == id else { return [] }
            let succeeded: Bool
            if let earlier = await playback.remoteResult(message.command_id, session: id) {
                succeeded = earlier
            } else {
                succeeded = if let command = message.playback { await remote.perform(command) } else { false }
                await playback.recordRemoteResult(succeeded, commandID: message.command_id, session: id)
            }
            return message.replies(succeeded: succeeded)
        }
    }
}

struct SiloRemoteMessage: Decodable {
    struct Payload: Decodable {
        let position: Double?
        let position_seconds: Double?
        let seconds: Double?
    }

    let type: String
    let command_id: String
    let session_id: String
    let name: String
    let payload: Payload?

    init?(_ data: Data) {
        guard let message = try? JSONDecoder().decode(Self.self, from: data), message.type == "command" else { return nil }
        self = message
    }

    var playback: RemotePlaybackCommand? {
        switch name {
        case "pause": .pause
        case "unpause": .play
        case "play_pause": .togglePlayPause
        case "stop", "terminate": .stop
        case "seek": (payload?.position ?? payload?.position_seconds ?? payload?.seconds).map { .seek($0) }
        default: nil
        }
    }

    func replies(succeeded: Bool) -> [String] {
        var result = ["type": "result", "command_id": command_id, "session_id": session_id,
                      "status": succeeded ? "completed" : "rejected"]
        if !succeeded { result["error"] = "unavailable" }
        return [
            Self.text(["type": "ack", "command_id": command_id, "session_id": session_id, "status": "accepted"]),
            Self.text(result)
        ]
    }

    static func hello(session: String) -> String {
        struct Hello: Encodable {
            struct Client: Encodable {
                let name = ClientDevice.current.sessionProduct
                let version = AppVersionIdentity.current.marketingVersion
            }
            struct Capabilities: Encodable {
                let commands = ["pause", "unpause", "play_pause", "seek", "stop", "terminate"]
            }
            let type = "hello"
            let session_id: String
            let client = Client()
            let capabilities = Capabilities()
        }
        return text(Hello(session_id: session))
    }

    private static func text(_ value: some Encodable) -> String {
        String(decoding: (try? JSONEncoder().encode(value)) ?? Data(), as: UTF8.self)
    }
}
