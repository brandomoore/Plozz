import CoreModels
import CoreNetworking
import Foundation

extension JellyfinProvider: RemotePlaybackControlling {
    public func receiveRemoteCommands(for playback: RemotePlayback) async throws {
        let request = try await client.openRemoteControl()
        try await RemoteCommandSocket.run(request, keepAlive: #"{"MessageType":"KeepAlive"}"#) { data in
            if let command = MediaBrowserRemoteMessage.command(in: data) { _ = await playback.perform(command) }
            return []
        }
    }
}

enum MediaBrowserRemoteMessage {
    private struct Message: Decodable {
        struct Playstate: Decodable {
            let Command: String
            let SeekPositionTicks: Int64?
        }
        let MessageType: String
        let Data: Playstate
    }

    static func command(in data: Data) -> RemotePlaybackCommand? {
        guard let message = try? JSONDecoder().decode(Message.self, from: data),
              message.MessageType == "Playstate" else { return nil }
        switch message.Data.Command {
        case "Pause": return .pause
        case "Unpause": return .play
        case "PlayPause": return .togglePlayPause
        case "Stop": return .stop
        case "NextTrack": return .next
        case "PreviousTrack": return .previous
        case "FastForward": return .skip(forward: true)
        case "Rewind": return .skip(forward: false)
        case "Seek": return JellyfinTicks.seconds(fromTicks: message.Data.SeekPositionTicks).map(RemotePlaybackCommand.seek)
        default: return nil
        }
    }
}
