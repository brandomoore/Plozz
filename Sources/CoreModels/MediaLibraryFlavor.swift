import Foundation

public enum MediaLibraryFlavor: String, Sendable, Hashable, CaseIterable {
    case movies
    case tvShows
    case anime
    case music
    case photos
    case mixed

    public var symbolName: String {
        switch self {
        case .movies: return "film.stack"
        case .tvShows: return "tv"
        case .anime: return "sparkles.tv"
        case .music: return "music.note"
        case .photos: return "photo.on.rectangle.angled"
        case .mixed: return "square.grid.2x2"
        }
    }
}

public extension MediaLibrary {
    var flavor: MediaLibraryFlavor {
        if let synthesizedName {
            switch synthesizedName {
            case .movies: return .movies
            case .tvShows: return .tvShows
            case .anime: return .anime
            case .browseFiles, .collections: return .mixed
            case .generic: break
            }
        }
        if isMusic { return .music }
        if Self.namedForAnime(title) { return .anime }
        switch kind {
        case .movie: return .movies
        case .series, .season, .episode: return .tvShows
        case .video: return .photos
        case .mixedLibrary, .folder, .collection, .playlist, .unknown: return .mixed
        }
    }

    static func namedForAnime(_ title: String) -> Bool {
        let folded = title.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: nil
        )
        let tokens = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return tokens.contains { $0 == "anime" || $0 == "アニメ" }
    }
}

public extension MediaLibrary {
    var navigationSymbolName: String { flavor.symbolName }
}
