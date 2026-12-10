import CoreModels
import CoreNetworking
import CoreUI
import FeatureAuth
import FeatureHomeCore
import SeerService
import SwiftUI
@testable import AppShelliOS

struct SearchKeyboardInteractionFixture: View {
    @State private var trailer = HeroTrailerController()
    @State private var sidebar = PlozziOSSidebarGeometryModel()
    @State private var showsSettings = false
    @State private var showsSearch = true

    private var surfaceCheck: Bool { ProcessInfo.processInfo.arguments.contains("--search-surface-check") }
    private var gradientEnabled: Bool { ProcessInfo.processInfo.arguments.contains("--search-gradient") }
    private var palette: ThemePalette {
        let arguments = ProcessInfo.processInfo.arguments
        let theme: AppTheme = arguments.contains("--search-light") ? .light
            : arguments.contains("--search-oled") ? .pureBlack
            : arguments.contains("--search-system-light") || arguments.contains("--search-system-dark") ? .system : .dark
        return .palette(for: theme, systemColorScheme: arguments.contains("--search-system-light") ? .light : .dark)
    }

    // A redraw must not create another viewer and rewrite the observed settings mid-gesture.
    private static let modelForLaunch: PlozziOSAppModel = {
        SyncSetupFeatureFlag().isEnabled = false
        UserDefaults.standard.set(false, forKey: OfflineMode.preferenceKey)
        let arguments = ProcessInfo.processInfo.arguments
        let accounts = AccountStore(secureStore: InMemorySecureStore())
        let defaults = UserDefaults(suiteName: "SearchKeyboardFixture.\(UUID().uuidString)")!
        let profileStore = ProfileStore(defaults: defaults)
        let profiles = ProfilesModel(store: profileStore)
        let profile = profiles.add(name: "Search viewer", isAwaitingSetup: false, isKidsProfile: arguments.contains("--search-kids"))
        profiles.markFirstRunProfileSetupComplete()
        profiles.select(profile.id)
        let posterRail = arguments.contains("--search-poster-rail")
        if posterRail { SearchFixtureHTTP.seedPoster() }
        let seer = SeerService(
            connectionStore: InMemorySeerConnectionStore(connection: .init(
                baseURL: URL(string: "https://search-fixture.invalid")!, apiKey: "fixture"
            )), http: SearchFixtureHTTP(posterRail: posterRail)
        )
        let model = PlozziOSAppModel(
            appAdmissionStore: AppAdmissionStore(defaults: defaults),
            accountStore: accounts, profileStore: profileStore, seerService: seer
        )
        let provider: any MediaProvider = arguments.contains("--studio-search") ? SearchStudioFixture() : SearchKeyboardProvider()
        let account = Account(id: "search-keyboard", from: provider.session)
        model.accountsProviders.registry.register(.jellyfin) { _ in provider }
        do {
            try accounts.add(account, token: "fixture")
        } catch {
            fatalError("Could not prepare search fixture: \(error)")
        }
        model.profiles.setActiveAccountIDs([account.id], for: profile.id)
        model.accountsProviders.tokenResolver = { _ in "fixture" }
        model.accountsProviders.reloadAccounts()
        model.selectProfile(profile.id)
        if arguments.contains("--search-hidden-library") {
            model.settings.homeVisibility.setEnabled(false, for: "\(account.id):hidden")
        }
        model.settings.navigation.showsDiscoverInSearch = arguments.contains("--search-with-discover")
        model.settings.cardStyle.captions = .default
        model.settings.heroBackground.settings.detailMode = .off
        model.metadataProviderSettingsModel.settings = MetadataProviderSettings(
            orderMode: .custom, preferOnlineArtwork: false,
            disabledOrder: MetadataSourceAttribution.all.map(\.id)
        )
        return model
    }()

    var body: some View {
        let appModel = Self.modelForLaunch
        NavigationStack {
            PlozziOSSearchView(appModel: appModel, onShowSettings: { showsSettings = true })
                .plozziOSItemNavigation(appModel: appModel)
                .opacity(showsSearch ? 1 : 0)
                .accessibilityHidden(!showsSearch)
                .background {
                    if surfaceCheck { AppBackground(palette: palette) }
                }
        }
        .overlay(alignment: .bottom) {
            if ProcessInfo.processInfo.arguments.contains("--search-scroll-probe") {
                HStack {
                    Button("Position Discover filter") { scrollDiscover(to: 64) }
                    Button("Restore Discover position") { scrollDiscover(to: 0) }
                }
            } else if surfaceCheck {
                Button(showsSearch ? "Hide search fixture" : "Search fixture hidden") { showsSearch = false }
            }
        }
        .sheet(isPresented: $showsSettings) {
            Text("Settings opened").accessibilityIdentifier("search-fixture-settings")
        }
        .environment(appModel)
        .environment(trailer)
        .environment(sidebar)
        .environment(\.themePalette, palette)
        .environment(\.gradientBackgroundsEnabled, gradientEnabled)
        .environment(\.plozzReduceTransparency, ProcessInfo.processInfo.arguments.contains("--search-opaque"))
        .environment(\.plozzMetrics, .touch(density: .standard))
        .environment(\.plozzSeerConnected, appModel.seerService.isConfigured)
        .environment(\.plozzCardStyle, ProcessInfo.processInfo.arguments.contains("--search-framed") ? .framed : .borderless)
        .environment(\.locale, Locale(identifier: "en_US"))
        .preferredColorScheme(palette.isLight ? .light : .dark)
    }

