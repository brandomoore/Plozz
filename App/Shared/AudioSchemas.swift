// tvOS supports AudioPlaybackIntent, but not the audio entity schemas.
#if canImport(MediaIntents) && compiler(>=6.4) && (os(macOS) || (os(iOS) && (DEBUG || PLOZZ_MUSIC_INTENTS)))
import AppIntents
#if os(macOS)
import AppShellMac
import FeatureMusicCore
#else
import FeatureMusic
#endif
import CoreModels
import Foundation

private func audioLabel(_ item: SpokenMusicSelection) -> DisplayRepresentation {
    .init(title: mediaValue(item.title), subtitle: mediaValue(item.subtitle))
}

@available(macOS 27.0, iOS 27.0, *)
@AppEntity(schema: .audio.artist)
struct PlozzArtist {
    static let defaultQuery = PlozzArtistQuery()
    struct PlozzArtistQuery: EntityStringQuery {
        @MainActor func entities(matching string: String) async throws -> [PlozzArtist] {
            try await MediaVoice.session(performing: false).spokenMusic().musicSelections(matching: string, kind: .artist).map(PlozzArtist.init)
        }
        @MainActor func entities(for identifiers: [String]) async throws -> [PlozzArtist] {
            try await MediaVoice.session(performing: false).spokenMusic().musicSelections(for: identifiers, kind: .artist).map(PlozzArtist.init)
        }
    }
    let id: String
    var name: String
    private let label: DisplayRepresentation
    var displayRepresentation: DisplayRepresentation { label }

    init(_ selection: SpokenMusicSelection) {
        id = selection.id
        label = audioLabel(selection)
        name = selection.title
    }
}

@available(macOS 27.0, iOS 27.0, *)
@AppEntity(schema: .audio.album)
struct PlozzAlbum {
    static let defaultQuery = PlozzAlbumQuery()
    struct PlozzAlbumQuery: EntityStringQuery {
        @MainActor func entities(matching string: String) async throws -> [PlozzAlbum] {
            try await MediaVoice.session(performing: false).spokenMusic().musicSelections(matching: string, kind: .album).map(PlozzAlbum.init)
        }
        @MainActor func entities(for identifiers: [String]) async throws -> [PlozzAlbum] {
            try await MediaVoice.session(performing: false).spokenMusic().musicSelections(for: identifiers, kind: .album).map(PlozzAlbum.init)
        }
    }
    let id: String
    var title: String
    var artistName: String
    var artists: [PlozzArtist]
    var universalProductCode: String?
    private let label: DisplayRepresentation
    var displayRepresentation: DisplayRepresentation { label }

    init(_ selection: SpokenMusicSelection) {
        id = selection.id
        label = audioLabel(selection)
        title = selection.title
        artistName = selection.performer ?? ""
        artists = []
        universalProductCode = nil
    }
}

@available(macOS 27.0, iOS 27.0, *)
@AppEntity(schema: .audio.song)
struct PlozzSong {
    static let defaultQuery = PlozzSongQuery()
    struct PlozzSongQuery: EntityStringQuery {
        @MainActor func entities(matching string: String) async throws -> [PlozzSong] {
            try await MediaVoice.session(performing: false).spokenMusic().musicSelections(matching: string, kind: .track).map(PlozzSong.init)
        }
        @MainActor func entities(for identifiers: [String]) async throws -> [PlozzSong] {
            try await MediaVoice.session(performing: false).spokenMusic().musicSelections(for: identifiers, kind: .track).map(PlozzSong.init)
        }
    }
    let id: String
    var title: String
    var artistName: String
    var composerName: String?
    var albumTitle: String?
    var artists: [PlozzArtist]
    var album: PlozzAlbum?
    var composers: [PlozzArtist]
    var internationalStandardRecordingCode: String?
    private let label: DisplayRepresentation
    var displayRepresentation: DisplayRepresentation { label }

