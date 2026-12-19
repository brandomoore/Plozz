import AppIntents
import AppShellMac
import CoreModels
import Foundation

@MainActor
enum MacVoice {
    static weak var current: MacSession?

    static func session(performing: Bool) throws -> MacSession {
        guard let current else { throw AppError.accessRestricted }
        try current.prepareVoiceRequest(performing: performing)
        return current
    }

    static func perform(_ action: @MainActor (MacSession) async throws -> Void) async throws {
        do {
            try await action(session(performing: true))
        } catch let error as AppError {
            throw MacVoiceFailure(error: error)
        }
    }
}

struct MacVoiceFailure: LocalizedError, CustomLocalizedStringResourceConvertible {
    let error: AppError
    var errorDescription: String? { String(localized: localizedStringResource) }
    var localizedStringResource: LocalizedStringResource {
        switch error {
        case .conflict: "Several matches. Specify an artist or source."
        case .accessRestricted: "Open Plozz and check that the action is available for your profile."
        case .notFound: "No match in Plozz."
        case .unknown: "Plozz couldn’t complete the request."
        default: error.userMessage
        }
    }
}

enum SpokenMusicKind: String, AppEnum {
    case song, album, artist, playlist
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Music Type"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .song: "Song", .album: "Album", .artist: "Artist", .playlist: "Playlist"
    ]

    var kind: MusicItemKind {
        switch self {
        case .song: .track
        case .album: .album
        case .artist: .artist
        case .playlist: .playlist
        }
    }
}

enum MusicPlacement: String, AppEnum {
    case play, shuffle, next, last
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Queue Position"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .play: "Play Now", .shuffle: "Shuffle", .next: "Play Next", .last: "Add to Queue"
    ]
}

struct PlayPlozzMusic: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Music in Plozz"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Music Type", default: .song) var kind: SpokenMusicKind
    @Parameter(title: "Name") var name: String
    @Parameter(title: "Artist") var artist: String?
    @Parameter(title: "Source") var source: String?
    @Parameter(title: "Queue Position", default: .play) var placement: MusicPlacement

    @MainActor func perform() async throws -> some IntentResult {
        let action: MacMusicAction = switch placement {
        case .play: .play
        case .shuffle: .shuffle
        case .next: .next
        case .last: .last
        }
        try await MacVoice.perform { session in
            try await session.playSpokenMusic(name, kind: kind.kind, artist: artist, source: source, action: action) { options in
                try await $name.requestDisambiguation(among: options, dialog: "Which one?")
            }
        }
        return .result()
    }
}

struct TunePlozzChannel: AppIntent {
    static let title: LocalizedStringResource = "Watch Live TV in Plozz"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Channel Name or Number") var channel: String
    @Parameter(title: "Source") var source: String?

    @MainActor func perform() async throws -> some IntentResult {
        try await MacVoice.perform { session in
            try await session.tuneSpokenChannel(channel, source: source) { options in
                try await $channel.requestDisambiguation(among: options, dialog: "Which channel?")
            }
        }
        return .result()
    }
}

struct SearchPlozz: AppIntent {
    static let title: LocalizedStringResource = "Search Plozz"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Search") var query: String

    @MainActor func perform() async throws -> some IntentResult {
        try await MacVoice.perform { try $0.openSpokenSearch(query) }
        return .result()
    }
}

struct ControlPlozzPlayback: AppIntent {
    static let title: LocalizedStringResource = "Control Plozz Playback"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Action") var command: MacPlaybackCommand

    @MainActor func perform() async throws -> some IntentResult {
        try await MacVoice.perform { try $0.controlPlayback(command) }
        return .result()
    }
}

struct SeekPlozz: AppIntent {
    static let title: LocalizedStringResource = "Seek in Plozz"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Position in Seconds") var seconds: Double

    @MainActor func perform() async throws -> some IntentResult {
        try await MacVoice.perform { try $0.seekFromVoice(seconds) }
        return .result()
    }
}

struct SetPlozzVolume: AppIntent {
    static let title: LocalizedStringResource = "Set Plozz Volume"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Volume Percent", inclusiveRange: (0, 100)) var percent: Int

    @MainActor func perform() async throws -> some IntentResult {
        try await MacVoice.perform { try $0.setVoiceVolume(percent) }
        return .result()
    }
}