    private func scrollDiscover(to offset: CGFloat) {
        func verticalScroll(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height + 64 {
                return scroll
            }
            return view.subviews.lazy.compactMap { verticalScroll(in: $0) }.first
        }
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first,
              let scroll = verticalScroll(in: window) else {
            preconditionFailure("Discover fixture has no scrollable page")
        }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: offset - scroll.adjustedContentInset.top), animated: false)
    }
}

struct SearchFixtureHTTP: HTTPClient {
    let posterRail: Bool
    private static let posterPath = "/plozz-discover-scroll-fixture.png"
    static let posterURL = URL(string: "https://image.tmdb.org/t/p/w500\(posterPath)")!

    @MainActor static func seedPoster() {
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 96)
        let renderer = UIGraphicsImageRenderer(bounds: bounds)
        let data = renderer.pngData { context in
            UIColor.magenta.setFill()
            context.fill(bounds)
        }
        for variant in ArtworkImageVariant.allCases {
            let url = variant.requestURL(for: posterURL)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "image/png", "Cache-Control": "max-age=3600"])!
            ArtworkSession.shared.configuration.urlCache!.storeCachedResponse(
                CachedURLResponse(response: response, data: data), for: URLRequest(url: url)
            )
        }
    }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let json: String
        switch endpoint.path {
        case "/api/v1/search":
            let query = endpoint.queryItems.first { $0.name == "query" }?.value
            if query == "Alex Rivera" {
                json = """
                {"page":1,"totalPages":1,"totalResults":2,"results":[
                {"id":91,"mediaType":"movie","title":"Alex Rivera"},
                {"id":42,"mediaType":"person","name":"Alex Rivera","knownFor":[
                {"id":92,"mediaType":"movie","title":"The Infiltrators"}]}]}
                """
            } else if query == "indicators" {
                json = """
                {"page":1,"totalPages":1,"totalResults":2,"results":[
                {"id":91,"mediaType":"movie","title":"Outside movie"},
                {"id":92,"mediaType":"movie","title":"Pending movie","mediaInfo":{"status":2}}]}
                """
            } else {
                json = """
                {"page":1,"totalPages":1,"totalResults":1,"results":[{"id":91,"mediaType":"movie","title":"Outside movie","releaseDate":"2001-01-01"}]}
                """
            }
        case "/api/v1/discover/trending" where posterRail:
            let cards = (1...18).map {
                #"{"id":\#(100 + $0),"mediaType":"movie","title":"Rail poster \#($0)","posterPath":"\#(Self.posterPath)"}"#
            }
            json = #"{"page":1,"totalPages":1,"totalResults":18,"results":[\#(cards.joined(separator: ","))]}"#
        case let path where path.hasPrefix("/api/v1/discover/"):
            let type = path.contains("/tv") ? "tv" : "movie"
            json = """
            {"page":1,"totalPages":1,"totalResults":1,"results":[{"id":92,"mediaType":"\(type)","title":"Browse fixture"}]}
            """
        case "/api/v1/status":
            json = #"{"version":"1.0"}"#
        default:
            throw AppError.notFound
        }
        return (Data(json.utf8), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private actor SearchKeyboardProvider: MediaProvider {
    nonisolated let kind: ProviderKind = .jellyfin
    nonisolated let session = UserSession(
        server: MediaServer(
            id: "search-keyboard", name: "Search fixture",
            baseURL: URL(string: "https://search-keyboard.example.invalid")!, provider: .jellyfin
        ),
        userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "fixture"
    )
    private var hasFailedRetry = false

    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        .init(items: [], startIndex: 0, totalCount: 0)
    }
    func item(id: String) async throws -> MediaItem { Self.result(id: id) }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    private var directorCredits: [MediaItem] {
        let director = MediaPerson(id: "director", name: "Alex Rivera", kind: "Director", creditIdentity: "tmdb:person:42")
        return [.init(id: "credited", title: "Sleep Dealer", kind: .movie, people: [director], libraryID: "movies"),
                .init(id: "hidden", title: "Hidden credit", kind: .movie, people: [director], libraryID: "hidden")]
    }
    private var steveMcQueenCredits: [MediaItem] {
        [.init(id: "bullitt", title: "Bullitt", kind: .movie,
               people: [.init(id: "classic", name: "Steve McQueen", creditIdentity: "tmdb:person:13565")]),
         .init(id: "widows", title: "Widows", kind: .movie,
               people: [.init(id: "filmmaker", name: "Steve McQueen", creditIdentity: "tmdb:person:72757")])]
    }
    func items(withPerson personID: String, limit: Int) async throws -> [MediaItem] {
        personID == "director" ? directorCredits : steveMcQueenCredits.filter { $0.people.contains { $0.id == personID } }
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] {
        if query == "Steve McQueen" { return steveMcQueenCredits }
        if query == "Alex Rivera" {
            return directorCredits
        }
        if query == "indicators" {
            return [.init(id: "counted", title: "Series with remaining episodes", kind: .series, unwatchedEpisodeCount: 12)]
        }
        if query == "war" {
            return await SearchFixtureCatalog.items
        }
        if query == "empty" { return [] }
        if query == "slow" { try await Task.sleep(for: .seconds(30)) }
        if query == "failed" { throw AppError.notFound }
        if query == "retry", !hasFailedRetry {
            hasFailedRetry = true
            throw AppError.notFound
        }
        return (1...(query == "many" ? 60 : 1)).map {
            Self.result(id: String(format: "%02d", $0))
        }
    }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    nonisolated func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }

    private static func result(id: String) -> MediaItem {
        MediaItem(id: id, title: "Keyboard result \(id)", kind: .movie, sourceAccountID: "search-keyboard")
    }
}
