import Foundation

/// Per-profile preferences for previews before a movie or episode.
public struct CinemaPreviewSettings: Codable, Equatable, Hashable, Sendable {
    public static var title: LocalizedStringResource { "Trailers before playback" }

    public enum Source: String, Codable, CaseIterable, Sendable {
        case server, automatic, plozz, discover, mixed

        fileprivate var defaultTrailerCount: Int { self == .server ? 0 : 2 }

        /// Zero requests only the Plex pre-roll. Jellyfin and Emby choose their own count.
        public var trailerCounts: ClosedRange<Int> {
            switch self {
            case .server: 0...5
            case .automatic, .plozz, .discover, .mixed: 1...5
            }
        }

        fileprivate func boundedCount(_ count: Int) -> Int {
            min(trailerCounts.upperBound, max(trailerCounts.lowerBound, count))
        }
    }

    public enum PlayBefore: String, Codable, CaseIterable, Sendable {
        case movies, episodes, both
    }

    public var isEnabled: Bool
    public var source: Source {
        didSet {
            if !source.trailerCounts.contains(trailerCount) { trailerCount = source.defaultTrailerCount }
        }
    }
    public var playBefore: PlayBefore
    public var trailerCount: Int {
        didSet { trailerCount = source.boundedCount(trailerCount) }
    }
    public var hideWatchedMovies: Bool
    public var hideWatchedTrailers: Bool
    public var libraries: LibraryContentLayout
    public var trailerFolderKey: String?

    public static func offersTrailerFolder(_ library: MediaLibrary, on provider: ProviderKind) -> Bool {
        library.kind == .folder && !library.isMusic && !library.isServerCollectionDirectory
            && ((provider == .mediaShare && library.synthesizedName != .browseFiles) || provider.usesMediaBrowserAPI)
    }

    public static func offersTrailers(_ library: MediaLibrary, on provider: ProviderKind) -> Bool {
        guard provider != .iptv, provider != .subsonic, !library.isMusic,
              !library.isServerCollectionDirectory else { return false }
        return library.kind == .movie || library.kind == .mixedLibrary
            || (provider == .silo && library.kind == .video)
            || (provider.usesMediaBrowserAPI && library.kind == .folder)
    }

    public init(
        isEnabled: Bool = true,
        source: Source = .server,
        playBefore: PlayBefore = .movies,
        trailerCount: Int? = nil,
        hideWatchedMovies: Bool = true,
        hideWatchedTrailers: Bool = true,
        libraries: LibraryContentLayout = .init(),
        trailerFolderKey: String? = nil
    ) {
        self.isEnabled = isEnabled
        self.source = source
        self.playBefore = playBefore
        self.trailerCount = source.boundedCount(trailerCount ?? source.defaultTrailerCount)
        self.hideWatchedMovies = hideWatchedMovies
        self.hideWatchedTrailers = hideWatchedTrailers
        self.libraries = libraries
        self.trailerFolderKey = trailerFolderKey
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self()
        self.init(
            isEnabled: try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
            source: try values.decodeIfPresent(Source.self, forKey: .source) ?? defaults.source,
            playBefore: try values.decodeIfPresent(PlayBefore.self, forKey: .playBefore) ?? defaults.playBefore,
            trailerCount: try values.decodeIfPresent(Int.self, forKey: .trailerCount),
            hideWatchedMovies: try values.decodeIfPresent(Bool.self, forKey: .hideWatchedMovies)
                ?? defaults.hideWatchedMovies,
            hideWatchedTrailers: try values.decodeIfPresent(Bool.self, forKey: .hideWatchedTrailers)
                ?? defaults.hideWatchedTrailers,
            libraries: try values.decodeIfPresent(LibraryContentLayout.self, forKey: .libraries) ?? .init(),
            trailerFolderKey: try values.decodeIfPresent(String.self, forKey: .trailerFolderKey)
        )
    }
}
