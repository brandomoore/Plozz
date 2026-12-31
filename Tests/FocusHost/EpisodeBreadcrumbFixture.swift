import CoreModels
import CoreUI
import FeatureHome
import FeatureHomeCore
import FeatureSettings
import MetadataKit
import Observation
import SeerService
import SwiftUI
import UIKit

struct EpisodeBreadcrumbFixture: View {
    @State private var path: [MediaItem] = []
    @State private var entered = false
    @State private var model = EpisodeBreadcrumbModel()
    @State private var playCount = 0
    @State private var playedItemID: String?
    @State private var requestCount = 0
    @State private var requestService: SeerService?
    private let seriesNavigation = ProcessInfo.processInfo.arguments.contains("--series-navigation")
    private var focusStyle: CardFocusStyle {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--outlined") { return .outlined }
        if arguments.contains("--highlight") { return .highlight }
        return .system
    }

    var body: some View {
        NavigationStack(path: $path) {
            Button(model.provider.movie ? "Go to Movie" : "Go to Episode") {
                if model.provider.movie {
                    let movie = model.provider.series
                    withCinematicDetailNavigation(for: movie) { path.append(movie) }
                } else {
                    path.append(model.provider.episode)
                }
            }
                .navigationDestination(for: MediaItem.self) { item in
                    ItemDetailView(
                        viewModel: item.kind == .episode ? model.episode : model.show,
                        onPlay: { playedItemID = $0.id; playCount += 1 }, onSelectChild: { path.append($0) },
                        onNavigate: { path.append($0) },
                        seerConnected: model.provider.isDiscovery,
                        onRequest: movieRequest,
                        requestAvailabilityRefresh: requestAvailabilityRefresh,
                        onRequestSeasons: requestSeasons
                    )
                    .environment(model.trailer)
                    .environment(model.background)
                    .mediaItemActionHandler(model.actions)
                    .environment(\.seasonRequestContextID, model.actions.contextID)
                    .overlay(alignment: .topTrailing) {
                        if ProcessInfo.processInfo.arguments.contains("--manual-movie-entry")
                            || ProcessInfo.processInfo.arguments.contains("--row-drift")
                            || ProcessInfo.processInfo.arguments.contains("--movie-cast-landing") {
                            MovieOpeningProbe().frame(width: 2, height: 2)
                        }
                        if !model.provider.movie {
                            Text(verbatim: "\(item.id)|\(item.seasonID ?? "-")|\(item.sourceAccountID ?? "-")")
                                .accessibilityIdentifier("breadcrumb-route")
                                .allowsHitTesting(false)
                        }
                    }
                }
        }
        .background {
            if let requestService {
                Color.clear.seerRequestDestination(requestService)
            }
        }
        .overlay(alignment: .topLeading) {
            if ProcessInfo.processInfo.arguments.contains("--episode-menu") {
                VStack {
                    Text(verbatim: model.actions.performedActions.isEmpty
                         ? "none" : model.actions.performedActions.joined(separator: ","))
                        .accessibilityIdentifier("episode-menu-performed-actions")
                    Text(verbatim: "\(playCount)")
                        .accessibilityIdentifier("episode-menu-play-count")
                }
                .allowsHitTesting(false)
            }
            if ProcessInfo.processInfo.arguments.contains("--delayed-series-entry") || model.provider.isDiscovery {
                VStack {
                    Text(verbatim: "\(playCount)").accessibilityIdentifier("detail-entry-play-count")
                    if let playedItemID {
                        Text(verbatim: playedItemID).accessibilityIdentifier("detail-entry-play-item")
                    }
                    Text(verbatim: "\(requestCount)").accessibilityIdentifier("detail-entry-request-count")
                    Text(verbatim: model.hasLoadedEpisodes ? "ready" : "loading")
                        .accessibilityIdentifier("detail-entry-load-state")
                    Text(verbatim: model.actions.contextID).accessibilityIdentifier("detail-entry-context")
                }
                .allowsHitTesting(false)
            }
        }
        .environment(\.themePalette, .dark)
        .environment(\.plozzCardFocusStyle, focusStyle)
        .environment(\.plozzCardCaptionSettings, CardCaptionSettings(
            episodeDescriptionsOnFocus: ProcessInfo.processInfo.arguments.contains("--descriptions-on-focus")
        ))
        .preferredColorScheme(.dark)
        .detailNavigationZoom(isEnabled: !ProcessInfo.processInfo.arguments.contains("--manual-movie-entry")
                              || ProcessInfo.processInfo.arguments.contains("--zoom-movie-entry"))
        .background {
            if ProcessInfo.processInfo.arguments.contains("--trace-menu-appearance") {
                MenuAppearanceProbe()
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
            }
        }
        .task {
            guard !entered else { return }
            entered = true
            if seriesNavigation {
                await model.prepareRelated()
                if ProcessInfo.processInfo.arguments.contains("--silo-requests") {
                    let profile = Profile(id: UUID().uuidString, name: "Viewer")
                    let service = SeerService(connectionStore: InMemorySeerConnectionStore(
                        connection: .init(baseURL: URL(string: "https://seerr.invalid")!, apiKey: "fixture")
                    ))
                    service.configureProfiles(store: InMemorySeerAccountConnectionStore(),
                                              profiles: [profile], current: { profile })
                    let provider = model.provider
                    let scope = MediaRequestServers(profile: profile, accounts: [
                        .init(account: Account(from: provider.session), provider: provider)
                    ])
                    await service.refreshRequestServers(scope) { scope }
                    requestService = service
                }
                if ProcessInfo.processInfo.arguments.contains("--manual-movie-entry") { return }
                DetailTransitionNavigation.prepare(for: model.provider.series)
                path.append(model.provider.series)
                return
            }
            if ProcessInfo.processInfo.arguments.contains("--from-show") {
                path.append(model.provider.series)
            }
            path.append(model.provider.episode)
        }
        .task {
            guard ProcessInfo.processInfo.arguments.contains("--refresh-episode-progress") else { return }
            for revision in 0..<1000 {
                do { try await Task.sleep(for: .milliseconds(250)) }
                catch { return }
                model.show.applyWatchedState(MediaItemMutation(
                    itemIDs: ["episode-1", "episode-2", "episode-3"],
                    resumePosition: Double(revision % 2 + 1) / 10
                ))
            }
        }
    }

