import CoreModels
import CoreUI
@testable import FeatureMusic
import FeatureSearchCore
#if os(tvOS)
import FeatureSearch
#else
import FeatureAuth
@testable import AppShelliOS
#endif
import SwiftUI
import UIKit

struct MusicArtistGridFixture: View {
    @State private var controller = AudioPlaybackController()

    var body: some View {
        let provider = ArtistProvider()
        let account = ResolvedAccount(account: Account(id: "music", from: provider.session), provider: provider)
        MusicGridView(
            viewModel: MusicGridViewModel(context: MusicContext(accounts: [account]), kind: .artist),
            controller: controller, onSelectRoute: { _ in }
        )
        .environment(\.plozzCardFocusStyle, .system)
        .environment(\.colorScheme, .dark)
        .background(.black)
    }
}

struct MusicSearchFixture: View {
    #if os(iOS)
    private static let appModel: PlozziOSAppModel = {
        SyncSetupFeatureFlag().isEnabled = false
        return PlozziOSAppModel(accountStore: AccountStore(secureStore: InMemorySecureStore()))
    }()
    static var availabilityResults: some View {
        let items = SearchFixtureCatalog.items.enumerated().map { i, sample in
            MediaItem(id: "film-\(i)", title: sample.title, kind: i == 0 ? .series : .movie,
                      productionYear: sample.productionYear, posterURL: sample.posterURL,
                      allowsTitleBasedMetadataMatching: false,
                      availability: i == 0 ? .unknown : (i == 1 ? .pending : nil),
                      locallyValidatedPlayableSource: i == 2)
        }
        return NavigationStack {
            PlozziOSSearchResults(sections: [
                .init(kind: .topResults, items: items),
                .init(kind: .notInLibrary, items: Array(items.prefix(2)))
            ], selection: .topResults, headerHeight: 0, musicAccounts: [],
            recordItem: { _ in }, openPerson: { _ in }, openMusic: { _ in }, onSelect: { _ in })
        }
        .environment(appModel)
        .environment(\.themePalette, .dark)
        .environment(\.plozzMetrics, .touch(density: .standard))
        .preferredColorScheme(.dark)
    }
    #endif
    @State private var model: SearchViewModel
    @State private var controller = AudioPlaybackController()
    @State private var selection: MusicSearchSelection?
    @State private var scope = SearchSection.Kind.topResults
    private let context: MusicContext

    init(query: String = "Aurora") {
        let provider = ArtistProvider()
        let account = ResolvedAccount(account: Account(id: "music", from: provider.session), provider: provider)
        let libraries = ["music": ["records"]]
        context = MusicContext(accounts: [account], visibleLibraryIDs: libraries)
        let search = SearchViewModel(accounts: [account], debounceMilliseconds: 0, musicLibraries: { libraries })
        search.query = query
        _model = State(initialValue: search)
    }

    var body: some View {
        NavigationStack {
            results
                .navigationDestination(item: $selection) { hit in
                    MusicSearchDestination(selection: hit, context: context, controller: controller,
                                           authenticatedHTTPResolver: OfflineResolver(), showNowPlaying: .constant(false))
                }
        }
        .preferredColorScheme(.dark)
        .environment(\.plozzCardFocusStyle, .system)
        #if os(iOS)
        .environment(Self.appModel)
        .environment(\.themePalette, .dark)
        .environment(\.plozzMetrics, .touch(density: .standard))
        #endif
    }

    @ViewBuilder private var results: some View {
        #if os(tvOS)
        SearchView(viewModel: model, isActive: true, hasBrowse: false, musicCard: { hit in
            AnyView(MusicSearchResultView(hit: hit, accounts: context.accounts) { open(hit) })
        }, browse: { _ in EmptyView() }, onSelect: { _ in })
        #else
        PlozziOSSearchResults(sections: model.state.value ?? [], selection: scope, headerHeight: 0, musicAccounts: context.accounts,
                              recordItem: { _ in }, openPerson: { _ in }, openMusic: open, onSelect: { scope = $0 })
            .task { await model.search() }
        #endif
    }

    private func open(_ hit: MusicSearchHit) {
        MusicSearchSelection.open(hit, context: context, controller: controller, authenticatedHTTPResolver: OfflineResolver(),
                                  isAuthorized: { true }, showNowPlaying: {}, push: { selection = $0 })
    }

    private struct OfflineResolver: AuthenticatedHTTPResourceResolving {
        func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL { throw AppError.notFound }
    }
}

struct ArtistProvider: MediaProvider, MusicSearchProvider {
    var albumPlayback = false
    let kind = ProviderKind.jellyfin
    let session = UserSession(
        server: MediaServer(id: "music", name: "Music", baseURL: URL(string: "https://music.invalid")!, provider: .jellyfin),
        userID: "listener", userName: "Listener", deviceID: "fixture", accessToken: ""
    )

