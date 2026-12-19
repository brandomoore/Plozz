import Foundation

/// Per-profile preferences for previews before a movie or episode.
public struct CinemaPreviewSettings: Codable, Equatable, Hashable, Sendable {
    public static var title: LocalizedStringResource { "Trailers before playback" }

    public enum Source: String, Codable, CaseIterable, Sendable {
        case server, automatic, plozz

        fileprivate var defaultTrailerCount: Int { self == .server ? 0 : 2 }

        /// Zero requests only the Plex pre-roll. Jellyfin and Emby choose their own count.
        public var trailerCounts: ClosedRange<Int> {
            switch self {
            case .server: 0...5
            case .automatic, .plozz: 1...5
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
        libraries: LibraryContentLayout = .init()
    ) {
        self.isEnabled = isEnabled
        self.source = source
        self.playBefore = playBefore
        self.trailerCount = source.boundedCount(trailerCount ?? source.defaultTrailerCount)
        self.hideWatchedMovies = hideWatchedMovies
        self.hideWatchedTrailers = hideWatchedTrailers
        self.libraries = libraries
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
            libraries: try values.decodeIfPresent(LibraryContentLayout.self, forKey: .libraries) ?? .init()
        )
    }
}

/// Only the active profile's video libraries contribute choices. A live-only
/// IPTV account must not look like a movie library while discovery is pending.
public struct CinemaPreviewSettingsSupport: Equatable, Sendable {
    package let hasPlexMovies: Bool
    package let hasEpisodeServer: Bool
    package let trailerLibraries: [AggregatedLibrary]
    package var hasServer: Bool { hasPlexMovies || hasEpisodeServer }

    public init?(
        isKids: Bool, accounts: [Account], libraries: LoadState<[AggregatedLibrary]>, disabledLibraryKeys: Set<String>
    ) {
        guard !isKids, libraries != .empty else { return nil }
        let inventory = Dictionary(grouping: libraries.value ?? [], by: \.accountID)
        var hasVideo = false
        var plexMovies = false
        var episodeServer = false
        var choices: [AggregatedLibrary] = []
        for account in accounts {
            let provider = account.server.provider
            guard provider != .subsonic else { continue }
            let video = inventory[account.id]?.filter {
                !$0.library.isMusic && !$0.library.isServerCollectionDirectory && !disabledLibraryKeys.contains($0.key)
            }
            if let video {
                guard !video.isEmpty else { continue }
                choices += video.filter {
                    $0.providerKind == provider && CinemaPreviewSettings.offersTrailers($0.library, on: provider)
                }
            } else if provider == .iptv {
                continue
            }
            hasVideo = true
            if provider == .plex, video?.allSatisfy({ [.series, .season, .episode].contains($0.library.kind) }) != true {
                plexMovies = true
            }
            if provider.usesMediaBrowserAPI { episodeServer = true }
        }
        guard hasVideo else { return nil }
        hasPlexMovies = plexMovies
        hasEpisodeServer = episodeServer
        trailerLibraries = choices
    }

    package func isEnabled(_ settings: CinemaPreviewSettings) -> Bool {
        settings.isEnabled && (settings.source != .server || hasEpisodeServer
            || (hasPlexMovies && settings.playBefore != .episodes))
    }

    package func showsTrailerCount(_ settings: CinemaPreviewSettings) -> Bool {
        settings.source != .server || (hasPlexMovies && settings.playBefore != .episodes)
    }

    package func showsWatchedFilters(_ settings: CinemaPreviewSettings) -> Bool {
        settings.source != .server || hasEpisodeServer || settings.trailerCount > 0
    }

    package func showsLibraryEditor(_ settings: CinemaPreviewSettings) -> Bool {
        isEnabled(settings) && settings.source != .server && (
            trailerLibraries.count > 1 || trailerLibraries.contains { settings.libraries.hidden.contains($0.key) }
        )
    }

    /// Switching accounts must not silently opt a server-only viewer into Plozz trailers.
    /// Resolve unsupported choices only on an explicit enable or source change.
    package func enabling(_ settings: CinemaPreviewSettings, from source: CinemaPreviewSettings.Source) -> CinemaPreviewSettings {
        var result = settings
        result.source = hasServer ? source : .plozz
        if result.source == .server && !hasEpisodeServer { result.playBefore = .movies }
        if result.source != .server, result.libraries.order.isEmpty, trailerLibraries.count > 1 {
            result.libraries.order = trailerLibraries.map(\.key)
        }
        result.isEnabled = true
        return result
    }
}