    private var movieRequest: ((MediaItem) async -> MediaRequestActionResult)? {
        guard let requestService else { return nil }
        return { item in
            let outcome = await requestService.request(item)
            if case let .success(status) = outcome {
                requestCount += 1
                return .success(status)
            }
            return .init()
        }
    }

    private var requestAvailabilityRefresh: (@Sendable (MediaItem) async -> MediaRequestAvailability?)? {
        guard model.provider.isDiscovery else { return nil }
        return { _ in
            do { try await Task.sleep(for: .seconds(16)) }
            catch { return nil }
            if ProcessInfo.processInfo.arguments.contains("--fail-season-lookup") { return nil }
            return MediaRequestAvailability(status: .unknown, seasons: [
                .init(number: 1, title: "Season 1", status: .unknown),
                .init(number: 2, title: "Season 2", status: .unknown)
            ])
        }
    }

    private var requestSeasons: ((MediaItem, [Int]) async -> MediaRequestActionResult)? {
        guard model.provider.isDiscovery else { return nil }
        return { _, _ in
            requestCount += 1
            return .success(.pending)
        }
    }
}

private struct MovieOpeningProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
        private var link: CADisplayLink?
        private var maximum: CGFloat = 0
        private weak var page: UIScrollView?
        private var horizontalStart: CGFloat?
        private let measuresHorizontalMoves = ProcessInfo.processInfo.arguments.contains("--row-drift")
        private let measuresCast = ProcessInfo.processInfo.arguments.contains("--movie-cast-landing")
        private var startingOffset: CGFloat = 0

        override func didMoveToWindow() {
            super.didMoveToWindow()
            link?.invalidate()
            NotificationCenter.default.removeObserver(self)
            guard window != nil else { return }
            if measuresHorizontalMoves || measuresCast {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(moved(_:)), name: UIFocusSystem.didUpdateNotification, object: nil
                )
            }
            isAccessibilityElement = true
            accessibilityIdentifier = "movie-open-drift"
            accessibilityTraits = .staticText
            link = CADisplayLink(target: self, selector: #selector(sample))
            link?.add(to: .main, forMode: .common)
        }

        @objc private func moved(_ notification: Notification) {
            guard let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext else { return }
            if measuresCast {
                guard context.focusHeading.contains(.down), let page, let layer = page.layer.presentation() else { return }
                startingOffset = layer.bounds.minY + page.adjustedContentInset.top
                maximum = startingOffset
                accessibilityValue = nil
                return
            }
            guard !context.focusHeading.intersection([.left, .right]).isEmpty,
                  horizontalStart == nil, let page else { return }
            horizontalStart = page.layer.presentation()?.bounds.minY
            maximum = 0
        }

        @objc private func sample() {
            guard let window else { return }
            if page == nil {
                var stack = [window as UIView]
                while let view = stack.popLast() {
                    if let scroll = view as? UIScrollView, scroll.bounds.height >= 900, scroll.contentSize.height > 1080 {
                        page = scroll
                        break
                    }
                    stack.append(contentsOf: view.subviews)
                }
            }
            guard let page, let layer = page.layer.presentation() else { return }
            if measuresCast {
                if (200...650).contains(page.bounds.minY - layer.bounds.minY), accessibilityLabel != "travelled" {
                    accessibilityLabel = "travelled"
                }
                // A rapid reversal can start partway back from Related. Only
                // motion beyond both endpoints is an overshoot.
                let offset = layer.bounds.minY + page.adjustedContentInset.top
                maximum = max(maximum, offset)
                accessibilityValue = "\(Int((maximum - max(startingOffset, offset)).rounded()))"
                return
            }
            if measuresHorizontalMoves && horizontalStart == nil { return }
            maximum = max(maximum, abs(layer.bounds.minY - (horizontalStart ?? -page.adjustedContentInset.top)))
            accessibilityValue = "\(Int(maximum.rounded()))"
        }
    }
}

