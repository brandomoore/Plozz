import CoreModels
import CoreUI
import FeatureHomeCore
import SwiftUI
import UIKit
#if os(tvOS)
import FeatureHome
#else
import FeatureAuth
@testable import AppShelliOS
#endif

/// Uses production detail views and lifecycle delivery; only server data and
/// the five-minute waiting period are replaced for bounded interaction tests.
struct ContentRefreshReturnFixture: View {
    private let provider: RefreshReturnProvider
    @State private var coordinator: ContentRefreshCoordinator
    @State private var covered = false
    @State private var playedItem: MediaItem?
    @State private var stops = 0
    private let staleEpisodeReads = ProcessInfo.processInfo.arguments.contains("--stale-episode-reads")
    private let explicitFourthEpisode = ProcessInfo.processInfo.arguments.contains("--refresh-enter-fourth-episode")
    private let pendingLatest: AsyncStream<Void>.Continuation?
    private let pendingFeedHome: PendingFeedHome?
    @State private var trailer = HeroTrailerController()
    @State private var background = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore(
        HeroBackgroundSettings(homeTrailerEnabled: false, detailMode: .off)
    ))
    #if os(tvOS)
    @State private var detail: ItemDetailViewModel
    #else
    @State private var app: PlozziOSAppModel
    @State private var sidebar = PlozziOSSidebarGeometryModel()
    #endif

    init() {
        let held = ProcessInfo.processInfo.arguments.contains("--hold-recently-added")
            ? AsyncStream<Void>.makeStream() : nil
        pendingLatest = held?.continuation
        let provider = RefreshReturnProvider(
            isSeries: ProcessInfo.processInfo.arguments.contains("--refresh-series"), latestGate: held?.stream
        )
        self.provider = provider
        let leaf = ContentRefreshRule(
            foregroundAfter: 1, surfaceReturnAfter: 1, action: .refreshWatchStateOnly
        )
        _coordinator = State(initialValue: ContentRefreshCoordinator(profile: .init(
            home: .init(foregroundAfter: 1, surfaceReturnAfter: 1, action: .reloadHome),
            seriesDetail: .init(foregroundAfter: 1, surfaceReturnAfter: 1, action: .reloadSeriesContext),
            episodeDetail: leaf, movieDetail: leaf
        )))
        #if os(tvOS)
        _detail = State(initialValue: ItemDetailViewModel(
            provider: provider, itemID: provider.seed.id, initialItem: provider.seed,
            sourceAccountID: "refresh-fixture", onlineTrailerResolver: { _ in [] }
        ))
        pendingFeedHome = held == nil ? nil : PendingFeedHome(provider: provider)
        #else
        SyncSetupFeatureFlag().isEnabled = false
        let store = AccountStore(secureStore: InMemorySecureStore())
        let model = PlozziOSAppModel(accountStore: store, profileStore: ProfileStore(defaults: .standard))
        let profile = model.profiles.add(name: "Refresh fixture", isAwaitingSetup: false)
        model.profiles.select(profile.id)
        model.refreshActiveProfileSettings()
        model.accountsProviders.registry.register(provider.kind) { _ in provider }
        do {
            try store.add(Account(id: "refresh-fixture", from: provider.session), token: "fixture")
        } catch {
            preconditionFailure("Unable to configure refresh fixture: \(error)")
        }
        model.profiles.setActiveAccountIDs(["refresh-fixture"], for: profile.id)
        model.accountsProviders.tokenResolver = { _ in "fixture" }
        model.accountsProviders.reloadAccounts()
        if held != nil {
            model.profiles.markFirstRunProfileSetupComplete()
            model.selectProfile(profile.id)
            precondition(model.allowsHomeContentLoading, "Pending-feed fixture needs an authorized Home")
        }
        model.settings.heroBackground.settings.detailMode = .off
        model.metadataProviderSettingsModel.settings = MetadataProviderSettings(
            orderMode: .custom, preferOnlineArtwork: false,
            disabledOrder: MetadataSourceAttribution.all.map(\.id)
        )
        _app = State(initialValue: model)
        pendingFeedHome = held == nil ? nil : PendingFeedHome(provider: provider, app: model)
        #endif
    }

    var body: some View {
        NavigationStack {
            Group {
                if let pendingFeedHome {
                    pendingFeedHome
                } else {
                    detailContent
                }
            }
                #if os(iOS)
                .toolbar {
                    ToolbarItem(placement: .automatic) {
                        coverButton
                    }
                }
                #endif
                .navigationDestination(isPresented: $covered) {
                    VStack {
                        if let playedItem, staleEpisodeReads || explicitFourthEpisode {
                            Text(verbatim: "\(playedItem.id)@\(Int(playedItem.resumePosition ?? 0))")
                                .accessibilityIdentifier("refresh-play-receipt")
                        }
                        Button("Return to title") {
                            if staleEpisodeReads, let playedItem {
                                stops += 1
                                let finished = stops > 1
                                MediaItemMutation(
                                    itemIDs: [playedItem.id], scopedItemIDs: ["refresh-fixture:\(playedItem.id)"],
                                    played: finished, resumePosition: finished ? 0 : 600,
                                    playedPercentage: finished ? 1 : 0.33, item: playedItem
                                ).post()
                            }
                            covered = false
                        }
                        .accessibilityIdentifier("refresh-return")
                    }
                    .onAppear { if !staleEpisodeReads { provider.advanceServerState() } }
                }
        }
        #if os(iOS)
        .environment(app)
        .environment(sidebar)
        #endif
        .environment(coordinator)
        .environment(trailer)
        .environment(background)
        .environment(\.themePalette, .dark)
        .environment(\.locale, Locale(identifier: "en_US"))
        .preferredColorScheme(.dark)
        .onDisappear { pendingLatest?.finish() }
        .background(ContentRefreshLifecycleReader(coordinator: coordinator))
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            provider.advanceServerState()
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        #if os(tvOS)
        ItemDetailView(viewModel: detail, onPlay: { item in
            playedItem = item
            covered = true
        }, onSelectChild: { _ in }, initialEpisode: explicitFourthEpisode ? provider.episode(4, advanced: false) : nil)
        #else
        PlozziOSItemDetailView(appModel: app, provider: provider, item: provider.seed)
        #endif
    }

    private var coverButton: some View {
        Button("Cover title") { covered = true }
            .accessibilityIdentifier("refresh-cover")
    }
}

