#if !os(macOS)
import CoreModels
import CoreUI
import FeatureSettings
import SeerService
#endif
import SwiftUI
#if os(tvOS)
import FeatureHome
import FeatureHomeCore
import FeaturePlayback
#endif

/// Test-only entry point for production views that have no navigation path yet.
struct FeatureShot: View {
    let name: String
    let mounted: () -> Void

    var body: some View {
        switch name {
        #if os(iOS)
        case "view.home-editor":
            ready(TabView {
                Tab("Home", systemImage: "house") { DenseHomeScrollFixture(populatedRowsFirst: true) }
                Tab("Search", systemImage: "magnifyingglass", role: .search) { EmptyView() }
            })
        case "view.downloads":
            ready(DownloadsInteractionFixture(pinnedArtwork: true))
        #endif
        #if os(tvOS)
        case "view.player-legacy", "view.player-solid", "view.player-glass":
            PlayerMotionReview(name: name, mounted: mounted)
        case "view.version-recovery":
            ready(PlaybackFailureFixture(versions: Self.recoveryVersions()))
        case "view.movie-no-streams":
            ready(DetailSelectionFixture(noStreams: true))
        case "view.movie-checking":
            ready(DetailSelectionFixture(noStreams: true).environment(\.detailPlaybackPreparationAllowed, false))
        case "view.movie-theaters", "view.movie-upcoming":
            ready(DetailSelectionFixture(noStreams: true, theatricalOffset: name == "view.movie-theaters" ? -10 : 30))
        case "view.media-list", "view.media-list-rtl", "view.row-list", "view.watchlist-list",
             "view.media-grid", "view.row-grid", "view.watchlist-grid":
            ready(MediaListFixture(name: name)
                .environment(\.plozzCardFocusStyle, .system)
                .environment(\.layoutDirection, name.hasSuffix("-rtl") ? .rightToLeft : .leftToRight))
        case "view.music-rail": ready(MusicAlbumProbe(style: .rail))
        case "view.music-top": ready(MusicAlbumProbe(style: .tabBar))
        case "view.music-sidebar": ready(MusicAlbumProbe(style: .sidebar))
        #endif
        #if DEBUG && os(tvOS)
        case "view.upcoming-month-pinned", "view.upcoming-month-busy":
            ready(UpcomingCaptureFixture(pinned: true))
        case "view.upcoming-month":
            ready(UpcomingCaptureFixture())
        #elseif DEBUG && os(iOS)
        case "view.upcoming-month", "view.upcoming-week", "view.upcoming-month-busy", "view.upcoming-week-busy":
            ready(UpcomingCaptureFixture(calendarLayout: name.contains("-month") ? .month : .week))
        #endif
        #if !os(macOS)
        case "view.version-standard", "view.version-server":
            ready(MediaVersionPicker(
                versions: Self.versionChoices, selectedVersionID: "original", onSelect: { _ in }
            )
            .environment(\.useServerVersionFormatting, name == "view.version-server")
            .environment(\.themePalette, .dark)
            .preferredColorScheme(.dark))
        case "view.emby-seerr":
            ready(EmbySeerrFixture().environment(\.colorScheme, .dark))
        case "view.rating-marks":
            ready(RatingMarksFixture())
        case "view.rating-sources":
            ready(RatingSourcesFixture(online: [.tmdb]))
        case "view.rating-limit":
            ready(RatingSourcesFixture(online: [.rottenTomatoes, .rottenTomatoesAudience, .imdb,
                                                .letterboxd, .metacritic, .tmdb]))
        case "view.music-artists":
            ready(MusicArtistGridFixture())
        case "view.music-search":
            ready(MusicSearchFixture())
        case "view.music-search-video":
            ready(MusicSearchFixture(query: "Aurora Borealis"))
        #endif
        case "view.tracker-status":
            ready(TrackerConnectedStatus(username: "Viewer"))
        case "view.personal-rating", "view.personal-rating-light", "view.personal-rating-empty", "view.personal-rating-late":
            ready(RatingFixture(light: name.hasSuffix("-light"), rating: name.hasSuffix("-empty") ? nil : 8.5,
                                scoresReady: !name.hasSuffix("-late")))
        #if os(tvOS)
        case "view.search-results", "view.search-results-seerr":
            AllSearchScopesFixture(onResults: mounted)
                .environment(\.plozzSeerConnected, name.hasSuffix("-seerr"))
        #elseif os(iOS)
        case "view.search-results", "view.search-results-seerr":
            ready(MusicSearchFixture.availabilityResults
                .environment(\.plozzSeerConnected, name.hasSuffix("-seerr")))
        #endif
        default:
            EmptyView()
        }
    }

