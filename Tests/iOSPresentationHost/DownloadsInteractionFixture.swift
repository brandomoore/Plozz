import CoreModels
import CoreNetworking
@testable import CoreUI
import FeatureAuth
import FeatureHomeCore
import FeatureSettings
import MediaDownloads
import MediaTransportCore
import SeerService
import SwiftUI
@testable import AppShelliOS

@MainActor
struct DownloadsInteractionFixture: View {
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @State private var appModel: PlozziOSAppModel
    @State private var downloads: PlozziOSDownloadsModel
    @State private var trailer = HeroTrailerController()
    @State private var sidebar = PlozziOSSidebarGeometryModel()
    @State private var lookupGate: SeasonActionsLookupGate?

    init(pinnedArtwork: Bool = false) {
        let sync = SyncSetupFeatureFlag()
        sync.isEnabled = false
        let accounts = AccountStore(secureStore: InMemorySecureStore())
        let seasonActions = ProcessInfo.processInfo.arguments.contains("--season-actions")
        let gate = ProcessInfo.processInfo.arguments.contains("--step-season-lookups") ? SeasonActionsLookupGate() : nil
        _lookupGate = State(initialValue: gate)
        let connection: SeerConnection? = ProcessInfo.processInfo.arguments.contains("--without-seerr") ? nil : .init(
                baseURL: URL(string: "https://season-actions.invalid")!, apiKey: "fixture"
        )
        let defaults = UserDefaults(suiteName: "DownloadsInteractionFixture.profiles")!
        defaults.removePersistentDomain(forName: "DownloadsInteractionFixture.profiles")
        let http = SeasonActionsHTTP()
        let seer = seasonActions ? SeerService(
            connectionStore: InMemorySeerConnectionStore(connection: connection), http: http,
            requestDefaults: defaults
        ) : nil
        let app = PlozziOSAppModel(accountStore: accounts, profileStore: ProfileStore(defaults: defaults), seerService: seer)
        if ProcessInfo.processInfo.arguments.contains("--confirm-admin-request") {
            _ = app.profiles.add(name: "Other viewer", isAwaitingSetup: false)
        }
        if seasonActions { SeasonActionsHTTP.seedEpisodeStill() }
        if seasonActions || ProcessInfo.processInfo.arguments.contains("--download-details") {
            let provider = DownloadFixtureProvider(lookupGate: gate, http: http)
            app.accountsProviders.registry.register(.jellyfin) { _ in provider }
            do {
                try accounts.add(provider.account, token: "fixture")
                if seasonActions { try app.accountsProviders.connectAuthenticatedSource(provider.account) }
            } catch {
                fatalError("Could not prepare the Downloads fixture account: \(error)")
            }
            app.accountsProviders.reloadAccounts()
            app.profiles.markFirstRunProfileSetupComplete()
            app.selectProfile(app.profiles.activeProfileID)
            app.settings.heroBackground.settings.detailMode = .off
            app.metadataProviderSettingsModel.settings = MetadataProviderSettings(
                orderMode: .custom, preferOnlineArtwork: false,
                disabledOrder: MetadataSourceAttribution.all.map(\.id)
            )
        }
        let count = ProcessInfo.processInfo.arguments.contains("--download-scroll") ? 24 : 12
        let transferStatus: DownloadStatus = ProcessInfo.processInfo.arguments.contains("--download-paused")
            ? .paused : .downloading
        var records = (1...count).map { index in
            DownloadedMediaRecord(
                identity: .external(source: "plozz-account:fixture", value: "episode-\(index)"),
                sourceKind: .managedHTTP, status: index == 1 ? transferStatus : .completed,
                localFileName: "episode-\(index).mkv",
                bytesDownloaded: index == 1 ? 38_000_000 : 100_000_000,
                totalBytes: 100_000_000,
                snapshot: .init(
                    title: index == 1 ? "One Year Later" : "Episode \(index)",
                    kind: .episode, sourceAccountID: "fixture", sourceItemID: "episode-\(index)",
                    seriesTitle: index <= 3 ? "Andor" : "Downloaded Show \(index)",
                    seriesID: index <= 3 ? "andor" : "show-\(index)",
                    seasonNumber: 2, episodeNumber: index
                )
            )
        }
        if ProcessInfo.processInfo.arguments.contains("--download-edit") {
            records = Array(records.prefix(3))
            records[2].snapshot.seasonNumber = 3
        }
        if ProcessInfo.processInfo.arguments.contains("--download-movie") {
            records = [
                DownloadedMediaRecord(
                    identity: .external(source: "plozz-account:fixture", value: "movie"),
                    sourceKind: .managedHTTP,
                    status: ProcessInfo.processInfo.arguments.contains("--download-active") ? .downloading : .completed,
                    localFileName: "movie.mkv", bytesDownloaded: 100_000_000,
                    totalBytes: 100_000_000,
                    snapshot: .init(
                        title: "Downloaded Movie", kind: .movie,
                        sourceAccountID: "fixture", sourceItemID: "movie"
                    )
                )
            ]
        }
        if ProcessInfo.processInfo.arguments.contains("--download-empty") {
            records = []
        }
        let storage = PlatformDownloadStorageLocator(subdirectory: "DownloadsInteractionFixture")
        if pinnedArtwork || ProcessInfo.processInfo.arguments.contains("--download-edit") {
            do {
                for index in records.indices {
                    let cover = HomePreviewArtwork()
                        .frame(width: 320, height: 180)
                        .hueRotation(.degrees(Double(index) * 47))
                    guard let data = ImageRenderer(content: cover).uiImage?.pngData() else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    let folder = try storage.pinnedFolderURL(forKey: records[index].identityKey)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try data.write(to: folder.appendingPathComponent("cover.png"), options: .atomic)
                    records[index].snapshot.artworkFileName = "cover.png"
                }
                if let active = records.firstIndex(where: { $0.status.isActive }) {
                    records[active].updatedAt = .now
                }
            } catch {
                fatalError("Could not pin Downloads fixture artwork: \(error)")
            }
        }
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(
            records: Dictionary(uniqueKeysWithValues: records.map { ($0.identityKey, $0) })
        )))
        _appModel = State(initialValue: app)
        _downloads = State(initialValue: PlozziOSDownloadsModel(
            profileID: "download-interaction-\(UUID())", registry: registry,
            storage: storage,
            networkObserver: StaticDownloadNetworkObserver(),
            networkFileResolver: DownloadFixtureNetworkResolver(),
            providerKind: { _ in .emby }, preferredAudioLanguages: { _ in [] },
            startsActive: false, activityScheduler: nil,
            managedURLResolver: { _, _, _, _ in throw CancellationError() }
        ))
        if ProcessInfo.processInfo.arguments.contains("--download-unavailable") {
            _downloads = State(initialValue: PlozziOSDownloadsModel(initializationError: "Fixture storage unavailable."))
        }
    }

    var body: some View {
        NavigationStack {
            if ProcessInfo.processInfo.arguments.contains("--push-season-detail") {
                let provider = DownloadFixtureProvider(lookupGate: lookupGate)
                NavigationLink("Open series") {
                    PlozziOSItemDetailView(appModel: appModel, provider: provider, item: provider.actionTitle)
                }
            } else if ProcessInfo.processInfo.arguments.contains("--season-actions") {
                let provider = DownloadFixtureProvider(lookupGate: lookupGate)
                PlozziOSItemDetailView(appModel: appModel, provider: provider, item: provider.actionTitle)
                    .safeAreaInset(edge: .bottom) {
                        if let lookupGate, let waiting = lookupGate.waiting {
                            Button(waiting) { lookupGate.complete(waiting) }
                                .accessibilityValue(Text(verbatim: usesVerticalToolbar ? "vertical" : "horizontal"))
                        }
                    }
            } else {
                PlozziOSDownloadsView(model: downloads, appModel: appModel, onShowSettings: {})
                    .background { AppBackground(palette: .dark) }
            }
        }
        .environment(appModel)
        .environment(trailer)
        .environment(sidebar)
        .seerRequestDestination(appModel.seerService)
        .task {
            guard ProcessInfo.processInfo.arguments.contains("--silo-requests") else { return }
            let provider = DownloadFixtureProvider(isRequestServer: true)
            let scope = MediaRequestServers(profile: appModel.profiles.activeProfile,
                                            accounts: [.init(account: provider.account, provider: provider)])
            await appModel.seerService.refreshRequestServers(scope) { scope }
        }
        .transientStatusOverlay(presenter: appModel.transientStatusPresenter, palette: .dark)
        .tint(ThemePalette.dark.primaryText)
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.themePalette, .dark)
        .environment(\.plozzMetrics, .touch(density: .standard))
        .environment(
            \.plozzCardStyle,
            ProcessInfo.processInfo.arguments.contains("--framed-downloads") ? .framed : .borderless
        )
        .preferredColorScheme(.dark)
    }
}