@MainActor
private final class EpisodeBreadcrumbModel {
    let provider: EpisodeBreadcrumbProvider
    let episode: ItemDetailViewModel
    let show: ItemDetailViewModel
    let relatedStore = RelatedTitlesStore(directory: nil)
    let actions = EpisodeBreadcrumbActions()
    let trailer = HeroTrailerController()
    let background = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore(
        HeroBackgroundSettings(homeTrailerEnabled: false, detailMode: .off)
    ))

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        provider = EpisodeBreadcrumbProvider(
            movie: arguments.contains("--movie-browser"),
            trailer: arguments.contains("--movie-trailer"),
            isUpcoming: arguments.contains("--upcoming"),
            hasBrowser: arguments.contains("--series-navigation"),
            delaysChildren: arguments.contains("--delayed-series-entry"),
            isDiscovery: arguments.contains("--request-primary"),
            castCount: arguments.contains("--cast-empty") ? 0
                : arguments.contains("--cast-single") ? 1
                : arguments.contains("--long-cast") ? 24 : 12,
            relatedCount: arguments.contains("--related-empty") ? 0 : (arguments.contains("--related-single") ? 1 : 3)
        )
        if provider.movie { EpisodeBreadcrumbProvider.seedMovieBackdrop() }
        episode = Self.detail(provider.episode, provider: provider)
        let related = provider.related
        let loader = RelatedTitlesLoader(
            resolver: RelatedTitlesResolver(providers: []), store: relatedStore,
            search: { _, _ in related }
        )
        var seed = provider.series
        if arguments.contains("--manual-movie-entry") {
            seed.people = []
            seed.overview = nil
        }
        show = Self.detail(seed, provider: provider, relatedTitlesLoader: loader)
    }

    var hasLoadedEpisodes: Bool {
        if case .loaded = show.seasonLoadState(for: "season-2") { return true }
        return false
    }

    func prepareRelated() async {
        await relatedStore.store(RelatedTitlesRecord(
            seedKey: MetadataQuery(provider.series).seriesScoped.enrichmentCacheKey,
            titles: provider.related.map {
                RelatedTitle(title: $0.title, year: nil, kind: .series,
                             providerIDs: $0.providerIDs, source: .tmdb)
            },
            refreshedAt: Date()
        ))
    }

    private static func detail(
        _ item: MediaItem, provider: EpisodeBreadcrumbProvider,
        relatedTitlesLoader: RelatedTitlesLoader? = nil
    ) -> ItemDetailViewModel {
        ItemDetailViewModel(
            provider: provider.isDiscovery ? nil : provider, itemID: item.id, initialItem: item,
            isDiscoveryItem: provider.isDiscovery,
            discoveryStatusRefresh: { _ in
                ProcessInfo.processInfo.arguments.contains("--movie-available") ? .init(status: .available) : nil
            },
            externalMetadataResolver: { _, region in
                ExternalTitleMetadata(enrichment: MetadataEnrichment(),
                                      availability: ExternalTitleAvailability(regionCode: region))
            },
            sourceAccountID: "breadcrumb-account",
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            alternateProviderResolver: { $0 == "breadcrumb-account" ? provider : nil },
            crossServerSourceResolver: { item in
                guard item.availability == .available else { return .init() }
                return .init(sources: [.init(accountID: "breadcrumb-account", itemID: "local", kind: .movie)])
            }, relatedTitlesLoader: relatedTitlesLoader
        )
    }
}

