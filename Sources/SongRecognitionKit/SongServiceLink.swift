import Foundation

public struct SongServiceLink: Identifiable, Equatable, Sendable {
    public enum Service: String, Sendable {
        case spotify, appleMusic, youtubeMusic, amazonMusic, deezer, tidal

        public var title: LocalizedStringResource {
            switch self {
            case .appleMusic: "Apple Music"
            case .spotify: "Search Spotify"
            case .youtubeMusic: "Search YouTube Music"
            case .amazonMusic: "Search Amazon Music"
            case .deezer: "Search Deezer"
            case .tidal: "Search TIDAL"
            }
        }
    }

    public let service: Service
    public let url: URL
    public var id: Service { service }

    public static func links(for song: SongMatch) -> [Self] {
        let query = [song.title, song.artist].compactMap { $0 }.joined(separator: " ")
        var youtube = URLComponents(string: "https://music.youtube.com/search")!
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        youtube.percentEncodedQueryItems = [
            URLQueryItem(name: "q", value: query.addingPercentEncoding(withAllowedCharacters: unreserved))
        ]
        return [
            Self(service: .spotify, url: URL(string: "https://open.spotify.com/search")!.appending(component: query)),
            song.appleMusicURL.map { Self(service: .appleMusic, url: $0) },
            Self(service: .youtubeMusic, url: youtube.url!),
            Self(service: .amazonMusic, url: URL(string: "https://music.amazon.com/search")!.appending(component: query)),
            Self(service: .deezer, url: URL(string: "https://www.deezer.com/search")!.appending(component: query)),
            Self(service: .tidal, url: URL(string: "https://listen.tidal.com/search")!.appending(component: query))
        ].compactMap { $0 }
    }
}
