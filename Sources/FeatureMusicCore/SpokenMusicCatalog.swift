import CoreModels
import Foundation

public enum SpokenMusicAction: Sendable {
    case play, shuffle, next, last
    package var queues: Bool { self == .next || self == .last }
}

/// A spoken selection ID is only a lookup hint, not a playback locator or proof of authorization.
public struct SpokenMusicSelection: Sendable {
    public let id: String
    public let title: String
    public let performer: String?
    public let album: String?
    public let source: String
    public var subtitle: String {
        [performer, album, source].compactMap { $0 }.joined(separator: " · ")
    }

    fileprivate init(key: String, source: String, match: SpokenMusicMatch) {
        title = match.name
        self.source = source
        id = key + "|" + MediaDeepLink.fingerprint(match.id) + "|" + title
        switch match {
        case .song(let song): performer = song.artistName; album = song.albumTitle
        case .album(let record): performer = record.artistName; album = nil
        default: performer = nil; album = nil
        }
    }
}

@MainActor
public struct SpokenMusicCatalog {
    package struct Library {
        package let account: ResolvedAccount
        package let provider: any MusicProvider
        package let section: MediaLibrary
        package let source: String
        package let isCurrent: @MainActor () -> Bool

        package init(account: ResolvedAccount, provider: any MusicProvider, section: MediaLibrary,
                     source: String, isCurrent: @escaping @MainActor () -> Bool) {
            self.account = account
            self.provider = provider
            self.section = section
            self.source = source
            self.isCurrent = isCurrent
        }
    }

    package struct Request {
        package let library: Library
        package let tracks: [MusicTrack]
        package let action: SpokenMusicAction
        package let shuffle: Bool
        package let repeatMode: MusicRepeatMode?
    }

    private struct Match {
        let library: Library
        let item: SpokenMusicMatch
        let selection: SpokenMusicSelection
    }

    private let profile: String
    private let check: @MainActor () throws -> Void
    private let libraries: @MainActor (LibrarySearchQuery?, Bool) async throws -> [Library]
    private let play: @MainActor (Request) throws -> Void

    package init(profile: String, check: @escaping @MainActor () throws -> Void,
                 libraries: @escaping @MainActor (LibrarySearchQuery?, Bool) async throws -> [Library],
                 play: @escaping @MainActor (Request) throws -> Void) {
        self.profile = profile
        self.check = check
        self.libraries = libraries
        self.play = play
    }

    private func matches(_ name: String, kind: MusicItemKind, artist: String? = nil, source: String? = nil,
                         queuing: Bool = false, identifier: String? = nil) async throws -> [Match] {
        try check()
        let term = try SpokenMedia.term(name)
        let artist = try artist.map { LibrarySearchQuery(try SpokenMedia.term($0)) }
        let source = try source.map { LibrarySearchQuery(try SpokenMedia.term($0)) }
        let scopes = try await libraries(source, queuing)
        var matches: [Match] = []
        var playlistAccounts = Set<String>()
        for library in scopes {
            let account = library.account
            let key = MediaDeepLink.fingerprint([profile, account.account.mediaLinkSourceID,
                                                 account.plexHomeUserID ?? "", library.section.id, kind.rawValue]
                .joined(separator: "\u{0}"))
            if let identifier, !identifier.hasPrefix(key + "|") { continue }
            if kind == .playlist && !playlistAccounts.insert(account.account.id).inserted { continue }
            let items = try await library.provider.spokenMatches(term, in: library.section.id, kind: kind,
                                                                 artist: artist, account: account.account.id) {
                try check()
                guard library.isCurrent() else { throw AppError.accessRestricted }
            }
            for item in items {
                let selection = SpokenMusicSelection(key: key, source: library.source, match: item)
                if identifier == nil || selection.id == identifier {
                    matches.append(Match(library: library, item: item, selection: selection))
                }
            }
        }
        try check()
        guard matches.allSatisfy({ $0.library.isCurrent() }) else { throw AppError.accessRestricted }
        return matches
    }

    public func musicSelections(matching term: String, kind: MusicItemKind) async throws -> [SpokenMusicSelection] {
        try await matches(term, kind: kind).map(\.selection)
    }

    private func resolve(_ id: String, kind: MusicItemKind, queuing: Bool = false) async throws -> Match? {
        guard id.utf8.count <= 550 else { return nil }
        let parts = id.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[2].isEmpty else { return nil }
        return try await matches(String(parts[2]), kind: kind, queuing: queuing, identifier: id).first
    }

    public func musicSelections(for ids: [String], kind: MusicItemKind) async throws -> [SpokenMusicSelection] {
        var results: [Match] = []
        for id in ids {
            if let value = try await resolve(id, kind: kind) { results.append(value) }
        }
        try check()
        guard results.allSatisfy({ $0.library.isCurrent() }) else { throw AppError.accessRestricted }
        return results.map(\.selection)
    }

    public func playMusicSelection(_ id: String, kind: MusicItemKind, action: SpokenMusicAction,
                                   shuffle: Bool, repeating: Bool) async throws {
        guard let match = try await resolve(id, kind: kind, queuing: action.queues) else { throw AppError.notFound }
        try await start(match, action: action, shuffle: shuffle, repeatMode: repeating ? (kind == .track ? .one : .all) : nil)
    }

    public func playSpokenMusic(_ name: String, kind: MusicItemKind, artist: String? = nil,
                                source: String? = nil, action: SpokenMusicAction = .play,
                                choose: (@MainActor ([String]) async throws -> String)? = nil) async throws {
        let hits = try await matches(name, kind: kind, artist: artist, source: source, queuing: action.queues)
        let match = try await SpokenMedia.chooseMatch(hits, choose: choose) {
            [$0.selection.title, $0.selection.subtitle, $0.library.section.title].joined(separator: " · ")
        }
        try await start(match, action: action, shuffle: action == .shuffle, repeatMode: nil)
    }

    private func start(_ match: Match, action: SpokenMusicAction, shuffle: Bool, repeatMode: MusicRepeatMode?) async throws {
        let library = match.library
        try check()
        guard library.isCurrent() else { throw AppError.accessRestricted }
        let songs: [MusicTrack]
        switch match.item {
        case .song(let song): songs = [song]
        case .album(let album): songs = try await library.provider.tracks(in: album.id)
        case .playlist(let playlist): songs = try await library.provider.tracks(in: playlist.id)
        case .artist(let artist): songs = try await library.provider.tracks(by: artist.id, in: library.section.id)
        }
        try check()
        guard library.isCurrent(), !songs.isEmpty else { throw AppError.notFound }
        let playlist = if case .playlist(let value) = match.item { value.id } else { String?.none }
        let tracks = try songs.scopedMusicTracks(account: library.account.account.id, playlist: playlist)
        try play(Request(library: library, tracks: action.queues && shuffle ? tracks.shuffled() : tracks,
                         action: action, shuffle: shuffle, repeatMode: repeatMode))
    }
}

package extension Array where Element == MusicTrack {
    func scopedMusicTracks(account: String, playlist: String?) throws -> [MusicTrack] {
        try enumerated().map { index, song in
            guard !song.id.isEmpty, song.sourceAccountID == nil || song.sourceAccountID == account else {
                throw AppError.accessRestricted
            }
            var entry = song.taggingSource(account)
            if let playlist, entry.playlistEntryID == nil { entry.playlistEntryID = "\(playlist):\(index)" }
            return entry
        }
    }
}
