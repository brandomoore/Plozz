#if os(iOS)
import CoreModels
import CoreNetworking
import CoreUI
import FeatureAuth
import FeatureHomeCore
import Observation
import ProviderJellyfin
import SwiftUI
import UIKit
import XCTest
@testable import AppShelliOS

@MainActor
final class HomeCardRoutingTests: XCTestCase {
    func testScreenshotAcknowledgementRequiresANewPageAndLiveNavigation() async {
        let app = PlozziOSAppModel()
        let director = app.screenshotDirector
        let missing = await PlozziOSScreenshotRouter(appModel: app).reach(.home)
        XCTAssertEqual(missing, "notFound")
        director.notePageArrival()
        let checkpoint = director.arrivalCheckpoint()
        let timeout = await director.awaitArrival(after: checkpoint, timeout: .zero)
        XCTAssertEqual(timeout, .timeout)
        director.notePageArrival()
        let arrived = await director.awaitArrival(after: checkpoint, timeout: .zero)
        XCTAssertEqual(arrived, .ok)
        let cancelled = Task { @MainActor in
            await director.awaitArrival(after: checkpoint)
        }
        cancelled.cancel()
        let result = await cancelled.value
        XCTAssertEqual(result, .cancelled)
    }

    func testEditHomeMotionTracksIndependentWidgetRhythmsAndStopsAtRest() {
        let size = CGSize(width: 400, height: 210)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let samples = (0...240).map { frame in
            HomeEditMotion(time: Double(frame) / 60, seed: 0).effectValue(size: size)
        }
        let positions = samples.map { center.applying($0) }
        let horizontal = positions.map { $0.x - center.x }
        let vertical = positions.map { $0.y - center.y }
        let angles = samples.map { atan2($0.m12, $0.m11) * 180 / .pi }
        func check(_ values: [CGFloat], amplitude: CGFloat, cyclesPerSecond: CGFloat) {
            XCTAssertEqual(values.map(abs).max() ?? 0, amplitude, accuracy: 0.01)
            let peaks = (1..<(values.count - 1)).filter { values[$0] > values[$0 - 1] && values[$0] >= values[$0 + 1] }
            guard let first = peaks.first, let last = peaks.last, first < last else {
                return XCTFail("Expected repeated peaks")
            }
            XCTAssertEqual(CGFloat(peaks.count - 1) * 60 / CGFloat(last - first), cyclesPerSecond, accuracy: 0.025)
        }
        check(horizontal, amplitude: 0.4, cyclesPerSecond: 3.726)
        check(vertical, amplitude: 0.4, cyclesPerSecond: 3.515)
        check(angles, amplitude: 0.428, cyclesPerSecond: 3.9)
        XCTAssertTrue(HomeEditMotion(time: nil, seed: 42).effectValue(size: size).isIdentity)
    }

    func testEditHomeKeepsDiscoveredRowsAndUndoesRemovalWithoutRevertingLaterChanges() throws {
        let suite = "HomeCardRoutingTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HomeLibraryVisibilityStore(defaults: defaults, namespace: "viewer")
        let model = HomeLibraryVisibilityModel(store: store)
        let first = HomeServerRowDefinition(
            accountID: "first", serverName: "First", providerKind: .plex,
            section: .init(id: "movies", kind: .recommendations, title: "Movies")
        )
        let second = HomeServerRowDefinition(
            accountID: "second", serverName: "Second", providerKind: .jellyfin,
            section: .init(id: "movies", kind: .recommendations, title: "Movies")
        )
        let home = HomeSectionCatalog(libraries: [], serverRows: [first])
        let inventory = HomeSectionCatalog(libraries: [], serverRows: [first, second])
        func editor() -> PlozziOSHomeEditRows {
            PlozziOSHomeEditRows(home: home, inventory: inventory, visibility: model.visibility)
        }
        model.useRowDefaults(.provider)
        model.setShufflesRowsDaily(true)
        model.setRowPinned(first.id, pinned: true)
        let original = editor()
        let index = try XCTUnwrap(original.sections.enabled.firstIndex(of: first.id))
        let removal = try XCTUnwrap(OrderedVisibilityList.applying(.hide, to: first.id, in: original.sections))
        original.save(removal.sections, to: model)
        let hidden = editor()
        XCTAssertFalse(hidden.rows.contains(where: { $0.id == first.id }))
        XCTAssertEqual(hidden.rows.filter { $0.id == second.id }.count, 1)
        model.setHomeRowName("My picks", for: second.id)
        hidden.save(try XCTUnwrap(hidden.restoring(first.id, at: index)), to: model)
        XCTAssertEqual(editor().rows.map(\.id), original.rows.map(\.id))
        XCTAssertEqual(store.load().homeRowName(for: second.id), "My picks")
        XCTAssertTrue(store.load().isRowPinned(first.id))
        XCTAssertTrue(store.load().shufflesRowsDaily)
        XCTAssertEqual(HomeLibraryVisibilityStore(defaults: defaults, namespace: "other").load(), .default)
    }