    #if !os(macOS)
    private static let versionChoices = [
        MediaVersion(
            id: "original", name: "🔥 4K UHD\n🎬 Northern Lights (2025)\n🎥 BluRay REMUX · DV | HDR10 · HEVC\n🎧 TrueHD · Atmos · 7.1\n📦 72 GB · 68 Mbps\n🏷️ Aurora",
            fileName: "Northern.Lights.2025.International.Extended.Cut.20th.Anniversary.Restoration.Multi.Audio.2160p.UHD.BluRay.REMUX.DV.HDR10.HEVC.TrueHD.Atmos.7.1-Aurora.mkv",
            height: 2160, bitrate: 68_000_000, sizeBytes: 72_000_000_000, duration: 8470,
            videoCodec: "hevc", videoRange: "DOVIWithHDR10", audioCodec: "truehd", audioChannels: 8, audioProfile: "Atmos"
        ),
        MediaVersion(
            id: "web", name: "📺 WEB-DL · 4K HDR10\n🎧 DD+ 5.1 · English / French\n📦 12 GB",
            fileName: "Northern.Lights.2025.2160p.WEB-DL.HDR10.mkv",
            height: 2160, sizeBytes: 12_000_000_000, duration: 7800,
            videoCodec: "hevc", videoRange: "HDR10", audioCodec: "eac3", audioChannels: 6
        ),
        MediaVersion(id: "hd", fileName: "Northern.Lights.2025.1080p.BluRay.mkv", height: 1080,
                     sizeBytes: 6_000_000_000, duration: 7800, videoCodec: "h264", videoRange: "SDR", audioCodec: "aac", audioChannels: 2)
    ]

    private struct EmbySeerrFixture: View {
        private let profile = Profile(id: "viewer", name: "Alex")
        @State private var service = SeerService(connectionStore: InMemorySeerConnectionStore())

        var body: some View {
            ProfileSeerrSetupView(seer: service, profile: profile, onSelect: { _ in }, onContinue: {})
                .onAppear {
                    service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile], current: { profile })
                    let server = MediaServer(id: "media", name: "Media", baseURL: URL(string: "https://media.example")!, provider: .emby)
                    let user = UserSession(server: server, userID: "viewer", userName: "Alex", deviceID: "fixture", accessToken: "fixture")
                    let account = Account(from: user)
                    service.setupSources = { [.init(scopeID: account.connectionScopeKey, urls: [server.baseURL], mediaServerType: 3)] }
                    service.suggestedAddresses = { [URL(string: "https://requests.example")!] }
                    service.discoverServers = { _ in AsyncStream { $0.finish() } }
                    service.discoveryMethods = { _ in
                        try JSONDecoder().decode(SeerLoginMethods.self, from: Data(#"{"initialized":true,"mediaServerLogin":true,"mediaServerType":3}"#.utf8))
                    }
                    service.prepareEmbySignIn(user, password: "fixture", accounts: [account])
                }
        }
    }

    private struct RatingSourcesFixture: View {
        let online: Set<RatingSource>
        @State private var settings = DetailPageSettings.default

        var body: some View {
            NavigationStack {
                RatingSourcesView(settings: $settings)
                    .environment(\.ratingDiscovery, RatingDiscovery(
                        scope: "ratings-preview", accounts: [], disabledLibraries: [], online: online
                    ))
            }.preferredColorScheme(.dark)
        }
    }
    #endif