    func musicItems(in containerID: String, kind: MusicItemKind, page: PageRequest) async throws -> MusicPage {
        if albumPlayback, kind == .playlist {
            let playlists = ["Daybreak", "Evening", "Focus", "Midnight", "Radio", "Summer", "Travel", "Weekend"]
                .map { MusicPlaylist(id: $0, title: $0, artworkURL: Self.playlistCover, trackCount: 12, totalDuration: 1440) }
            return MusicPage(playlists: playlists, totalCount: playlists.count)
        }
        if albumPlayback, kind != .album { return MusicPage() }
        if albumPlayback { return MusicPage(albums: [album], totalCount: 1) }
        if kind == .album, containerID == "artist" { return MusicPage(albums: [album], totalCount: 1) }
        guard kind == .artist else { throw AppError.notFound }
        let count = 181
        let artists = (page.startIndex..<min(count, page.startIndex + page.limit)).map { index in
            MusicArtist(id: "\(index)", name: String(format: "Artist %03d", index + 1), artworkURL: Self.artwork)
        }

        return MusicPage(artists: artists, startIndex: page.startIndex, totalCount: count)
    }

    private var album: MusicAlbum {
        if albumPlayback {
            return MusicAlbum(id: "album", title: "Northern Lights", artistName: "The Sky", year: 2026,
                              artworkURL: Self.artwork, trackCount: 12, totalDuration: 1440)
        }
        return MusicAlbum(id: "album", title: "The Gods We Can Touch", artistName: "Aurora", artworkURL: Self.artwork)
    }

    func recentlyPlayed(limit: Int) async throws -> [MusicAlbum] {
        guard albumPlayback else { return [] }
        return [album] + ["Sunrise", "Twilight", "Cloud Nine", "Dusk", "Skyline", "White Night"].map {
            MusicAlbum(id: $0, title: $0, artistName: "The Sky", artworkURL: Self.artwork)
        }
    }

    func tracks(in containerID: String) async throws -> [MusicTrack] {
        if albumPlayback {
            return ["Sunrise", "Cloud Trail", "Blue", "Snow", "Light", "Wings", "City", "Rain", "Night", "Tide", "Moon", "Dawn"]
                .enumerated().map { index, title in
                    MusicTrack(id: "track-\(index)", title: "\(title) (Instrumental)", albumTitle: album.title,
                               albumID: album.id, artistName: album.artistName, trackNumber: index + 1,
                               duration: 120, artworkURL: Self.artwork)
                }
        }
        return [MusicTrack(id: "song", title: "Giving In to the Love", artistName: "Aurora", artworkURL: Self.artwork)]
    }

    func searchMusic(query: String, limit: Int, libraryIDs: [String]?) async throws -> MusicPage {
        guard query.hasPrefix("Aurora"), libraryIDs == ["records"] else { return MusicPage() }
        var result = album
        result.artworkURL = Self.albumResource
        return MusicPage(artists: [.init(id: "artist", name: "Aurora", artworkURL: Self.artwork)],
                         albums: [result], tracks: try await tracks(in: "album"),
                         playlists: [.init(id: "list", title: "Aurora Essentials", artworkURL: Self.artwork)])
    }

    private static let albumResource = URL(string: "https://music.invalid/album/cover")!
    private static let albumCover = image(symbol: "opticaldisc", color: .systemPink, height: 180)
    func ownsPersistedImageURL(_ url: URL) -> Bool { url == Self.albumResource }
    func reauthenticatedImageURL(_ url: URL, maxWidth: Int?) -> URL? {
        ownsPersistedImageURL(url) ? Self.albumCover : nil
    }

    private static let artwork = image(symbol: "music.mic", color: .systemIndigo, height: 180)
    private static let playlistCover = image(symbol: "music.note.list", color: .systemOrange, height: 180)
    private static let movie = image(symbol: "film", color: .systemTeal, height: 270)
    private static let show = image(symbol: "tv", color: .systemPurple, height: 270)

    private static func image(symbol: String, color: UIColor, height: CGFloat) -> URL {
        let url = URL.temporaryDirectory.appendingPathComponent("search-\(symbol).png")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 180, height: height)).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 180, height: height))
            UIImage(systemName: symbol)?.withTintColor(.white, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(x: 50, y: height / 2 - 40, width: 80, height: 80))
        }
        guard let bytes = image.pngData() else { preconditionFailure("Missing artist artwork") }
        do { try bytes.write(to: url) }
        catch { preconditionFailure("Unable to prepare artist artwork: \(error)") }
        return url
    }

    func musicLibraries() async throws -> [MediaLibrary] { [] }
    func audioPlaybackInfo(for trackID: String, queueContext: [String]?) async throws -> AudioPlaybackRequest {
        guard albumPlayback, let track = try await tracks(in: album.id).first(where: { $0.id == trackID }) else {
            throw AppError.notFound
        }
        return try AudioPlaybackRequest(track: track, playbackSource: .authenticatedHTTP(.init(
            provider: .jellyfin, accountID: "music", credentialRevision: .init(), itemID: trackID,
            deliveryMode: .directFile, purpose: .audioStream,
            resource: .init(pathBase: .serverRoot, path: "/Audio/\(trackID)")
        )))
    }
    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage { throw AppError.notFound }
    func search(query: String, limit: Int) async throws -> [MediaItem] {
        let titles = ["Aurora Borealis", "Aurora Nights", "Chasing Aurora", "Northern Lights", "Polar Skies",
                      "After Midnight", "Winter Light", "The Expedition", "Over the Horizon", "Arctic Dawn"]
        return titles.enumerated().map { index, title in
            let movie = index.isMultiple(of: 2)
            return MediaItem(id: "video-\(index)", title: title, kind: movie ? .movie : .series,
                             posterURL: movie ? Self.movie : Self.show, libraryID: "films")
        }
    }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}