    func testEditHomeRejectsAnOldMoveAfterTheViewerChangedPresets() throws {
        let suite = "HomeCardRoutingTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = HomeLibraryVisibilityModel(store: HomeLibraryVisibilityStore(defaults: defaults))
        let catalog = HomeSectionCatalog(libraries: [])
        model.useRowDefaults(.combined)
        let editor = PlozziOSHomeEditRows(home: catalog, inventory: catalog, visibility: model.visibility)
        let move = try XCTUnwrap(OrderedVisibilityList.applying(.moveToTop, to: .libraries, in: editor.sections))
        model.useRowDefaults(.provider)
        let current = model.visibility
        editor.save(move.sections, to: model)
        XCTAssertEqual(model.visibility, current)
    }

    func testEditHomeCanUndoARecommendationAfterItDropsOutOfTheFeed() throws {
        let library = AggregatedLibrary(
            accountID: "viewer", accountName: "Viewer", serverName: "Movies", providerKind: .plex,
            library: .init(id: "movies", title: "Movies", kind: .movie)
        )
        let id = HomeRowID.library(key: library.key, section: "new-releases")
        let choice = HomeRowChoice(id: id, title: "New releases", library: library, isProviderDefault: true)
        let catalog = HomeSectionCatalog(libraries: [library])
        var visibility = HomeLibraryVisibility.default
        visibility.rowCustomization = HomeRowCustomization(defaults: .custom, hidden: [id])
        let editor = PlozziOSHomeEditRows(
            home: catalog, inventory: catalog, visibility: visibility, removedChoice: choice
        )
        let restored = try XCTUnwrap(editor.restoring(id, at: 0))
        XCTAssertEqual(restored.enabled.first, id)
        XCTAssertFalse(restored.disabled.contains(id))
    }

    func testDetailPrewarmingCannotReopenAnInactiveViewersCaches() throws {
        let app = PlozziOSAppModel()
        let current = try XCTUnwrap(app.detailRevisitResources(for: app.detailArtworkScopeID))
        XCTAssertTrue(current.snapshots === app.detailSnapshotCache)
        XCTAssertTrue(current.replay === app.detailArtworkReplay)
        XCTAssertNil(app.detailRevisitResources(for: "previous-viewer"))
    }

    func testBrowsingDetailAndContinueWatchingCardsDoesNotResolveSources() async throws {
        for interaction in [PlozziOSRailInteraction.openDetail, .play] {
            let before = PlozziOSHomeMediaCard.routingResolutionCount
            let fixture = try await Fixture(provider: Fixture.Provider(), interaction: interaction)
            defer { fixture.close() }
            for _ in 0..<4 { try await fixture.update() }
            XCTAssertEqual(PlozziOSHomeMediaCard.routingResolutionCount, before)
        }
    }

