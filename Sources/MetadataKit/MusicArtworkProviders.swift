import Foundation

public struct DeezerMusicProvider: Sendable {
    public init() {}

    public func artistImageURL(artist: String) async -> URL? {
        guard let escaped = metadataEscaped(artist),
              let url = URL(string: "https://api.deezer.com/search/artist?q=\(escaped)&limit=1")
        else { return nil }
        let response = await MetadataHTTP.get(ArtistSearch.self, url: url)
        let raw = response?.data.first?.picture_xl ?? response?.data.first?.picture_big
        return raw.flatMap { URL(string: $0) }
    }

    public func albumCoverURL(artist: String?, album: String) async -> URL? {
        let queryText = [artist, album].compactMap { $0 }.joined(separator: " ")
        guard let escaped = metadataEscaped(queryText),
              let url = URL(string: "https://api.deezer.com/search/album?q=\(escaped)&limit=1")
        else { return nil }
        let response = await MetadataHTTP.get(AlbumSearch.self, url: url)
        let raw = response?.data.first?.cover_xl ?? response?.data.first?.cover_big
        return raw.flatMap { URL(string: $0) }
    }

    private struct ArtistSearch: Decodable {
        let data: [Artist]
        struct Artist: Decodable {
            let picture_big: String?
            let picture_xl: String?
        }
    }

    private struct AlbumSearch: Decodable {
        let data: [Album]
        struct Album: Decodable {
            let cover_big: String?
            let cover_xl: String?
        }
    }
}

public struct MusicBrainzArtworkProvider: Sendable {
    public init() {}

    public func albumCoverURL(artist: String?, album: String) async -> URL? {
        var queryParts = ["release:\"\(album)\""]
        if let artist, !artist.isEmpty { queryParts.append("artist:\"\(artist)\"") }
        let lucene = queryParts.joined(separator: " AND ")
        guard let escaped = metadataEscaped(lucene),
              let url = URL(string: "https://musicbrainz.org/ws/2/release/?query=\(escaped)&fmt=json&limit=1")
        else { return nil }
        guard let response = await MetadataHTTP.get(ReleaseSearch.self, url: url),
              let mbid = response.releases.first?.id
        else { return nil }
        return URL(string: "https://coverartarchive.org/release/\(mbid)/front-500")
    }

    private struct ReleaseSearch: Decodable {
        let releases: [Release]
        struct Release: Decodable { let id: String }
    }
}