    #if os(tvOS)
    private static func recoveryVersions() -> PlayerVersionMenuModel {
        let menu = PlayerVersionMenuModel()
        menu.options = [2160, 1080, 720].map { height in
            .init(version: MediaVersion(id: "\(height)", fileName: "Episode.S01E01.\(height)p.mkv",
                                        height: height, videoCodec: "h264"), isSelected: height == 1080)
        }
        return menu
    }

    private struct MediaListFixture: View {
        let name: String
        @State private var presentation: LibraryPresentationSettingsModel
        private let items: [MediaItem]

        init(name: String) {
            self.name = name
            let settings = LibraryPresentationSettingsModel(store: LibraryPresentationSettingsStore(namespace: "probe-list"))
            settings.settings.usesTVList = !name.hasSuffix("-grid")
            _presentation = State(initialValue: settings)
            let titles = ["Afterglow", "Blue Hour", "Cinder", "Daybreak", "Echoes", "Far North", "Glass Lake",
                          "High Tide", "In Orbit", "Juniper", "Last Light", "Meridian", "Nightfall", "Outpost"]
            let descriptions = [
                "A photographer follows the last light of summer to a remote island, where a forgotten roll of film leads her home.",
                "Two strangers cross paths on the last ferry of the night. By sunrise, neither will be headed where they planned.",
                "When a dormant volcano stirs, a park ranger sets out to find the last hikers on the mountain."
            ]
            var catalog = SearchFixtureCatalog.posters(titles.enumerated().map { index, title in
                var item = MediaItem(id: "list-\(index)", title: title, kind: .movie, productionYear: 2025 - index)
                item.overview = descriptions[index % 3]
                item.genres = [["Drama", "Adventure"], ["Romance", "Drama"], ["Thriller"]][index % 3]
                item.runtime = TimeInterval(6720 + index * 300)
                item.officialRating = index == 1 ? "PG" : "PG-13"
                item.mediaInfo = .init(video: .init(height: 2160, videoRangeType: "HDR10"))
                return (item, UIColor(hue: [0.59, 0.65, 0.02][index % 3], saturation: 0.7, brightness: 0.5, alpha: 1),
                        [UIColor.systemOrange, .systemTeal, .systemYellow][index % 3])
            })
            var episode = MediaItem(id: "next", title: "Secret ending", kind: .episode,
                                    parentTitle: "Winter", seasonNumber: 1, episodeNumber: 2)
            episode.overview = "Hidden episode description"
            episode.allowsTitleBasedMetadataMatching = false
            catalog.append(episode)
            items = catalog
        }

        var body: some View {
            NavigationStack {
                if name.hasPrefix("view.watchlist-") {
                    WatchlistFixture(items: items)
                } else if !name.hasPrefix("view.row-") {
                    LibraryBrowseView(
                        viewModel: LibraryBrowseViewModel(
                            provider: LibraryShowcaseProvider(logo: items[0].posterURL!, titles: items),
                            containerID: "library", containerKind: .movie, initialContentMode: .titles, presentation: presentation
                        ),
                        title: Text("Movies"), spoilerSettings: SpoilerSettings(isEnabled: true), onSelect: { _ in }
                    )
                } else {
                    HomeRowBrowseView(model: HomeRowBrowseModel(title: "Recently Added", snapshot: items),
                                      columns: PlozzMetrics.standard.posterColumns) { item in
                        PosterCardView(item: item) {}
                    }
                    .tvListBrowsing(spoilers: SpoilerSettings(isEnabled: true), select: { _ in })
                }
            }
            .environment(presentation)
            .environment(\.themePalette, .dark)
            .environment(\.colorScheme, .dark)
        }
    }

    private struct WatchlistFixture: View {
        @State private var home: HomeViewModel

        init(items: [MediaItem]) {
            let titles = items.filter { $0.kind == .movie }
            _home = State(initialValue: HomeViewModel(
                accounts: [], profileNamespace: "probe-watchlist", layoutStore: InMemoryHomeLayoutStore(),
                contentStore: InMemoryHomeContentStore(.init(watchlist: titles)),
                isLoadingAllowed: { false }, isSnapshotAccessAllowed: { true }
            ))
        }