    func testActivationReadsCurrentIndexWithoutOverridingDetailEditionOrContainer() {
        let app = PlozziOSAppModel()
        let item = MediaItem(id: "original", title: "Movie", kind: .movie, providerIDs: ["tmdb": "123"])
        func publish(_ id: String) {
            app.identityIndex.identitySnapshotStore.update(IdentityIndexSnapshot(byIdentity: [
                .external(source: "tmdb", value: "123"): [
                    IndexedSource(accountID: "fixture", itemID: id, providerKind: .jellyfin, kind: .movie)
                ]
            ]))
        }
        publish("first")
        XCTAssertEqual(PlozziOSHomeMediaCard.resolvedItem(item, appModel: app, playsDirectly: true).id, "first")
        publish("second")
        XCTAssertEqual(PlozziOSHomeMediaCard.resolvedItem(item, appModel: app, playsDirectly: false).id, "second")
        var explicit = item
        explicit.edition = "Theatrical"
        explicit.sourceAccountID = "fixture"
        XCTAssertEqual(PlozziOSHomeMediaCard.resolvedItem(explicit, appModel: app, playsDirectly: false), explicit)
        for kind in [MediaItemKind.folder, .collection] {
            var container = item
            container.kind = kind
            XCTAssertEqual(PlozziOSHomeMediaCard.resolvedItem(container, appModel: app, playsDirectly: false), container)
        }
    }

    func testHomeDetailPreservesAlternateAccountsVerifiedEditionsAndDiscoveryRouting() {
        let app = PlozziOSAppModel()
        let movie = MediaItem(id: "202", title: "Orbit", kind: .movie, providerIDs: ["Tmdb": "42"], sourceAccountID: "owner")
        app.identityIndex.identitySnapshotStore.update(IdentityIndexSnapshot(byIdentity: [
            .external(source: "tmdb", value: "42"): [
                IndexedSource(accountID: "owner", itemID: "101", providerKind: .emby, kind: .movie)
            ]
        ]))
        func detail(_ card: MediaItem) -> MediaItem {
            PlozziOSHomeMediaCard.resolvedItem(card, appModel: app, playsDirectly: false)
        }
        XCTAssertEqual(detail(movie.taggingSource("other")).id, "101")
        var unverified = movie
        unverified.locallyValidatedPlayableSource = false
        XCTAssertEqual(detail(unverified).id, "101")
        var merged = movie
        merged.isMergedTitle = true
        merged.sources = [.init(accountID: "owner", itemID: "101", kind: .movie,
                                versions: [.init(id: "edition", height: 1080, videoCodec: "h264")])]
        XCTAssertEqual(detail(merged).selectedVersionID, "edition")
    }

    func testNewEmbyMovieKeepsItsNativeIDThroughHomeActivationAndReload() async throws {
        try await openReplacedEmbyMovie(detailReady: true)
    }

    func testRetryOpensNewEmbyMovieWhenItsDetailBecomesAvailableAfterThePoster() async throws {
        try await openReplacedEmbyMovie(detailReady: false)
    }