@MainActor @Observable
private final class EpisodeBreadcrumbActions: MediaItemActionHandling {
    var contextID = "original"
    var performedActions: [String] = []

    func actions(for item: MediaItem, context: MediaItemActionContext) -> [MediaItemAction] {
        if ProcessInfo.processInfo.arguments.contains("--delayed-series-entry") { return [.addToWatchlist] }
        return MediaItemActionCatalog.actions(
            for: item, supportsWatchState: ProcessInfo.processInfo.arguments.contains("--episode-menu"),
            supportsWatchlist: ProcessInfo.processInfo.arguments.contains("--episode-menu"),
            supportsMetadataRefresh: ProcessInfo.processInfo.arguments.contains("--episode-menu"),
            context: context
        )
    }
    func perform(_ action: MediaItemAction, on item: MediaItem, context: MediaItemActionContext) {
        performedActions.append(action.rawValue)
        if ProcessInfo.processInfo.arguments.contains("--change-context-on-watchlist") {
            contextID = "changed"
        }
    }
}

private struct MenuAppearanceProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> MenuAppearanceObserver {
        let view = MenuAppearanceObserver()
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "episode-menu-appearance-result"
        view.accessibilityLabel = "Menu appearance trace"
        view.accessibilityValue = "pending"
        return view
    }

    func updateUIView(_ uiView: MenuAppearanceObserver, context: Context) {}
}

private final class MenuAppearanceObserver: UIView {
    private var timer: Timer?
    private var firstFrame: CFTimeInterval?
    private var deadline: CFTimeInterval = 0
    private var lists: Set<ObjectIdentifier> = []
    private var labels: Set<ObjectIdentifier> = []
    private var minimumOpacity: Float = 1
    private var samples = 0

    override func didMoveToWindow() {
        super.didMoveToWindow()
        timer?.invalidate()
        guard window != nil else { return }
        deadline = CACurrentMediaTime() + 30
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func sample() {
        let now = CACurrentMediaTime()
        var foundMenu = false
        func visit(_ view: UIView, insideMenu: Bool) {
            let name = String(describing: type(of: view))
            let menu = insideMenu || name.contains("ContextMenu")
            if menu {
                if view is UICollectionView {
                    foundMenu = true
                    lists.insert(ObjectIdentifier(view))
                    minimumOpacity = min(minimumOpacity, view.layer.presentation()?.opacity ?? view.layer.opacity)
                }
                if let label = view as? UILabel, label.text?.isEmpty == false {
                    labels.insert(ObjectIdentifier(label))
                }
            }
            for child in view.subviews { visit(child, insideMenu: menu) }
        }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows { visit(window, insideMenu: false) }
        }
        if foundMenu {
            if firstFrame == nil { firstFrame = now }
            samples += 1
        }
        if now > deadline || firstFrame.map({ now - $0 > 2 }) == true {
            timer?.invalidate()
            timer = nil
            do {
                let summary: [String: Any] = [
                    "lists": lists.count, "labels": labels.count,
                    "minimumOpacity": minimumOpacity, "samples": samples
                ]
                accessibilityValue = String(
                    decoding: try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys]),
                    as: UTF8.self
                )
            } catch {
                accessibilityValue = "failed"
                assertionFailure("Menu appearance trace failed: \(error)")
            }
        }
    }
}