@MainActor
private struct PendingFeedHome: View {
    @State private var model: HomeViewModel
    private let visibility: HomeLibraryVisibilityModel
    #if os(tvOS)
    private let hero = HeroSettingsModel(store: InMemoryHeroSettingsStore())
    @State private var selected: MediaItem?
    #else
    let app: PlozziOSAppModel
    #endif

    #if os(tvOS)
    init(provider: RefreshReturnProvider) {
        visibility = HomeLibraryVisibilityModel(store: HomeLibraryVisibilityStore(namespace: UUID().uuidString))
        _model = State(initialValue: Self.prepare(provider, visibility: visibility))
        hero.settings.isEnabled = false
    }
    #else
    init(provider: RefreshReturnProvider, app: PlozziOSAppModel) {
        self.app = app
        visibility = app.settings.homeVisibility
        app.settings.hero.settings.isEnabled = false
        _model = State(initialValue: Self.prepare(provider, visibility: visibility))
    }
    #endif

    private static func prepare(_ provider: RefreshReturnProvider, visibility: HomeLibraryVisibilityModel) -> HomeViewModel {
        let single = CollectionSection(id: "saved", name: "Saved picks", sources: [.init(home: .watchlist)])
        let mixed = CollectionSection(id: "mixed", name: "Saved and new", sources: [.init(home: .watchlist), .init(home: .recentlyAdded)])
        let catalog = HomeSectionCatalog(libraries: [])
        do {
            for row in [single, mixed] { try visibility.saveCollectionSection(row, catalog: catalog) }
        } catch { preconditionFailure("Could not configure pending-feed Home: \(error)") }
        let choices = catalog.availableChoices(in: visibility.visibility)
        visibility.applyRows(.init(enabled: [single.rowID, mixed.rowID], disabled: HomeRowChoice.shared.map(\.id)), choices: choices)
        return HomeViewModel(
            accounts: [.init(account: .init(id: "refresh-fixture", from: provider.session), provider: provider)],
            layoutStore: InMemoryHomeLayoutStore(), contentStore: InMemoryHomeContentStore(),
            currentVisibility: { visibility.visibility }
        )
    }