    private func openReplacedEmbyMovie(detailReady: Bool) async throws {
        let suite = "EmbyHome.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let app = PlozziOSAppModel(appAdmissionStore: AppAdmissionStore(defaults: defaults),
                                  accountStore: store, profileStore: ProfileStore(defaults: defaults))
        let profile = app.profiles.add(name: "Viewer", isAwaitingSetup: false)
        app.profiles.select(profile.id)
        app.refreshActiveProfileSettings()
        let server = MediaServer(id: "server", name: "Emby", baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")),
                                 provider: .emby)
        let account = Account(id: "owner", server: server, userID: "viewer", userName: "Viewer", deviceID: "fixture")
        let http = EmbyHomeHTTP()
        try store.add(account, token: "fixture")
        app.accountsProviders.registry.register(.emby) { context in
            JellyfinProvider(session: context.session, accountID: account.id, http: http, interactiveHTTP: http)
        }
        app.profiles.setActiveAccountIDs([account.id], for: profile.id)
        app.accountsProviders.tokenResolver = { _ in "fixture" }
        app.accountsProviders.reloadAccounts()
        let provider = try XCTUnwrap(app.accountsProviders.provider(forAccountID: account.id))
        let section = ServerHomeSection(id: "emby:latest", kind: .recentlyAdded, libraryID: "movies")
        func poster() async throws -> MediaItem {
            let items = try await provider.serverHomeItems(section: section, limit: 10, excludingLibraryIDs: [])
            return try XCTUnwrap(items.first).taggingSource(account.id)
        }
        let previous = try await poster()
        app.identityIndex.identitySnapshotStore.update(IdentityIndexSnapshot(byIdentity: [
            .external(source: "tmdb", value: "42"): [
                IndexedSource(accountID: account.id, itemID: previous.id, libraryID: "movies", providerKind: .emby, kind: .movie)
            ]
        ]))
        await http.replaceMovie(detailReady: detailReady)
        let added = try await poster()
        XCTAssertNotEqual(previous.id, added.id)
        let environment = DetailOpenEnvironment(
            resolveProvider: { id in
                guard id == account.id else { throw AppError.unauthorized }
                return provider
            },
            resolveOptionalProvider: { $0 == account.id ? provider : nil },
            identitySources: app.identityIndex.identitySourcesProvider,
            crossServerSourceResolver: nil, onlineTrailerResolver: { _ in [] }
        )
        let target = PlozziOSHomeMediaCard.resolvedItem(added, appModel: app, playsDirectly: false)
        XCTAssertEqual(target.id, added.id)
        XCTAssertEqual(target.libraryID, section.libraryID)
        let model = try environment.makeViewModel(for: target, libraryOrigin: nil)
        defer { model.suspendEnrichment() }
        await model.load()
        if !detailReady {
            guard case .failed(.notFound) = model.state else {
                return XCTFail("A genuinely missing detail must not succeed from the poster alone")
            }
            await http.replaceMovie(detailReady: true)
            await model.reload()
        }
        XCTAssertEqual(model.state.value?.item.id, added.id)
        XCTAssertEqual(model.state.value?.item.overview, "Fresh detail")
        XCTAssertEqual(model.state.value?.item.sourceAccountID, account.id)
        let openingReads = await http.detailReads
        XCTAssertEqual(openingReads.prefix(2), [previous.id, added.id])
        await model.reload()
        XCTAssertEqual(model.state.value?.item.id, added.id)
        XCTAssertFalse(model.playbackSources.contains { $0.itemID == previous.id })
        let reads = await http.detailReads
        // Supplemental stream metadata can also read the current record.
        XCTAssertGreaterThan(reads.count, openingReads.count)
        XCTAssertEqual(Set(reads.dropFirst(openingReads.count)), [added.id])
    }

    private actor EmbyHomeHTTP: HTTPClient {
        private(set) var detailReads: [String] = []
        private var current = "101"
        private var detailReady = true

        func replaceMovie(detailReady: Bool) {
            current = "202"
            self.detailReady = detailReady
        }

        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            guard endpoint.method == .get else { throw AppError.invalidResponse }
            let movie = #"{"Id":"\#(current)","Name":"Orbit","Type":"Movie","ProviderIds":{"Tmdb":"42"}}"#
            let body: String
            switch endpoint.path {
            case "/Users/viewer/Sections/latest/Items":
                body = #"{"Items":[\#(movie)],"TotalRecordCount":1}"#
            case "/Users/viewer/Items/101", "/Users/viewer/Items/202":
                let id = String(endpoint.path.dropFirst("/Users/viewer/Items/".count))
                detailReads.append(id)
                guard id == current, detailReady else { throw AppError.notFound }
                body = #"{"Id":"\#(current)","Name":"Orbit","Type":"Movie","Overview":"Fresh detail","ProviderIds":{"Tmdb":"42"}}"#
            default: throw AppError.notFound
            }
            return (Data(body.utf8), try XCTUnwrap(HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
    }

    func testPerformanceHomeCardUpdates() async throws {
        try PerformanceProbe.requireEnabled()
        let fixture = try await Fixture()
        defer { fixture.close() }
        try await PerformanceProbe.measure(self, scenario: "mobile-home-card-routing") {
            let before = PlozziOSHomeMediaCard.routingResolutionCount
            for _ in 0..<24 {
                try await fixture.update()
            }
            return [
                "rootUpdates": 24, "cards": fixture.items.count,
                "sourceResolutions": PlozziOSHomeMediaCard.routingResolutionCount - before,
                "observedRevision": fixture.state.presentedRevision
            ]
        }
    }

    @MainActor @Observable
    final class Model {
        var revision = 0
        @ObservationIgnored var presentedRevision = -1
    }

    private struct Cards: View {
        let app: PlozziOSAppModel
        let state: Model
        let items: [MediaItem]
        let provider: (any MediaProvider)?
        let interaction: PlozziOSRailInteraction

        var body: some View {
            let revision = state.revision
            NavigationStack {
                VStack {
                    ForEach(0..<4) { row in
                        HStack {
                            ForEach(0..<6) { column in
                                let item = updated(items[row * 6 + column], revision: revision)
                                PlozziOSHomeMediaCard(
                                    item: item, isLandscape: false, interaction: interaction, provider: provider
                                )
                                    .frame(width: 100, height: 200)
                            }
                        }
                    }
                }
                .background(RevisionProbe(state: state, revision: revision))
            }
            .environment(app)
            .environment(\.plozzCardStyle, .borderless)
            .environment(\.plozzMetrics, .touch(density: .standard, dynamicTypeSize: .large))
            .plozziOSRailPlay { _ in XCTFail("Browsing must not activate playback.") }
        }

        private func updated(_ item: MediaItem, revision: Int) -> MediaItem {
            var copy = item
            copy.overview = "Metadata revision \(revision)"
            return copy
        }
    }

    private struct RevisionProbe: UIViewRepresentable {
        let state: Model
        let revision: Int
        func makeUIView(context: Context) -> UIView { UIView() }
        func updateUIView(_ view: UIView, context: Context) {
            state.presentedRevision = revision
        }
    }

    @MainActor
    private final class Fixture {
        let app = PlozziOSAppModel()
        let state = Model()
        let items: [MediaItem]
        let window: UIWindow
        let previous: UIWindow?

        init(provider: (any MediaProvider)? = nil, interaction: PlozziOSRailInteraction = .openDetail) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
                  ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive })
            previous = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 834, height: 1194)
            items = (0..<24).map { index in
                MediaItem(
                    id: "movie-\(index)", title: "Movie \(index)", kind: .movie,
                    people: (0..<32).map { MediaPerson(id: "person-\($0)", name: "Person \($0)") },
                    providerIDs: ["tmdb": "\(index + 1)", "imdb": "tt\(index + 1)"]
                )
            }
            let entries = Dictionary(uniqueKeysWithValues: items.enumerated().map { index, item in
                (MediaIdentity.external(source: "tmdb", value: "\(index + 1)"), (0..<4).map { account in
                    IndexedSource(
                        accountID: "account-\(account)", itemID: item.id, providerKind: account == 0 ? .plex : .jellyfin,
                        kind: item.kind, normalizedTitle: MediaItemIdentity.normalizedTitle(item.title)
                    )
                })
            })
            app.identityIndex.identitySnapshotStore.update(IdentityIndexSnapshot(byIdentity: entries))
            window.rootViewController = UIHostingController(rootView: Cards(
                app: app, state: state, items: items, provider: provider, interaction: interaction
            ))
            window.makeKeyAndVisible()
            try await update()
        }

        func update() async throws {
            state.revision += 1
            let deadline = ContinuousClock.now + .seconds(3)
            repeat {
                window.layoutIfNeeded()
                if state.presentedRevision == state.revision { return }
                try await Task.sleep(for: .milliseconds(2))
            } while ContinuousClock.now < deadline
            XCTFail("Production Home cards did not receive the metadata update.")
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }

        struct Provider: MediaProvider {
            let kind = ProviderKind.jellyfin
            var session: UserSession {
                UserSession(
                    server: MediaServer(id: "fixture", name: "Fixture", baseURL: URL(string: "https://fixture.invalid")!,
                                        provider: kind),
                    userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "fixture"
                )
            }
            func libraries() async throws -> [MediaLibrary] { [] }
            func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
            func latest(limit: Int) async throws -> [MediaItem] { [] }
            func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
                throw AppError.notFound
            }
            func item(id: String) async throws -> MediaItem { throw AppError.notFound }
            func children(of itemID: String) async throws -> [MediaItem] { [] }
            func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
            func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
            func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
            func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
        }
    }
}
#endif
