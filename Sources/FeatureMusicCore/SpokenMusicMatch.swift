import CoreModels
import Foundation

package enum SpokenMusicMatch: Sendable {
    case song(MusicTrack)
    case album(MusicAlbum)
    case playlist(MusicPlaylist)
    case artist(MusicArtist)

    package var id: String {
        switch self {
        case .song(let value): value.id
        case .album(let value): value.id
        case .playlist(let value): value.id
        case .artist(let value): value.id
        }
    }

    package var name: String {
        switch self {
        case .song(let value): value.title
        case .album(let value): value.title
        case .playlist(let value): value.title
        case .artist(let value): value.name
        }
    }
}

extension MusicProvider {
    @MainActor
    package func spokenMatches(_ term: String, in library: String, kind: MusicItemKind, artist: LibrarySearchQuery?,
                               account: String, check: @MainActor () throws -> Void) async throws -> [SpokenMusicMatch] {
        let query = LibrarySearchQuery(term)
        var seen = Set<String>()
        var matches: [SpokenMusicMatch] = []
        var offset = 0
        while true {
            try check()
            let page = try await searchMusic(term, in: library, kind: kind, page: .init(startIndex: offset, limit: 100))
            try check()
            let previous = seen.count
            matches += try page.spokenMatches(query, kind: kind, artist: artist, account: account, seen: &seen)
            guard page.hasMore else { return matches }
            guard page.startIndex == offset, seen.count > previous else { throw AppError.invalidResponse }
            offset = page.endIndex
        }
    }
}

private extension MusicPage {
    func spokenMatches(_ query: LibrarySearchQuery, kind: MusicItemKind, artist: LibrarySearchQuery?,
                       account: String, seen: inout Set<String>) throws -> [SpokenMusicMatch] {
        func matches(_ id: String, name: String, owner: String?, performer: String? = nil) throws -> Bool {
            guard !id.isEmpty, owner == nil || owner == account else { throw AppError.accessRestricted }
            guard seen.insert(id).inserted, query.matchesSpokenName(name) else { return false }
            if let artist, !artist.matchesSpokenName(performer ?? "") { return false }
            return true
        }
        switch kind {
        case .track:
            return try tracks.filter {
                try matches($0.id, name: $0.title, owner: $0.sourceAccountID, performer: $0.artistName)
            }.map { .song($0.taggingSource(account)) }
        case .artist:
            return try artists.filter {
                try matches($0.id, name: $0.name, owner: $0.sourceAccountID, performer: $0.name)
            }.map(SpokenMusicMatch.artist)
        case .album:
            return try albums.filter {
                try matches($0.id, name: $0.title, owner: $0.sourceAccountID, performer: $0.artistName)
            }.map(SpokenMusicMatch.album)
        case .playlist:
            return try playlists.filter {
                try matches($0.id, name: $0.title, owner: $0.sourceAccountID)
            }.map(SpokenMusicMatch.playlist)
        case .genre: throw AppError.notFound
        }
    }
}
