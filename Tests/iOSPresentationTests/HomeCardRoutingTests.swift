#if os(iOS)
import CoreModels
import CoreUI
import Observation
import SwiftUI
import UIKit
import XCTest
@testable import AppShelliOS

@MainActor
final class HomeCardRoutingTests: XCTestCase {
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
