import AppIntents
#if os(macOS)
import AppShellMac
import FeatureMusicCore
#else
import FeatureMusic
#endif
import CoreModels
import Foundation

func mediaValue(_ value: String) -> LocalizedStringResource {
    LocalizedStringResource("siri.media.providerValue", defaultValue: "\(value)",
                            comment: "Verbatim media title, person name, or server metadata from the viewer's library. Keep the placeholder as is.")
}

@MainActor
enum MediaVoice {
    #if os(macOS)
    typealias Session = MacSession
    static weak var current: MacSession?
    #else
    typealias Session = SiriMediaSession
    static var current: Session? { .shared }
    #endif
    static func session(performing: Bool) async throws -> Session {
        guard let current else { throw AppError.accessRestricted }
        #if !os(macOS)
        if performing { try await current.awaitLaunch() }
        #endif
        try current.prepareVoiceRequest(performing: performing)
        return current
    }

    static func perform(_ action: @MainActor (Session) async throws -> Void) async throws {
        do {
            try await action(session(performing: true))
        } catch let error as AppError {
            throw MediaVoiceFailure(error: error)
        }
    }
}

struct MediaVoiceFailure: LocalizedError, CustomLocalizedStringResourceConvertible {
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

#if !os(iOS) || DEBUG || PLOZZ_MUSIC_INTENTS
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
        let action: SpokenMusicAction = switch placement {
        case .play: .play
        case .shuffle: .shuffle
        case .next: .next
        case .last: .last
        }
        try await MediaVoice.perform { session in
            try await session.spokenMusic().playSpokenMusic(name, kind: kind.kind, artist: artist, source: source, action: action) { options in
                try await $name.requestDisambiguation(among: options, dialog: "Which one?")
            }
        }
        return .result()
    }
}
#endif

struct TunePlozzChannel: AppIntent {
    static let title: LocalizedStringResource = "Watch Live TV in Plozz"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Channel Name or Number") var channel: String
    @Parameter(title: "Source") var source: String?

    @MainActor func perform() async throws -> some IntentResult {
        try await MediaVoice.perform { session in
            try await session.tuneSpokenChannel(channel, source: source) { options in
                try await $channel.requestDisambiguation(among: options, dialog: "Which channel?")
            }
        }
        return .result()
    }
}

#if os(iOS)
struct SearchPlozz: ShowInAppSearchResultsIntent {
    static let title: LocalizedStringResource = "Search Plozz"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let searchScopes: [StringSearchScope] = [.general, .movies, .tv]
    @Parameter(title: "Search") var criteria: StringSearchCriteria

    @MainActor func perform() async throws -> some IntentResult {
        try await MediaVoice.perform { try $0.openSpokenSearch(criteria.term) }
        return .result()
    }
}
#elseif os(macOS)
struct SearchPlozz: AppIntent {
    static let title: LocalizedStringResource = "Search Plozz"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Search") var query: String

    @MainActor func perform() async throws -> some IntentResult {
        try await MediaVoice.perform { try $0.openSpokenSearch(query) }
        return .result()
    }
}
#endif

enum PlaybackAction: String, AppEnum {
    case pause, resume, stop, next, previous, restart, skipForward, skipBack
    #if !os(iOS) || DEBUG || PLOZZ_MUSIC_INTENTS
    case shuffle, unshuffle, repeatOne, repeatAll, repeatOff, clearUpNext
    case lyrics, nowPlaying, minimize
    #if !os(tvOS)
    case queue
    #endif
    #endif

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Playback Action"
    // App Intents extraction requires a literal, exhaustive dictionary.
    #if os(iOS) && !DEBUG && !PLOZZ_MUSIC_INTENTS
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .pause: "Pause", .resume: "Resume", .stop: "Stop", .next: "Next Episode", .previous: "Previous Episode",
        .restart: "Start Over", .skipForward: "Skip Forward", .skipBack: "Skip Back"
    ]
    #elseif os(tvOS)
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .pause: "Pause", .resume: "Resume", .stop: "Stop", .next: "Next", .previous: "Previous",
        .restart: "Start Over", .skipForward: "Skip Forward", .skipBack: "Skip Back",
        .shuffle: "Turn On Shuffle", .unshuffle: "Turn Off Shuffle",
        .repeatOne: "Repeat One", .repeatAll: "Repeat All", .repeatOff: "Turn Off Repeat",
        .clearUpNext: "Clear Up Next", .lyrics: "Show Lyrics",
        .nowPlaying: "Show Now Playing", .minimize: "Minimize Player"
    ]
    #else
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .pause: "Pause", .resume: "Resume", .stop: "Stop", .next: "Next Song", .previous: "Previous Song",
        .restart: "Start Over", .skipForward: "Skip Forward", .skipBack: "Skip Back",
        .shuffle: "Turn On Shuffle", .unshuffle: "Turn Off Shuffle",
        .repeatOne: "Repeat One", .repeatAll: "Repeat All", .repeatOff: "Turn Off Repeat",
        .clearUpNext: "Clear Up Next", .lyrics: "Show Lyrics", .queue: "Show Queue",
        .nowPlaying: "Show Now Playing", .minimize: "Minimize Player"
    ]
    #endif
}

struct ControlPlozzPlayback: AppIntent {
    static let title: LocalizedStringResource = "Control Plozz Playback"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Action") var command: PlaybackAction

    @MainActor func perform() async throws -> some IntentResult {
        guard let action = SpokenPlaybackCommand(rawValue: command.rawValue) else { throw AppError.invalidResponse }
        try await MediaVoice.perform { try $0.controlPlayback(action) }
        return .result()
    }
}

struct SeekPlozz: AppIntent {
    static let title: LocalizedStringResource = "Seek in Plozz"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Position in Seconds") var seconds: Double

    @MainActor func perform() async throws -> some IntentResult {
        try await MediaVoice.perform { try $0.seekFromVoice(seconds) }
        return .result()
    }
}

struct SetPlozzVolume: AppIntent {
    static let title: LocalizedStringResource = "Set Plozz Volume"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Volume Percent", inclusiveRange: (0, 100)) var percent: Int

    @MainActor func perform() async throws -> some IntentResult {
        try await MediaVoice.perform { try $0.setVoiceVolume(percent) }
        return .result()
    }
}