@MainActor @Observable
private final class SeasonActionsLookupGate {
    private(set) var waiting: String?
    private var released = Set<String>()

    func complete(_ step: String) {
        released.insert(step)
        waiting = nil
    }

    func wait(for step: String) async throws {
        guard !released.contains(step) else { return }
        waiting = step
        let deadline = ContinuousClock.now.advanced(by: .seconds(45))
        while !released.contains(step) {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

private struct DownloadFixtureProvider: MediaRequestProviding {
    var lookupGate: SeasonActionsLookupGate?
    var http: SeasonActionsHTTP?
    var isRequestServer = false
    var kind: ProviderKind { isRequestServer ? .silo : .jellyfin }
    func mediaRequestsAllowed() async throws -> Bool { isRequestServer }
    func searchRequestMedia(_ query: String) async throws -> [MediaItem] { [actionTitle] }
    func mediaRequestAvailability(for item: MediaItem) async throws -> MediaRequestAvailability {
        .init(status: .unknown)
    }
    func submitMediaRequest(for item: MediaItem, seasons: [Int]?,
                            isCurrent: @escaping @MainActor @Sendable () -> Bool) async throws -> MediaAvailabilityStatus {
        guard await isCurrent(), isRequestServer, item.kind == .movie, seasons == nil else { throw AppError.conflict }
        return .processing
    }
    var actionTitle: MediaItem {
        if ProcessInfo.processInfo.arguments.contains("--owned-movie") {
            return libraryMovie
        }
        if ProcessInfo.processInfo.arguments.contains("--unowned-series") {
            return MediaItem(id: "seer:series:83867", title: "Catalog Series", kind: .series,
                             providerIDs: ["Tmdb": "83867"], availability: .unknown,
                             locallyValidatedPlayableSource: false)
        }
        if ProcessInfo.processInfo.arguments.contains("--unowned-movie") {
            return MediaItem(id: "seer:movie:100", title: "Catalog Movie", kind: .movie,
                             providerIDs: ["Tmdb": "100"], availability: .unknown,
                             locallyValidatedPlayableSource: false)
        }
        return seasonActionShow
    }
    private var libraryMovie: MediaItem {
        MediaItem(id: "movie", title: ProcessInfo.processInfo.arguments.contains("--movie-available") ? "Catalog Movie" : "Downloaded Movie", kind: .movie,
                  overview: "Downloaded movie fixture details.", providerIDs: ["Tmdb": "100"],
                  allowsTitleBasedMetadataMatching: false, sourceAccountID: "fixture")
    }
    var seasonActionShow: MediaItem {
        MediaItem(id: "season-actions", title: "Andor", kind: .series,
                  productionYear: 2022, posterURL: SeasonActionsHTTP.showPoster, providerIDs: ["Tmdb": "83867"],
                  allowsTitleBasedMetadataMatching: false, sourceAccountID: "fixture")
    }
    var account: Account {
        Account(
            id: "fixture",
            server: MediaServer(
                id: "fixture", name: isRequestServer ? "Silo" : "Downloads fixture",
                baseURL: URL(string: "https://downloads.invalid")!, provider: kind
            ),
            userID: "viewer", userName: "Viewer", deviceID: "fixture"
        )
    }
    var session: UserSession { account.session(token: "fixture") }

    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }
    func item(id: String) async throws -> MediaItem {
        if id == seasonActionShow.id { return seasonActionShow }
        if id == libraryMovie.id { return libraryMovie }
        if id == "andor" || id.hasPrefix("show-") {
            return MediaItem(
                id: id, title: id == "andor" ? "Andor" : "Downloaded Show \(id.dropFirst(5))",
                kind: .series, overview: "Downloaded show fixture details.",
                allowsTitleBasedMetadataMatching: false, sourceAccountID: "fixture"
            )
        }
        guard id.hasPrefix("episode-"), let index = Int(id.dropFirst("episode-".count)) else {
            throw AppError.notFound
        }
        return MediaItem(
            id: id, title: index == 1 ? "One Year Later" : "Episode \(index)", kind: .episode,
            overview: "Downloaded episode fixture details.",
            parentTitle: index <= 3 ? "Andor" : "Downloaded Show \(index)",
            seasonNumber: 2, episodeNumber: index,
            seriesID: index <= 3 ? "andor" : "show-\(index)",
            allowsTitleBasedMetadataMatching: false, sourceAccountID: "fixture"
        )
    }
    func children(of itemID: String) async throws -> [MediaItem] {
        if itemID == seasonActionShow.id {
            try await lookupGate?.wait(for: "Show seasons")
            if ProcessInfo.processInfo.arguments.contains("--library-list-fails") { throw AppError.notFound }
            if ProcessInfo.processInfo.arguments.contains("--virtual-seasons") {
                return (1...3).map { (number: Int) in
                    MediaItem(id: "season-actions-\(number)", title: "Season \(number)", kind: .season,
                              seasonNumber: number, seriesID: itemID,
                              locallyValidatedPlayableSource: false, sourceAccountID: "fixture")
                }
            }
            return [.init(id: "season-actions-2", title: "Season 2", kind: .season, seasonNumber: 2,
                          seriesID: itemID, sourceAccountID: "fixture")]
        }
        if itemID == "season-actions-1" {
            return [.init(id: "season-actions-1-1", title: "Opening Day", kind: .episode,
                          seasonNumber: 1, episodeNumber: 1, seriesID: seasonActionShow.id,
                          seasonID: itemID, sourceAccountID: "fixture")]
        }
        if itemID == "season-actions-3" {
            return [.init(id: "upcoming", title: "Not Yet Available", kind: .episode,
                          seasonNumber: 3, episodeNumber: 1, seriesID: seasonActionShow.id,
                          seasonID: itemID, locallyValidatedPlayableSource: false, sourceAccountID: "fixture")]
        }
        if itemID == "season-actions-2" {
            try await lookupGate?.wait(for: "Show episodes")
            if ProcessInfo.processInfo.arguments.contains("--upcoming-only") {
                return [.init(id: "future-episode", title: "Future Episode", kind: .episode,
                              seasonNumber: 2, episodeNumber: 1, seriesID: seasonActionShow.id,
                              seasonID: itemID, locallyValidatedPlayableSource: false,
                              sourceAccountID: "fixture", scheduledAirDate: Date.distantFuture)]
            }
            return [.init(id: "season-actions-2-1", title: "One Year Later", kind: .episode,
                          seasonNumber: 2, episodeNumber: 1, seriesID: seasonActionShow.id,
                          seasonID: itemID, posterURL: SeasonActionsHTTP.stillURL, sourceAccountID: "fixture")]
        }
        return []
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] {
        guard let reports = await http?.availableReports,
              reports >= (ProcessInfo.processInfo.arguments.contains("--delayed-library-copy") ? 2 : 1) else { return [] }
        return [libraryMovie]
    }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

private actor SeasonActionsHTTP: HTTPClient {
    private(set) var availableReports = 0
    private var movieRequested = false
    private var deletedSeasonRequested = false
    private var didFailSeasonLookup = false
    static let stillPath = "/plozz-fixture-landscape.png"
    static let stillURL = URL(string: "https://image.tmdb.org/t/p/w500\(stillPath)")!
    static let showPoster = URL(string: "https://downloads.invalid/show-poster.png")!

    @MainActor static func seedEpisodeStill() {
        let renderer = ImageRenderer(content: HomePreviewArtwork().frame(width: 320, height: 180))
        let data = renderer.uiImage!.pngData()!
        seed(data, url: ArtworkImageVariant.landscapeCard.requestURL(for: stillURL))
        let poster = ImageRenderer(content: HomePreviewArtwork().frame(width: 160, height: 240))
        seed(poster.uiImage!.pngData()!, url: ArtworkImageVariant.posterCard.requestURL(for: showPoster))
    }

    static func seed(_ data: Data, url: URL) {
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "image/png", "Cache-Control": "max-age=3600"])!
        ArtworkSession.shared.configuration.urlCache?.storeCachedResponse(
            CachedURLResponse(response: response, data: data), for: URLRequest(url: url)
        )
    }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let json: String
        switch endpoint.path {
        case "/api/v1/tv/83867":
            if ProcessInfo.processInfo.arguments.contains("--fail-first-season-lookup"), !didFailSeasonLookup {
                didFailSeasonLookup = true
                throw AppError.notFound
            }
            if ProcessInfo.processInfo.arguments.contains("--seasons-available") {
                let queue = ProcessInfo.processInfo.arguments.contains("--server-transfer") ? #","downloadStatus":[{}]"# : ""
                json = """
                {"id":83867,"seasons":[{"seasonNumber":1},{"seasonNumber":2}],
                 "mediaInfo":{"status":5,"seasons":[{"seasonNumber":1,"status":5},{"seasonNumber":2,"status":5}]\(queue)}}
                """
            } else if ProcessInfo.processInfo.arguments.contains("--virtual-seasons") {
                let last = ProcessInfo.processInfo.arguments.contains("--caught-up") ? 1 : 2
                json = """
                {"id":83867,"seasons":[{"seasonNumber":1},{"seasonNumber":2,"episodeCount":3}],
                 "lastEpisodeToAir":{"seasonNumber":2,"episodeNumber":\(last)},
                 "mediaInfo":{"status":4,"seasons":[{"seasonNumber":1,"status":5},{"seasonNumber":2,"status":4}]}}
                """
            } else if ProcessInfo.processInfo.arguments.contains("--season-airing") {
                json = """
                {"id":83867,"seasons":[{"seasonNumber":1},{"seasonNumber":2,"episodeCount":2}],
                 "lastEpisodeToAir":{"seasonNumber":2,"episodeNumber":1},
                 "mediaInfo":{"status":4,"seasons":[{"seasonNumber":1,"status":5}]}}
                """
            } else if ProcessInfo.processInfo.arguments.contains("--requested-future-season") {
                let pending = ProcessInfo.processInfo.arguments.contains("--pending-approval")
                json = """
                {"id":83867,"seasons":[{"seasonNumber":2},{"seasonNumber":3,"airDate":"2099-10-20"}],
                 "mediaInfo":{"status":4,"seasons":[{"seasonNumber":2,"status":5}],
                  "requests":[{"status":\(pending ? 1 : 2),"seasons":[{"seasonNumber":3}]}]}}
                """
            } else if ProcessInfo.processInfo.arguments.contains("--deleted-season") {
                let active = deletedSeasonRequested ? #",{"status":2,"seasons":[{"seasonNumber":12,"status":2}]}"# : ""
                json = """
                {"id":83867,"seasons":[{"seasonNumber":2},{"seasonNumber":12}],
                 "mediaInfo":{"status":4,"seasons":[{"seasonNumber":2,"status":5},{"seasonNumber":12,"status":6}],
                  "requests":[{"status":5,"seasons":[{"seasonNumber":12,"status":5}]}\(active)]}}
                """
            } else if ProcessInfo.processInfo.arguments.contains("--completed-season-transfer") {
                json = """
                {"id":83867,"seasons":[{"seasonNumber":1},{"seasonNumber":2}],
                 "mediaInfo":{"status":4,"seasons":[{"seasonNumber":2,"status":4}],
                  "requests":[{"status":2,"seasons":[{"seasonNumber":2,"status":2}]}],
                  "downloadStatus":[{"status":"completed","size":100,"sizeLeft":0,
                                     "episode":{"seasonNumber":2,"episodeNumber":1}}]}}
                """
            } else {
                json = """
                {"id":83867,"seasons":[{"seasonNumber":1},{"seasonNumber":2}],
                 "mediaInfo":{"status":4,"downloadStatus":[{"status":"completed","size":500,"sizeLeft":0},
                                                          {"status":"downloading","size":100,"sizeLeft":40}]}}
                """
            }
        case "/api/v1/tv/83867/season/2":
            if ProcessInfo.processInfo.arguments.contains("--roster-denied") {
                HTTPResponseDiagnostics.recordHTTPFailure(status: 403)
                throw AppError.unauthorized
            }
            let secondAirDate = ProcessInfo.processInfo.arguments.contains("--season-airing") ? "2099-01-01" : "2025-04-22"
            json = """
            {"seasonNumber":2,"episodes":[
             {"id":1,"name":"One Year Later","episodeNumber":1,"seasonNumber":2,"airDate":"2025-04-22"},
             {"id":2,"name":"Sagrona Teema","episodeNumber":2,"seasonNumber":2,"airDate":"\(secondAirDate)","stillPath":"\(Self.stillPath)"}]}
            """
        case "/api/v1/movie/100":
            if ProcessInfo.processInfo.arguments.contains("--movie-available") { availableReports += 1 }
            json = #"{"id":100,"mediaInfo":{"status":\#(availableReports > 0 ? 5 : movieRequested ? 2 : 1)}}"#
        case "/api/v1/service/radarr" where ProcessInfo.processInfo.arguments.contains("--request-preferences"):
            json = #"[{"id":0,"name":"Main","isDefault":true},{"id":1,"name":"Archive"}]"#
        case "/api/v1/service/radarr/0":
            json = #"{"server":{"id":0,"activeProfileId":2},"profiles":[{"id":1,"name":"720p"},{"id":2,"name":"1080p"}]}"#
        case "/api/v1/service/radarr", "/api/v1/service/sonarr": json = "[]"
        case "/api/v1/auth/me": json = #"{"id":1,"permissions":2}"#
        case "/api/v1/request" where endpoint.method == .post:
            struct Body: Decodable { let mediaType: String; let mediaId: Int; let seasons: [Int]? }
            let body = try JSONDecoder().decode(Body.self, from: endpoint.body ?? Data())
            if body.mediaType == "tv", body.mediaId == 83867, body.seasons == [12],
               ProcessInfo.processInfo.arguments.contains("--deleted-season"), !deletedSeasonRequested {
                deletedSeasonRequested = true
            } else {
                guard body.mediaType == "movie", body.mediaId == 100 else { throw AppError.notFound }
                precondition(!movieRequested, "Duplicate movie request")
                movieRequested = true
            }
            json = #"{"id":42,"media":{"status":2}}"#
        default: throw AppError.notFound
        }
        return (Data(json.utf8), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private struct DownloadFixtureNetworkResolver: MediaTransportNetworkFileResolving {
    func resolve(_ locator: NetworkFileLocator) async throws -> MediaTransportResolvedSource {
        throw CancellationError()
    }
}