        var body: some View {
            WatchlistBrowseView(
                viewModel: home, visibility: .default, spoilerSettings: SpoilerSettings(isEnabled: true), onSelect: { _ in }
            )
        }
    }
    #endif

    #if !os(macOS)
    private struct RatingMarksFixture: View {
        private let ratings: [ExternalRating] = [
            ("mdblist", "MDBList", 79), ("rogerebert", "RogerEbert.com", 100), ("trakt", "Trakt", 80),
            ("myanimelist", "MyAnimeList", 88),
            ("metacriticuser", "Metacritic User", 81), ("simkl", "Simkl", 75), ("whatson", "WhatsOn", 79),
            ("allocine_critics", "AlloCine Critics", 82), ("allocine_users", "AlloCine Users", 74),
            ("betaseries", "BetaSeries", 77), ("senscritique", "SensCritique", 72), ("tvmaze", "TVmaze", 76),
            ("publicmetadb.overall", "PublicMetaDB", 85), ("club", "Film Club", 83)
        ].map { key, name, value in
            ExternalRating(source: .provider, value: Double(value), scale: .outOfHundred,
                           providerDisplay: .init(sourceID: key, name: name, value: "\(value)/100"))
        }

        var body: some View {
            VStack(spacing: 32) {
                RatingsBadgeRow(ratings: ratings).padding(.horizontal, 24)
                ViewThatFits(in: .vertical) {
                    tiles(count: 6)
                    tiles(count: 3)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ThemePalette.dark.backgroundBase.ignoresSafeArea())
            .environment(\.themePalette, .dark)
            .environment(\.colorScheme, .dark)
        }

        private func tiles(count: Int) -> some View {
            DetailInformationSections(item: MediaItem(id: "film", title: "The Coast", kind: .movie), horizontalInset: 24)
                .environment(\.detailInformationRatings, Array(ratings.prefix(count)))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    #endif

    private struct RatingFixture: View {
        let light: Bool
        @State var rating: Double?
        @State var scoresReady: Bool

        var body: some View {
            VStack(spacing: 24) {
                #if os(macOS)
                PersonalRatingMenu(rating: rating, running: false, failure: nil, setRating: { rating = $0 }, retry: {})
                    .controlSize(.large).tint(.primary)
                #else
                RatingsBadgeRow(ratings: [
                    .init(source: .imdb, value: 8.2, scale: .outOfTen),
                    .init(source: .metacritic, value: 81, scale: .outOfHundred),
                    .init(source: .letterboxd, value: 4.1, scale: .outOfFive),
                    .init(source: .provider, value: 85, scale: .outOfHundred,
                          providerDisplay: .init(sourceID: "mdblist", name: "MDBList", value: "85/100"))
                ])
                DetailInformationSections(item: MediaItem(id: "episode", title: "Pilot", kind: .episode), horizontalInset: 24)
                    .environment(\.personalRatingMenu, PersonalRatingMenu(
                        rating: rating, running: false, failure: nil, setRating: {
                            rating = $0
                            scoresReady = true
                        }, retry: {}
                    ))
                    .environment(\.detailInformationRatings, scoresReady ? [
                        ExternalRating(source: .imdb, value: 8.4, scale: .outOfTen, ratingCount: 421),
                        ExternalRating(source: .provider, value: 82, scale: .outOfHundred,
                                       providerDisplay: .init(sourceID: "mdblist", name: "MDBList", value: "82/100")),
                        ExternalRating(source: .tmdb, value: 8, scale: .outOfTen, ratingCount: 107)
                    ] : [])
                #endif
            }
            #if !os(macOS)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background((light ? ThemePalette.light : .dark).backgroundBase.ignoresSafeArea())
            .environment(\.themePalette, light ? .light : .dark)
            .environment(\.colorScheme, light ? .light : .dark)
            #endif
        }
    }

    // Decorative components may have neither a focus target nor an accessibility element.
    private func ready(_ content: some View) -> some View {
        content.onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width > 0 && proxy.size.height > 0
        } action: { visible in
            if visible { mounted() }
        }
    }
}