    var body: some View {
        #if os(tvOS)
        HomeView(viewModel: model, visibility: visibility, heroSettings: hero,
                 heroBackground: .init(store: InMemoryHeroBackgroundSettingsStore()), heroTrailerController: .init(),
                 heroIsFrontmost: true, heroRuntime: .init(), onSelectItem: { selected = $0.item },
                 onPlayItem: { _ in }, onSelectLibrary: { _ in }, onBrowse: { _ in })
            .navigationDestination(item: $selected) { item in Text(verbatim: "Selected \(item.title)") }
        #else
        PlozziOSHomeView(appModel: app, viewModel: model, onAddServer: {}, onShowSettings: {})
        #endif
    }
}

private final class RefreshReturnProvider: MediaProvider, SeriesResumeProviding, WatchlistProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var advanced = false
    let isSeries: Bool
    let latestGate: AsyncStream<Void>?

    init(isSeries: Bool, latestGate: AsyncStream<Void>?) {
        self.isSeries = isSeries
        self.latestGate = latestGate
    }
    func advanceServerState() { lock.withLock { advanced = true } }
    var kind: ProviderKind { .jellyfin }
    var session: UserSession {
        UserSession(
            server: .init(id: "refresh-fixture", name: "Refresh fixture",
                          baseURL: URL(string: "https://fixture.invalid")!, provider: kind),
            userID: "fixture", userName: "Fixture", deviceID: "fixture", accessToken: ""
        )
    }
    var seed: MediaItem {
        MediaItem(
            id: "refresh-title", title: "Refresh verification", kind: isSeries ? .series : .movie,
            runtime: 1800, allowsTitleBasedMetadataMatching: false, sourceAccountID: "refresh-fixture"
        )
    }
    func episode(_ number: Int, advanced: Bool) -> MediaItem {
        MediaItem(
            id: "episode-\(number)", title: "Episode \(number)", kind: .episode,
            seasonNumber: 1, episodeNumber: number, seriesID: seed.id, seasonID: "season",
            runtime: 1800, resumePosition: advanced && number == 2 ? 300 : nil,
            isPlayed: advanced && number == 1,
            allowsTitleBasedMetadataMatching: false, sourceAccountID: "refresh-fixture"
        )
    }
    func item(id: String) async throws -> MediaItem {
        guard id == seed.id else { throw AppError.notFound }
        var item = seed
        if !isSeries, lock.withLock({ advanced }) {
            item.resumePosition = 900
            item.playedPercentage = 0.5
        }
        return item
    }
    func children(of itemID: String) async throws -> [MediaItem] {
        guard isSeries else { return [] }
        if itemID == seed.id {
            return [MediaItem(
                id: "season", title: "Season 1", kind: .season, seasonNumber: 1, seriesID: seed.id,
                allowsTitleBasedMetadataMatching: false, sourceAccountID: "refresh-fixture"
            )]
        }
        guard itemID == "season" else { throw AppError.notFound }
        let advanced = lock.withLock { advanced }
        return (1...4).map { episode($0, advanced: advanced) }
    }
    func resumeEpisode(inSeries seriesID: String) async throws -> MediaItem? {
        let advanced = lock.withLock { advanced }
        return episode(advanced ? 2 : 1, advanced: advanced)
    }
    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] {
        if let latestGate { for await _ in latestGate {} }
        try Task.checkCancellation()
        return []
    }
    func watchlist() async throws -> [MediaItem] { latestGate == nil ? [] : [seed] }
    func setWatchlisted(_ on: Bool, item: MediaItem) async throws { throw AppError.notFound }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}
