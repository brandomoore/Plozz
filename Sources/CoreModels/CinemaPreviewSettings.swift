import Foundation

public struct CinemaTrailerFolder: Codable, Equatable, Hashable, Sendable {
    public struct Child: Codable, Hashable, Identifiable, Sendable {
        public let id: String
        public let title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    public let libraryKey: String
    public var path: [Child]
    public var includeSubfolders: Bool

    public init(libraryKey: String, path: [Child] = [], includeSubfolders: Bool = false) {
        self.libraryKey = libraryKey
        self.path = path
        self.includeSubfolders = includeSubfolders
    }

    public static func rootID(_ library: MediaLibrary, provider: any MediaProvider) -> String {
        (provider as? any MediaFileBrowsing)?.rawFileBrowserRootID ?? library.id
    }

    public static func children(
        in page: MediaPage, accountID: String, libraryID: String
    ) -> [MediaItem] {
        page.items.filter {
            !$0.id.isEmpty && ($0.kind == .folder || $0.kind == .video)
                && ($0.libraryID == nil || $0.libraryID == libraryID)
                && ($0.sourceAccountID == nil || $0.sourceAccountID == accountID)
                && ($0.selectedSourceAccountID == nil || $0.selectedSourceAccountID == accountID)
        }
    }
}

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
    public var trailerFolder: CinemaTrailerFolder?
    private enum LegacyKey: CodingKey { case trailerFolderKey }

    public static func offersTrailerFolder(_ library: MediaLibrary, on provider: ProviderKind) -> Bool {
        library.kind == .folder && !library.isMusic && !library.isServerCollectionDirectory
            && (provider == .mediaShare || provider.usesMediaBrowserAPI)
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
        trailerFolder: CinemaTrailerFolder? = nil
    ) {
        self.isEnabled = isEnabled
        self.source = source
        self.playBefore = playBefore
        self.trailerCount = source.boundedCount(trailerCount ?? source.defaultTrailerCount)
        self.hideWatchedMovies = hideWatchedMovies
        self.hideWatchedTrailers = hideWatchedTrailers
        self.libraries = libraries
        self.trailerFolder = trailerFolder
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self()
        let legacy = try decoder.container(keyedBy: LegacyKey.self)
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
            trailerFolder: try values.decodeIfPresent(CinemaTrailerFolder.self, forKey: .trailerFolder)
                ?? legacy.decodeIfPresent(String.self, forKey: .trailerFolderKey).map { .init(libraryKey: $0) }
        )
    }
}