private struct EpisodeBreadcrumbProvider: MediaRequestProviding {
    let movie: Bool
    let trailer: Bool
    let isUpcoming: Bool
    let hasBrowser: Bool
    let delaysChildren: Bool
    let isDiscovery: Bool
    let castCount: Int
    let relatedCount: Int

    var kind: ProviderKind { ProcessInfo.processInfo.arguments.contains("--silo-requests") ? .silo : .jellyfin }
    func mediaRequestsAllowed() async throws -> Bool { kind == .silo }
    func searchRequestMedia(_ query: String) async throws -> [MediaItem] { [series] }
    func mediaRequestAvailability(for item: MediaItem) async throws -> MediaRequestAvailability { .init(status: .unknown) }
    func submitMediaRequest(for item: MediaItem, seasons: [Int]?,
                            isCurrent: @escaping @MainActor @Sendable () -> Bool) async throws -> MediaAvailabilityStatus {
        guard await isCurrent(), kind == .silo, item.kind == .movie, seasons == nil else { throw AppError.conflict }
        return .processing
    }
    var session: UserSession {
        UserSession(
            server: MediaServer(id: "breadcrumb-account", name: kind == .silo ? "Silo" : "Fixture",
                               baseURL: URL(string: "https://fixture.invalid")!, provider: kind),
            userID: "fixture", userName: kind == .silo ? "Viewer" : "Fixture", deviceID: "fixture", accessToken: ""
        )
    }
    var series: MediaItem {
        var item = MediaItem(id: "show", title: movie ? "Night Crossing" : "Fixture Show",
                             kind: movie ? .movie : .series, overview: movie ? "A ferry sets out on its final journey." : "Series plot",
                             providerIDs: isDiscovery ? ["Tmdb": "123"] : [:],
                             sourceAccountID: "breadcrumb-account")
        item.locallyValidatedPlayableSource = !isDiscovery
        if movie {
            item.backdropURL = Self.movieBackdrop
            if ProcessInfo.processInfo.arguments.contains("--manual-movie-entry") {
                item.runtime = 7200
                item.resumePosition = 1800
            }
            if trailer { item.logoURL = Self.movieLogo }
        }
        if hasBrowser {
            item.people = (0..<castCount).map { index in
                let i = index + 1
                let long = i.isMultiple(of: 2) && ProcessInfo.processInfo.arguments.contains("--row-drift")
                return MediaPerson(
                    id: "actor-\(i)", name: long ? "Alexandra Montgomery \(i)" : "Fixture Actor \(i)",
                    role: long ? "Character \(i) · First Officer of the Night Watch" : "Character \(i)"
                )
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--movie-cast-landing") {
            item.runtime = 7200
            item.productionYear = 2026
            item.people.append(MediaPerson(id: "crew", name: "Director", kind: "Director"))
        }
        return item
    }
    private static let movieBackdrop = URL(string: "https://movie-browser.example.test/backdrop.png")!
    private static let movieLogo = URL(string: "https://movie-browser.example.test/logo.png")!

    @MainActor
    static func seedMovieBackdrop() {
        let logo = UIGraphicsImageRenderer(size: CGSize(width: 760, height: 110)).image { _ in
            ("NIGHT CROSSING" as NSString).draw(at: .zero, withAttributes: [
                .font: UIFont.italicSystemFont(ofSize: 86), .foregroundColor: UIColor.white
            ])
        }
        guard let cache = ArtworkSession.shared.configuration.urlCache else {
            preconditionFailure("Movie artwork fixture is unavailable")
        }
        for (url, image) in [(movieBackdrop, NativeComparisonPattern.makeImage()), (movieLogo, logo)] {
            guard let bytes = image.pngData() else { preconditionFailure("Invalid fixture image") }
            for variant in ArtworkImageVariant.allCases {
                let target = variant.requestURL(for: url)
                let response = HTTPURLResponse(url: target, statusCode: 200, httpVersion: nil,
                                              headerFields: ["Content-Type": "image/png", "Cache-Control": "max-age=3600"])!
                cache.storeCachedResponse(CachedURLResponse(response: response, data: bytes), for: URLRequest(url: target))
            }
        }
    }

    func extras(for itemID: String) async throws -> [MediaExtra] {
        if ProcessInfo.processInfo.arguments.contains("--pending-empty-extras") {
            try await Task.sleep(for: .seconds(3))
            return []
        }
        guard movie, trailer, itemID == "show" else { return [] }
        if ProcessInfo.processInfo.arguments.contains("--delayed-first-down") {
            try await Task.sleep(for: .seconds(8))
        } else if ProcessInfo.processInfo.arguments.contains("--late-movie-extras") {
            try await Task.sleep(for: .seconds(5))
        } else if ProcessInfo.processInfo.arguments.contains("--slow-movie-extras") {
            try await Task.sleep(for: .seconds(3))
        } else if ProcessInfo.processInfo.arguments.contains("--manual-movie-entry") {
            try await Task.sleep(for: .milliseconds(850))
        }
        if ProcessInfo.processInfo.arguments.contains("--many-extras") {
            return (1...12).map { index in
                let title = index.isMultiple(of: 2) ? "Trailer \(index) · Behind the scenes on the final crossing" : "Trailer \(index)"
                return MediaExtra(item: MediaItem(id: "clip-\(index)", title: title, kind: .video), kind: .trailer)
            }
        }
        return [MediaExtra(item: MediaItem(id: "clip", title: "Official Trailer", kind: .video), kind: .trailer)]
    }
    var episode: MediaItem {
        var item = MediaItem(
            id: "episode", title: "Fixture Episode", kind: .episode,
            overview: "Episode plot", parentTitle: "Fixture Show",
            seasonNumber: 2, episodeNumber: 3, seriesID: "show", seasonID: "season-2",
            runtime: 1800, allowsTitleBasedMetadataMatching: false, sourceAccountID: "breadcrumb-account"
        )
        if isUpcoming { item.scheduledAirDate = .distantFuture }
        return item
    }
    var related: [MediaItem] {
        guard hasBrowser else { return [] }
        return (0..<relatedCount).map { index in
            let long = index == 1 && ProcessInfo.processInfo.arguments.contains("--row-drift")
            let title = long ? "Related Show 1 · Across the Northern Passage" : "Related Show \(index)"
            return MediaItem(id: "related-\(index)", title: title, kind: .series,
                             providerIDs: ["Tmdb": "\(100 + index)"], allowsTitleBasedMetadataMatching: false)
        }
    }
    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem {
        if id == "local" {
            var copy = series
            copy.id = id
            copy.locallyValidatedPlayableSource = true
            return copy
        }
        if movie, ProcessInfo.processInfo.arguments.contains("--manual-movie-entry") {
            try await Task.sleep(for: .milliseconds(500))
        }
        return id == "show" ? series : episode
    }
    func children(of itemID: String) async throws -> [MediaItem] {
        guard hasBrowser, !movie else { return [] }
        if delaysChildren { try await Task.sleep(for: .seconds(8)) }
        if itemID == "show" {
            return [MediaItem(id: "season-2", title: "Season 2", kind: .season,
                              seasonNumber: 2, seriesID: "show")]
        }
        return (1...12).map { index in
            var item = episode
            item.id = "episode-\(index)"
            item.episodeNumber = index
            item.title = "Fixture Episode \(index)"
            return item
        }
    }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}
