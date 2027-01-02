import CoreModels
import Foundation

extension PlexProvider: RemotePlaybackControlling {
    public func receiveRemoteCommands(for playback: RemotePlayback) async throws {
        client.setRemotePlayback(playback)
        defer { client.clearRemotePlayback(sessionID: playback.sessionID) }
        var commandID = 0
        while true {
            try Task.checkCancellation()
            let asked = ContinuousClock.now
            let commands = try await client.nextRemoteCommands(after: commandID)
            if commands.isEmpty, asked.duration(to: .now) < .seconds(1) { throw AppError.invalidResponse }
            for message in commands {
                commandID = message.commandID
                let succeeded = if let command = message.playback { await playback.perform(command) } else { false }
                try await client.answerRemoteCommand(commandID, succeeded: succeeded)
            }
        }
    }
}

enum PlexRemoteMessage {
    static var deviceClass: String {
        switch ClientDevice.current {
        case .appleTV: "stb"
        case .mac: "desktop"
        case .iPad: "tablet"
        case .iPhone, .unknown: "phone"
        }
    }

    struct Command: Decodable, Sendable {
        let path: String
        let commandID: Int
        let queryOffset: String?

        var playback: RemotePlaybackCommand? {
            switch path {
            case "/player/playback/play": .play
            case "/player/playback/pause": .pause
            case "/player/playback/playPause": .togglePlayPause
            case "/player/playback/stop": .stop
            case "/player/playback/skipNext": .next
            case "/player/playback/skipPrevious": .previous
            case "/player/playback/stepForward": .skip(forward: true)
            case "/player/playback/stepBack": .skip(forward: false)
            case "/player/playback/seekTo": queryOffset.flatMap(Double.init).map { .seek($0 / 1_000) }
            default: nil
            }
        }
    }

    private struct Response: Decodable {
        struct Container: Decodable {
            let Command: [Command]?
            let terminationCode: Int?
        }
        let MediaContainer: Container
    }

    static func commands(in data: Data) throws -> [Command] {
        guard !data.isEmpty else { return [] }
        return try JSONDecoder().decode(Response.self, from: data).MediaContainer.Command ?? []
    }

    static let endedByAdministrator = 2006

    static func endsPlayback(_ data: Data) -> Bool {
        (try? JSONDecoder().decode(Response.self, from: data))?.MediaContainer.terminationCode == endedByAdministrator
    }
}