    init(_ selection: SpokenMusicSelection) {
        id = selection.id
        label = audioLabel(selection)
        title = selection.title
        artistName = selection.performer ?? ""
        albumTitle = selection.album
        artists = []
        composers = []
        album = nil
        composerName = nil
        internationalStandardRecordingCode = nil
    }
}

@available(macOS 27.0, iOS 27.0, *)
@UnionValue
enum PlozzPlaylistOwner {
    case person(IntentPerson)
    case name(String)
}

@available(macOS 27.0, iOS 27.0, *)
@AppEntity(schema: .audio.playlist)
struct PlozzPlaylist {
    static let defaultQuery = PlozzPlaylistQuery()
    struct PlozzPlaylistQuery: EntityStringQuery {
        @MainActor func entities(matching string: String) async throws -> [PlozzPlaylist] {
            try await MediaVoice.session(performing: false).spokenMusic().musicSelections(matching: string, kind: .playlist).map(PlozzPlaylist.init)
        }
        @MainActor func entities(for identifiers: [String]) async throws -> [PlozzPlaylist] {
            try await MediaVoice.session(performing: false).spokenMusic().musicSelections(for: identifiers, kind: .playlist).map(PlozzPlaylist.init)
        }
    }
    let id: String
    var title: String
    var owner: PlozzPlaylistOwner?
    var createdByMe: Bool?
    var curatedForMe: Bool?
    private let label: DisplayRepresentation
    var displayRepresentation: DisplayRepresentation { label }

    init(_ selection: SpokenMusicSelection) {
        id = selection.id
        label = audioLabel(selection)
        title = selection.title
        owner = nil
        createdByMe = nil
        curatedForMe = nil
    }
}

@available(macOS 27.0, iOS 27.0, *)
@UnionValue
enum PlozzAudioItem {
    case song(PlozzSong)
    case album(PlozzAlbum)
    case artist(PlozzArtist)
    case playlist(PlozzPlaylist)

    var selection: (String, MusicItemKind) {
        switch self {
        case .song(let song): (song.id, .track)
        case .artist(let artist): (artist.id, .artist)
        case .album(let album): (album.id, .album)
        case .playlist(let playlist): (playlist.id, .playlist)
        }
    }
}

@available(macOS 27.0, iOS 27.0, *)
@AppEnum(schema: .audio.playbackAttributes)
enum PlozzAudioAttribute: String {
    case shuffle, `repeat`
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.shuffle: "Shuffle", .repeat: "Repeat"]
}

@available(macOS 27.0, iOS 27.0, *)
@AppEnum(schema: .audio.queueInsertionLocation)
enum PlozzQueueLocation: String {
    case next, tail
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.next: "Play Next", .tail: "Add to Queue"]
}

// The schema requires a warmup result type. Never retain a prepared queue across viewer changes.
@available(macOS 27.0, iOS 27.0, *)
@AppEntity(schema: .audio.warmupAudioQueueResult)
struct PlozzQueueWarmup: TransientAppEntity {
    var displayRepresentation: DisplayRepresentation { "Queue" }
}

@available(macOS 27.0, iOS 27.0, *)
@AppIntent(schema: .audio.playAudio)
struct PlayPlozzAudio: AudioPlaybackIntent {
    static let supportedModes: IntentModes = .foreground
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    var audioEntity: PlozzAudioItem
    var playbackAttributes: Set<PlozzAudioAttribute>
    var warmupAudioQueueResult: PlozzQueueWarmup?
    var queueLocation: PlozzQueueLocation?

    @MainActor func perform() async throws -> some IntentResult {
        let (id, kind) = audioEntity.selection
        let action: SpokenMusicAction = switch queueLocation {
        case .next: .next
        case .tail: .last
        case nil: .play
        }
        try await MediaVoice.perform { session in
            try await session.spokenMusic().playMusicSelection(id, kind: kind, action: action,
                                                 shuffle: playbackAttributes.contains(.shuffle),
                                                 repeating: playbackAttributes.contains(.repeat))
        }
        return .result()
    }
}
#endif
