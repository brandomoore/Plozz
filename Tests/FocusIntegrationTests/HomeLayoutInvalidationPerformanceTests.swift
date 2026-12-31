#if os(tvOS) && DEBUG
import CoreModels
@testable import CoreUI
@testable import FeatureHome
import FeatureHomeCore
@testable import HeroUI
import Observation
import SwiftUI
import UIKit
import XCTest

@MainActor
final class HomeLayoutInvalidationPerformanceTests: XCTestCase {
    func testFirstHomeLoadDuringHistoryAuthorityChangeIsNotLost() async throws {
        let history = TrackerWatchHistory(enabled: false)
        let model = HomeViewModel(accounts: [], trackerWatchHistory: history,
                                  layoutStore: InMemoryHomeLayoutStore(),
                                  contentStore: InMemoryHomeContentStore())
        defer { model.invalidate() }
        history.setEnabled(true)
        await model.loadIfNeeded(for: .default)
        try await Fixture.waitUntil { model.hasCompletedLiveLoad }
    }

    func testHistoryChangeDuringFirstHomePreparationRestartsLoad() async throws {
        let history = TrackerWatchHistory(enabled: false)
        var preparations = 0
        let model = HomeViewModel(
            accounts: [], trackerWatchHistory: history,
            layoutStore: InMemoryHomeLayoutStore(), contentStore: InMemoryHomeContentStore(),
            prepareVisibility: {
                preparations += 1
                history.setEnabled(true)
            }
        )
        defer { model.invalidate() }
        await model.load()
        try await Fixture.waitUntil { model.hasCompletedLiveLoad }
        XCTAssertEqual(preparations, 2)
    }

    func testMountedHomeLoadsReplacementModelWithUnchangedRowSettings() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let visibility = HomeLibraryVisibilityModel(store: HomeLibraryVisibilityStore(defaults: defaults))
        let runtime = HomeHeroRuntimeState()
        let background = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore())
        let trailer = HeroTrailerController()
        func home(_ model: HomeViewModel) -> HomeView {
            HomeView(viewModel: model, visibility: visibility, heroBackground: background,
                     heroTrailerController: trailer, heroIsFrontmost: false, heroRuntime: runtime,
                     onSelectItem: { _ in }, onPlayItem: { _ in }, onSelectLibrary: { _ in }, onBrowse: { _ in })
        }
        func makeModel() -> HomeViewModel {
            HomeViewModel(accounts: [], layoutStore: InMemoryHomeLayoutStore(),
                          contentStore: InMemoryHomeContentStore(), currentVisibility: { visibility.visibility })
        }
        let original = makeModel()
        let host = UIHostingController(rootView: home(original))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        try await Fixture.waitUntil { original.hasCompletedLiveLoad }
        original.invalidate()
        let replacement = makeModel()
        defer { replacement.invalidate() }
        host.rootView = home(replacement)
        try await Fixture.waitUntil { replacement.hasCompletedLiveLoad }
    }

    @MainActor
    private final class HeroMetadata {
        var revision = 0
        var onEnrich: (() -> Void)?
        var artworkRequests: [(id: String, time: ContinuousClock.Instant)] = []

        func artwork(for item: MediaItem) -> URL {
            artworkRequests.append((item.id, .now))
            return Bundle.main.bundleURL.appendingPathComponent("hero.jpg")
        }

        func enrich(_ items: [MediaItem]) -> [MediaItem] {
            onEnrich?()
            return items.map {
                var item = $0
                item.overview = "Overview \(revision)"
                return item
            }
        }
    }

    func testShowcaseHeroRefreshDoesNotRefitShelvesButRowChangesStillReachHosts() async throws {
        try await checkHeroRefresh(duringNavigation: false)
    }

    func testShowcaseNavigationTakesPriorityOverStartingAndPublishingHeroRefresh() async throws {
        try await checkHeroRefresh(duringNavigation: true)
    }

    func testWatchlistRevisionDoesNotRecurateLoadedHeroDuringNavigation() async throws {
        try await checkHeroRefresh(duringNavigation: true, membershipChanged: true)
    }

    func testLegacyShowcaseCoalescesLiveRevisionsWhileDisplayingTheLaunchHero() async throws {
        try await checkHeroRefresh(duringNavigation: false, membershipChanged: true, cachedLaunch: true)
    }

    private func checkHeroRefresh(
        duringNavigation: Bool, membershipChanged: Bool = false, cachedLaunch: Bool = false
    ) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let visibility = HomeLibraryVisibilityModel(store: HomeLibraryVisibilityStore(defaults: defaults))
        visibility.setGlobalRowEnabled(true, for: .recentlyAdded)
        let item = MediaItem(id: "recent", title: "Recent movie", kind: .movie, allowsTitleBasedMetadataMatching: false)
        let second = MediaItem(id: "second", title: "Second movie", kind: .movie, allowsTitleBasedMetadataMatching: false)
        let metadata = HeroMetadata()
        var settings = HeroSettings.default
        settings.style = .heroShowcase
        settings.sources = membershipChanged ? [.recentlyAdded, .watchlist] : [.recentlyAdded]
        settings.autoAdvance = false
        let store = InMemoryHomeContentStore(.init(latest: [item, second]))
        if cachedLaunch { store.saveHero([item], for: .init(settings: settings)) }
        let model = HomeViewModel(
            accounts: [], profileNamespace: suite, layoutStore: InMemoryHomeLayoutStore(),
            contentStore: store,
            currentVisibility: { visibility.visibility }, isLoadingAllowed: { false },
            isSnapshotAccessAllowed: { true }, accountsAreResolved: false
        )
        let runtime = HomeHeroRuntimeState()
        let measurement = FocusHeroLayoutMeasurement()
        var updates = 0, fits = 0
        measurement.onShelfUpdate = { _ in updates += 1 }
        measurement.onMeasure = { if $0.surface == .row { fits += 1 } }
        let heroSettings = HeroSettingsModel(store: InMemoryHeroSettingsStore(settings))
        let background = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore())
        let trailer = HeroTrailerController()
        var selections: [Int] = []
        func home(revision: Int) -> AnyView {
            AnyView(HomeView(
                viewModel: model, visibility: visibility,
                heroSettings: heroSettings, heroBackground: background,
                heroTrailerController: trailer, heroIsFrontmost: true, heroRuntime: runtime,
                heroArtworkProvider: { await metadata.artwork(for: $0) },
                heroArtworkValidator: HeroArtworkValidator.presence,
                heroMetadataEnricher: { await metadata.enrich($0) },
                onSelectItem: { _ in selections.append(revision) },
                onPlayItem: { _ in }, onSelectLibrary: { _ in }, onBrowse: { _ in }
            ).environment(\.focusHeroLayoutMeasurement, measurement)
                .environment(\.plozzHardwareTier, cachedLaunch ? .legacy : .standard)
                .environment(\.plozzCardFocusStyle, .system))
        }
        let host = HomeRowsFocusHost(rootView: home(revision: 0))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        if cachedLaunch {
            try await Fixture.waitUntil {
                window.layoutIfNeeded()
                return runtime.pinnedItemIDs.contains(item.id) && updates > 0
            }
            XCTAssertEqual(runtime.cachedItems.first?.id, item.id)
            XCTAssertNil(runtime.completedKey)
            let revision = ContinuousClock.now
            NotificationCenter.default.post(name: .watchlistIntentDidChange, object: nil)
            try await Fixture.waitUntil { runtime.completedKey?.watchlistMembershipRevision == 1 }
            // Neighbor prefetch also enriches metadata, but only curation asks for hero artwork.
            XCTAssertEqual(metadata.artworkRequests.map(\.id).sorted(), [item.id, second.id].sorted())
            let firstRequest = try XCTUnwrap(metadata.artworkRequests.first)
            XCTAssertGreaterThanOrEqual(revision.duration(to: firstRequest.time), .milliseconds(800))
            XCTAssertTrue(runtime.pinnedItemIDs.contains(item.id))
            return
        }
        try await Fixture.waitUntil {
            window.layoutIfNeeded()
            return runtime.completedKey != nil && runtime.pinnedItemIDs.contains(item.id) && fits > 0 && updates > 0
        }
        let clock = runtime.freshnessRefresh
        func requestRefresh() {
            clock.beganCuration(at: Date().addingTimeInterval(-HeroFreshnessRefreshDriver.interval))
            XCTAssertTrue(clock.requestIfDue())
        }
        func posters(_ view: UIView) -> [NativePosterButton] {
            (view as? NativePosterButton).map { [$0] } ?? view.subviews.flatMap(posters)
        }
        if duringNavigation {
            let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
            let firstCard = try XCTUnwrap(posters(window).first { $0.accessibilityLabel == item.title })
            let secondCard = try XCTUnwrap(posters(window).first { $0.accessibilityLabel == second.title })
            func focus(_ card: NativePosterButton) {
                model.noteHomeNavigationInteraction()
                host.target = card
                system.requestFocusUpdate(to: host)
                system.updateFocusIfNeeded()
                XCTAssertTrue(system.focusedItem === card)
            }
            focus(firstCard)
            let started = ContinuousClock.now
            var enriched: ContinuousClock.Instant?
            metadata.onEnrich = {
                enriched = .now
                model.noteHomeNavigationInteraction()
            }
            metadata.revision = 1
            let initialKey = try XCTUnwrap(runtime.completedKey)
            if membershipChanged {
                NotificationCenter.default.post(name: .watchlistIntentDidChange, object: nil)
            } else {
                requestRefresh()
            }
            focus(secondCard)
            focus(firstCard)
            try await Fixture.waitUntil { enriched != nil }
            let fetched = try XCTUnwrap(enriched)
            XCTAssertGreaterThanOrEqual(started.duration(to: fetched), .milliseconds(800))
            XCTAssertEqual(runtime.completedKey, initialKey)
            focus(secondCard)
            let baseline = (updates, fits)
            try await Fixture.waitUntil {
                window.layoutIfNeeded()
                return runtime.completedKey != initialKey && runtime.items.contains { $0.overview == "Overview 1" }
            }
            XCTAssertGreaterThanOrEqual(fetched.duration(to: .now), .milliseconds(800))
            XCTAssertTrue(system.focusedItem === secondCard)
            XCTAssertTrue(runtime.items.contains { $0.overview == "Overview 1" })
            XCTAssertEqual(updates, baseline.0)
            XCTAssertEqual(fits, baseline.1)
            return
        }
        for revision in 1...4 {
            metadata.revision = revision
            let baseline = (updates, fits)
            requestRefresh()
            try await Fixture.waitUntil {
                window.layoutIfNeeded()
                return runtime.completedKey?.freshnessRevision == clock.revision
            }
            XCTAssertTrue(runtime.items.contains { $0.overview == "Overview \(revision)" })
            await Task.yield()
            window.layoutIfNeeded()
            XCTAssertEqual(updates, baseline.0)
            XCTAssertEqual(fits, baseline.1)
        }
        let card = try XCTUnwrap(posters(window).first { $0.accessibilityLabel == item.title })
        let beforeRehost = fits
        for revision in 1...3 {
            host.rootView = home(revision: revision)
            host.view.layoutIfNeeded()
            XCTAssertTrue(card.window === window)
            card.sendActions(for: .primaryActionTriggered)
        }
        XCTAssertEqual(selections, [1, 2, 3], "A retained card must route through the latest Home callbacks.")
        // Replacing the outer host forwards its environment even to identical shelves.
        XCTAssertEqual(fits, beforeRehost, "Shell updates must not remeasure unchanged shelves.")
        let beforeEdit = updates
        visibility.setHomeRowName("New titles", for: .global(.recentlyAdded))
        try await Fixture.waitUntil { window.layoutIfNeeded(); return updates > beforeEdit }
    }

    func testShowcaseFitsPostersAtTheirFinalHeightOnFirstLayout() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        try await fixture.prepareFocus()
        let first = try XCTUnwrap(fixture.probe.firstPosterHeight)
        let settled = try XCTUnwrap(fixture.probe.rowSizes["row-1"])
        XCTAssertEqual(first, settled.height, accuracy: 0.5,
                       "A width correction after mounting moves every later scroll destination.")
    }

    func testShowcaseRebuildsOnlyChangedShelfAndForwardsCurrentActionsAndEnvironment() async throws {
        let fixture = try await Fixture.make(presentForFocus: true)
        defer { fixture.close() }
        fixture.state.handler = ShelfHandler()
        try await fixture.prepareFocus()
        let first = try fixture.poster(named: "Layout 0-0")
        let second = try fixture.poster(named: "Layout 1-0")
        // The rows-only layout first releases its entry reservation on focus.
        try await Fixture.waitUntil { second.isEnabled && second.canBecomeFocused }
        // UIKit may forward the environment to every host. Count the actual
        // content builders and action discovery, not representable callbacks.
        fixture.probe.builtRows.removeAll()
        fixture.state.handler?.items.removeAll()
        var row = fixture.state.rows[1]
        var items = row.items
        items[0].title = "Changed movie"
        items[0].posterURL = items[0].backdropURL
        row = FocusHeroRow(id: row.id, itemIDs: row.itemIDs, leadItem: items.first, items: items)
        fixture.state.rows[1] = row
        try await Fixture.waitUntil { second.accessibilityLabel == "Changed movie" }
        XCTAssertEqual(fixture.probe.builtRows, ["row-1"])
        XCTAssertEqual(fixture.state.handler?.items, ["layout-1-0"])
        XCTAssertTrue(fixture.focusSystem.focusedItem === first)
        fixture.probe.builtRows.removeAll()
        items.swapAt(1, 2)
        fixture.state.rows[1] = FocusHeroRow(
            id: row.id, itemIDs: items.map(\.stablePresentationID), leadItem: items.first, items: items
        )
        try await Fixture.waitUntil {
            guard let left = try? fixture.poster(named: "Layout 1-2"),
                  let right = try? fixture.poster(named: "Layout 1-1") else { return false }
            return left.convert(left.bounds, to: fixture.window).minX < right.convert(right.bounds, to: fixture.window).minX
        }
        XCTAssertEqual(fixture.probe.builtRows, ["row-1"])
        let replacement = ShelfHandler()
        fixture.state.handler = replacement
        try await Fixture.waitUntil { replacement.items.isSuperset(of: ["layout-0-0", "layout-1-0"]) }
        XCTAssertTrue(fixture.focusSystem.focusedItem === first)
        fixture.state.colorScheme = .light
        fixture.state.dynamicType = .xxLarge
        try await Fixture.waitUntil {
            let environment = fixture.probe.environments["row-0"]
            return environment?.dynamicType == .xxLarge && environment?.palette == .light
        }
    }

    func testStagedShowcaseDoesNotRebuildUnchangedRowsWhilePreparingNeighbors() async throws {
        try await checkStagedShowcase(tier: .standard)
    }

    func testLegacyShowcasePreparesDistantShelvesWhileIdleWithoutRebuildingVisibleRows() async throws {
        try await checkStagedShowcase(tier: .legacy)
    }

    private func checkStagedShowcase(tier: HardwarePerformanceTier) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let model = FocusHeroModel()
        let rows = (0..<8).map { index in
            let item = MediaItem(id: "item-\(index)", title: "Movie \(index)", kind: .movie)
            return FocusHeroRow(id: "row-\(index)", itemIDs: [item.id], leadItem: item, items: [item])
        }
        var builds: [String: Int] = [:]
        var updates: [String: Int] = [:]
        let measurement = FocusHeroLayoutMeasurement()
        measurement.onShelfUpdate = { updates[$0, default: 0] += 1 }
        let host = UIHostingController(rootView: FocusHeroScrollingRows(
            rows: rows, model: model, rowContent: { row, _ in
                builds[row.id, default: 0] += 1
                return Text(verbatim: row.id).frame(height: 180)
            }, onBackToTop: {}, stagesRowViews: true, allowsIdlePreparation: true
        ).environment(\.focusHeroLayoutMeasurement, measurement)
            .environment(\.plozzHardwareTier, tier))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        try await Fixture.waitUntil { window.layoutIfNeeded(); return model.motion.isRowAttached("row-3") }
        XCTAssertFalse(model.motion.isRowAttached("row-7"))
        if tier == .legacy {
            XCTAssertEqual(Set(builds.keys), ["row-0", "row-1", "row-2", "row-3"])
            XCTAssertNil(model.measuredHeight(for: "row-7"), "A detached host still pays for fitting every card.")
        }
        model.activate(rows[0], in: rows)
        try await Fixture.waitUntil { window.layoutIfNeeded(); return model.motion.isRowAttached("row-4") }
        let beforeIdle = builds["row-0", default: 0]
        let firstHostUpdates = updates["row-0", default: 0]
        XCTAssertGreaterThan(beforeIdle, 0)
        XCTAssertGreaterThan(firstHostUpdates, 0)
        try await Fixture.waitUntil { window.layoutIfNeeded(); return model.motion.isRowAttached("row-7") }
        try await Fixture.waitUntil { model.measuredHeight(for: "row-7") != nil }
        XCTAssertEqual(builds["row-0"], beforeIdle, "Preparing distant shelves should not rebuild the first shelf.")
        XCTAssertEqual(updates["row-0"], firstHostUpdates)
        let beforeMove = builds["row-7", default: 0]
        let lastHostUpdates = updates["row-7", default: 0]
        XCTAssertEqual(model.motion.rowOffsets["row-0"], 0)
        let prepared = model.preparedShelves
        model.activate(rows[1], in: rows)
        try await Fixture.waitUntil {
            window.layoutIfNeeded()
            return (model.motion.rowOffsets["row-0"] ?? 0) < 0
        }
        XCTAssertEqual(builds["row-7"], beforeMove, "Changing the active row should not rebuild a distant shelf.")
        XCTAssertEqual(updates["row-7"], lastHostUpdates)
        XCTAssertEqual(model.preparedShelves, prepared, "A move onto an idle-prepared shelf must not restart preparation.")
    }

    func testShowcaseFocusDiscoveryFollowsAdjacentRowsAfterReorder() async throws {
        let fixture = try await Fixture.make(presentForFocus: true)
        defer { fixture.close() }
        try await fixture.prepareFocus()
        var scannedRows = Set<String>()
        fixture.probe.measurement.onFocusScan = { id, _ in scannedRows.insert(id) }
        defer { fixture.probe.measurement.onFocusScan = nil }

        for (row, expected) in [(0, Set(["row-1"])), (1, Set(["row-0", "row-2"])), (0, Set(["row-1"]))] {
            let card = try fixture.poster(named: "Layout \(row)-1")
            fixture.host.target = card
            fixture.focusSystem.requestFocusUpdate(to: fixture.host)
            fixture.focusSystem.updateFocusIfNeeded()
            try await Fixture.waitUntil { fixture.focusSystem.focusedItem === card }
            scannedRows.removeAll()
            NotificationCenter.default.post(name: UIFocusSystem.didUpdateNotification, object: fixture.focusSystem)
            XCTAssertEqual(scannedRows, expected, "Unrelated rows must not query UIKit's focus hierarchy.")
            let sibling = try fixture.poster(named: "Layout \(row)-2")
            scannedRows.removeAll()
            fixture.host.target = sibling
            fixture.focusSystem.requestFocusUpdate(to: fixture.host)
            fixture.focusSystem.updateFocusIfNeeded()
            XCTAssertTrue(fixture.focusSystem.focusedItem === sibling)
            XCTAssertTrue(scannedRows.isEmpty, "Moving within a row must not rediscover adjacent gutters.")
            fixture.host.target = card
            fixture.focusSystem.requestFocusUpdate(to: fixture.host)
            fixture.focusSystem.updateFocusIfNeeded()
            XCTAssertTrue(fixture.focusSystem.focusedItem === card)
        }
        fixture.probe.builtRows.removeAll()
        fixture.state.rows.swapAt(1, 4)
        try await Fixture.waitUntil {
            fixture.window.layoutIfNeeded()
            scannedRows.removeAll()
            NotificationCenter.default.post(name: UIFocusSystem.didUpdateNotification, object: fixture.focusSystem)
            return scannedRows == ["row-4"]
        }
        XCTAssertEqual((fixture.focusSystem.focusedItem as? UIView)?.accessibilityLabel, "Layout 0-1")
        XCTAssertFalse(fixture.probe.builtRows.contains("row-6"), "Reordering neighbors must not rebuild distant shelves.")
        fixture.probe.builtRows.removeAll()
        let loaded = fixture.state.rows[1]
        fixture.state.rows[1] = FocusHeroRow(id: loaded.id, itemIDs: [], leadItem: nil, isPlaceholder: true)
        try await Fixture.waitUntil {
            fixture.window.layoutIfNeeded()
            scannedRows.removeAll()
            NotificationCenter.default.post(name: UIFocusSystem.didUpdateNotification, object: fixture.focusSystem)
            return scannedRows == ["row-2"]
        }
        fixture.state.rows[1] = FocusHeroRow(
            id: loaded.id, itemIDs: loaded.itemIDs, leadItem: loaded.leadItem,
            items: loaded.items, isPlaceholder: true
        )
        try await Fixture.waitUntil {
            fixture.window.layoutIfNeeded()
            scannedRows.removeAll()
            NotificationCenter.default.post(name: UIFocusSystem.didUpdateNotification, object: fixture.focusSystem)
            return scannedRows == ["row-4"]
        }
        XCTAssertFalse(fixture.probe.builtRows.contains("row-6"), "A loading neighbor must not rebuild distant shelves.")
        XCTAssertEqual((fixture.focusSystem.focusedItem as? UIView)?.accessibilityLabel, "Layout 0-1")
    }

    func testPerformanceShowcaseFocusDiscovery() async throws {
        try PerformanceProbe.requireEnabled()
        let fixture = try await Fixture.make(presentForFocus: true)
        defer { fixture.close() }
        try await fixture.prepareFocus()
        try await PerformanceProbe.measure(self, scenario: "home-focus-discovery") {
            var scans = 0
            var queries = 0
            fixture.probe.measurement.onFocusScan = { _, count in
                scans += 1
                queries += count
            }
            defer { fixture.probe.measurement.onFocusScan = nil }
            var moves = 0
            for row in [0, 1, 2, 1] {
                for index in [1, 2, 3, 2, 1, 0] {
                    let card = try fixture.poster(named: "Layout \(row)-\(index)")
                    fixture.host.target = card
                    fixture.focusSystem.requestFocusUpdate(to: fixture.host)
                    fixture.focusSystem.updateFocusIfNeeded()
                    try await Fixture.waitUntil { fixture.focusSystem.focusedItem === card }
                    moves += 1
                }
            }
            XCTAssertEqual(moves, 24)
            XCTAssertGreaterThan(scans, 0)
            XCTAssertGreaterThan(queries, 0)
            return ["focusMoves": moves, "rowScans": scans, "containerQueries": queries]
        }
        let first = try fixture.poster(named: "Layout 0-0")
        fixture.host.target = first
        fixture.focusSystem.requestFocusUpdate(to: fixture.host)
        fixture.focusSystem.updateFocusIfNeeded()
        try await Fixture.waitUntil { fixture.focusSystem.focusedItem === first }
    }

    func testPerformanceArtworkPublicationLayout() async throws {
        try PerformanceProbe.requireEnabled()
        try await run(duplicates: false)
    }

    func testPerformanceDuplicateArtworkPublicationLayout() async throws {
        try PerformanceProbe.requireEnabled()
        try await run(duplicates: true)
    }

    func testPerformanceColdHomeArtworkLayout() async throws {
        try PerformanceProbe.requireEnabled()
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        try await fixture.prepare()
        try await PerformanceProbe.measure(self, scenario: "home-artwork-layout-cold") {
            let before = fixture.probe.counts
            fixture.probe.fitting = FittingCounts()
            let realized = try await fixture.remountAndWaitForArtwork()
            let work = fixture.probe.counts - before
            XCTAssertGreaterThan(fixture.probe.fitting.rowCalls, 0, "Cold rows must reach the actual host fitter.")
            XCTAssertGreaterThan(fixture.probe.fitting.columnCalls, 0, "The cold hero column must be fitted.")
            XCTAssertGreaterThan(fixture.probe.fitting.rowNanoseconds, 0)
            XCTAssertGreaterThan(fixture.probe.fitting.columnNanoseconds, 0)
            var counters = fixture.probe.fitting.counters
            counters.merge([
                "realizedArtworkHosts": realized,
                "rowContentSizeQueries": work.sizeQueries,
                "rowContentPlacements": work.placements,
                "cardInputBuilds": work.cardInputs,
                "outerHostLayoutPasses": work.hostLayouts
            ]) { _, new in new }
            return counters
        }
    }

    private func run(duplicates: Bool) async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        try await fixture.prepare()
        try await PerformanceProbe.measure(
            self, scenario: duplicates ? "home-artwork-layout-duplicate" : "home-artwork-layout"
        ) {
            let before = fixture.probe.counts
            fixture.probe.fitting = FittingCounts()
            let focus = fixture.focusSystem.focusedItem
            let sizes = fixture.probe.rowSizes
            var publications = 0
            var samples = 0
            var palettes = 0
            for index in 0..<12 {
                let result = try await fixture.adopt(duplicates ? 1 : index % 2)
                publications += result.publications
                samples += result.samples
                palettes += result.palettes
            }
            XCTAssertEqual(publications, duplicates ? 0 : 12)
            XCTAssertEqual(samples, duplicates ? 0 : 12)
            XCTAssertEqual(palettes, duplicates ? 0 : 12)
            XCTAssertTrue(fixture.focusSystem.focusedItem === focus, "Artwork must not move native focus.")
            fixture.assertSizes(equalTo: sizes)
            let work = fixture.probe.counts - before
            var counters = fixture.probe.fitting.counters
            counters.merge([
                "artworkPublications": publications,
                "backgroundSamples": samples,
                "paletteUpdates": palettes,
                "rowContentSizeQueries": work.sizeQueries,
                "rowContentPlacements": work.placements,
                "cardInputBuilds": work.cardInputs,
                "outerHostLayoutPasses": work.hostLayouts
            ]) { _, new in new }
            return counters
        }
        try await fixture.checkContentAndFocus()
    }

    private struct Counts {
        var sizeQueries = 0
        var placements = 0
        var cardInputs = 0
        var hostLayouts = 0

        static func - (lhs: Self, rhs: Self) -> Self {
            Self(sizeQueries: lhs.sizeQueries - rhs.sizeQueries,
                 placements: lhs.placements - rhs.placements,
                 cardInputs: lhs.cardInputs - rhs.cardInputs,
                 hostLayouts: lhs.hostLayouts - rhs.hostLayouts)
        }
    }

    @MainActor
    private struct FittingCounts {
        var rowCalls = 0
        var columnCalls = 0
        var maskCalls = 0
        var rowNanoseconds: UInt64 = 0
        var columnNanoseconds: UInt64 = 0
        var maximumNanoseconds: UInt64 = 0
        var reentrantCalls = 0

        mutating func record(_ sample: FocusHeroLayoutMeasurement.Sample) {
            switch sample.surface {
            case .row:
                rowCalls += 1
                rowNanoseconds += sample.fittingNanoseconds
            case .column:
                columnCalls += 1
                columnNanoseconds += sample.fittingNanoseconds
            case .mask:
                maskCalls += 1
            }
            maximumNanoseconds = max(maximumNanoseconds, sample.fittingNanoseconds)
            if sample.nestingDepth > 0 { reentrantCalls += 1 }
        }

        // Durations are inclusive host-call time, not independent work to sum
        // across nesting. Reentrant calls are reported explicitly.
        var counters: [String: Int] {
            [
                "motionSizeThatFitsCalls": rowCalls + columnCalls + maskCalls,
                "rowHostFitCalls": rowCalls,
                "columnHostFitCalls": columnCalls,
                "maskSizeThatFitsCalls": maskCalls,
                "rowHostFittingNanoseconds": Int(rowNanoseconds),
                "columnHostFittingNanoseconds": Int(columnNanoseconds),
                "hostFittingMaxNanoseconds": Int(maximumNanoseconds),
                "hostFittingReentrantCalls": reentrantCalls
            ]
        }
    }

    @MainActor
    private final class Probe {
        var counts = Counts()
        var fitting = FittingCounts()
        let measurement = FocusHeroLayoutMeasurement()
        var builtRows = Set<String>()
        var firstPosterHeight: CGFloat?
        var rowSizes: [String: CGSize] = [:]
        var environments: [String: RowEnvironment] = [:]
        var artwork: HeroArtworkDisplayState?
        var ambient: AmbientBackdropModel?

        init() {
            measurement.onMeasure = { [weak self] sample in self?.fitting.record(sample) }
        }
    }

    private struct RowEnvironment: Equatable {
        let density: UIDensity
        let colorScheme: ColorScheme
        let palette: ThemePalette
        let dynamicType: DynamicTypeSize
        let leadingInset: CGFloat
    }

    fileprivate final class ShelfHandler: MediaItemActionHandling {
        var items = Set<String>()
        func actions(for item: MediaItem, context: MediaItemActionContext) -> [MediaItemAction] {
            items.insert(item.id)
            return [.markWatched]
        }
        func perform(_ action: MediaItemAction, on item: MediaItem, context: MediaItemActionContext) {}
    }

    @MainActor @Observable
    fileprivate final class ContentState {
        var rows: [FocusHeroRow]
        var handler: ShelfHandler?
        var density = UIDensity.standard
        var colorScheme = ColorScheme.dark
        var dynamicType = DynamicTypeSize.large
        var leadingInset: CGFloat = 64

        init(poster: URL, backdrop: URL, logo: URL) {
            rows = (0..<8).map { row in
                let items = (0..<75).map { index in
                    MediaItem(
                        id: "layout-\(row)-\(index)", title: "Layout \(row)-\(index)", kind: .movie,
                        posterURL: poster, backdropURL: backdrop, logoURL: logo,
                        allowsTitleBasedMetadataMatching: false
                    )
                }
                return FocusHeroRow(id: "row-\(row)", itemIDs: items.map(\.stablePresentationID),
                                    leadItem: items.first, items: items)
            }
        }
    }

    private struct Home: View {
        let state: ContentState
        let probe: Probe
        var body: some View {
            let firstID = state.rows.first?.id
            let handler = state.handler
            let rows = state.rows.map { row in
                var shelf = row
                shelf.homeInput = .init(
                    owner: ObjectIdentifier(state), source: .discover(row.items, isLoading: row.isPlaceholder),
                    artwork: .init(), actionHandler: handler.map(ObjectIdentifier.init)
                )
                return shelf
            }
            FocusHeroHomeView(
                rows: rows, settings: .default, spoilerSettings: .default,
                navigationStyle: .rail, isFrontmost: true
            ) { row, reporter in
                let _ = probe.builtRows.insert(row.id)
                MeasuredRow(probe: probe, id: row.id) {
                    MediaRowView(
                        title: Text(verbatim: row.id), items: row.items,
                        style: row.id == "row-0" ? .landscape : .poster,
                        onFocusEntered: reporter.entered,
                        onFocusChange: { if let item = $0 { reporter.focusedItem(item) } },
                        onCardFocused: reporter.cardFocused,
                        statusCue: { _ in probe.counts.cardInputs += 1; return nil },
                        loadingPlaceholderCount: row.isPlaceholder ? 5 : 0,
                        reservesLoadingFocus: row.id == firstID,
                        onSelect: { _ in }
                    )
                    .background(EnvironmentCapture(probe: probe, rowID: row.id))
                }
            }
            .background(EnvironmentCapture(probe: probe, rowID: nil).frame(width: 0, height: 0))
            .artworkGradientBackground(scope: ObjectIdentifier(state), isVisible: true)
            .background { AppBackground(palette: state.colorScheme == .dark ? .dark : .light) }
            .environment(\.plozzCardStyle, .borderless)
            .environment(\.mediaItemActionHandler, handler)
            .environment(\.plozzCardFocusStyle, .system)
            .environment(\.plozzMetrics, PlozzMetrics(density: state.density, dynamicTypeSize: state.dynamicType))
            .environment(\.plozzNavigationContentInset, state.leadingInset)
            .environment(\.plozzPinnedSidebarActive, true)
            .environment(\.colorScheme, state.colorScheme)
            .environment(\.themePalette, state.colorScheme == .dark ? .dark : .light)
            .environment(\.dynamicTypeSize, state.dynamicType)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.gradientBackgroundsEnabled, true)
            .environment(\.focusHeroLayoutMeasurement, probe.measurement)
        }
    }

    /// Pass through the production row's proposal/result unchanged. This counts
    /// inner SwiftUI row queries, not all calls to the outer representable.
    private struct MeasuredRow: Layout {
        let probe: Probe
        let id: String

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            MainActor.assumeIsolated { probe.counts.sizeQueries += 1 }
            return subviews[0].sizeThatFits(proposal)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            MainActor.assumeIsolated {
                probe.counts.placements += 1
                if id == "row-1", probe.firstPosterHeight == nil { probe.firstPosterHeight = bounds.height }
                probe.rowSizes[id] = bounds.size
            }
            subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }
    }

    private struct EnvironmentCapture: UIViewRepresentable {
        let probe: Probe
        let rowID: String?

        func makeUIView(context: Context) -> UIView {
            capture(context.environment)
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            return view
        }

        func updateUIView(_ view: UIView, context: Context) {
            capture(context.environment)
        }

        private func capture(_ environment: EnvironmentValues) {
            if let rowID {
                probe.environments[rowID] = RowEnvironment(
                    density: environment.plozzMetrics.density, colorScheme: environment.colorScheme,
                    palette: environment.themePalette,
                    dynamicType: environment.dynamicTypeSize,
                    leadingInset: environment.plozzNavigationContentInset
                )
            } else {
                // Read the scope identity only, never its observable properties:
                // the measurement view must not create another artwork consumer.
                probe.artwork = environment.heroArtworkDisplayState
                probe.ambient = environment.ambientBackdropModel
            }
        }
    }

    private final class Host: UIHostingController<Home> {
        let probe: Probe
        weak var target: (any UIFocusEnvironment)?

        init(state: ContentState, probe: Probe) {
            self.probe = probe
            super.init(rootView: Home(state: state, probe: probe))
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var preferredFocusEnvironments: [any UIFocusEnvironment] {
            target.map { [$0] } ?? super.preferredFocusEnvironments
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            probe.counts.hostLayouts += 1
        }
    }

    @MainActor
    private final class ChangeCounter {
        var count = 0
    }

    @MainActor
    private final class Fixture {
        let window: UIWindow
        let previous: UIWindow?
        var host: Host
        let state: ContentState
        let probe = Probe()
        let server: LibraryArtworkServer
        let artwork: [FirstPaintArtwork]
        let owner = UUID()
        var backdrop: HeroWipeContainerView?
        var reporter: HeroArtworkDisplayReporter?
        var itemID = ""
        var focusSystem: UIFocusSystem!

        private init(scene: UIWindowScene, server: LibraryArtworkServer, state: ContentState,
                     artwork: [FirstPaintArtwork], presentForFocus: Bool) async throws {
            self.server = server
            self.state = state
            self.artwork = artwork
            previous = scene.windows.first(where: \.isKeyWindow)
            host = Host(state: state, probe: probe)
            if presentForFocus {
                window = try XCTUnwrap(previous)
                let presenter = try XCTUnwrap(window.rootViewController)
                host.modalPresentationStyle = .fullScreen
                await withCheckedContinuation { completed in
                    presenter.present(host, animated: false) { completed.resume() }
                }
            } else {
                window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
                window.rootViewController = host
                window.makeKeyAndVisible()
            }
        }

        static func make(presentForFocus: Bool = false) async throws -> Fixture {
            try await waitUntil {
                UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive }
            }
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive })
            func image(_ color: UIColor, size: CGSize) -> UIImage {
                UIGraphicsImageRenderer(size: size).image {
                    color.setFill()
                    $0.fill(CGRect(origin: .zero, size: size))
                }
            }
            let red = image(.red, size: CGSize(width: 320, height: 180))
            let blue = image(.blue, size: CGSize(width: 320, height: 180))
            let logo = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 60)).image { context in
                UIColor(red: 0.04, green: 0.05, blue: 0.18, alpha: 1).setFill()
                context.fill(CGRect(x: 10, y: 10, width: 100, height: 40))
                UIColor(red: 0.45, green: 0.03, blue: 0.04, alpha: 1).setFill()
                context.fill(CGRect(x: 130, y: 10, width: 100, height: 40))
                UIColor.white.setFill()
                context.fill(CGRect(x: 30, y: 20, width: 10, height: 10))
            }
            let server = try LibraryArtworkServer(images: [
                "red": try XCTUnwrap(red.pngData()), "blue": try XCTUnwrap(blue.pngData()),
                "poster": try XCTUnwrap(image(.white, size: CGSize(width: 120, height: 180)).pngData()),
                "logo": try XCTUnwrap(logo.pngData())
            ])
            do {
                let port = try await server.start()
                let namespace = UUID().uuidString
                func url(_ name: String) throws -> URL {
                    try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/\(name)/\(namespace)"))
                }
                let poster = try url("poster"), logo = try url("logo"), redURL = try url("red")
                let blueURL = try url("blue")
                for reference in [poster, logo, redURL, blueURL] {
                    for variant in [ArtworkImageVariant.posterPreview, .posterCard, .landscapeCard, .heroPreview, .heroBackdrop, .original] {
                        let decoded = await ArtworkImageCache.shared.image(for: reference, variant: variant)
                        _ = try XCTUnwrap(decoded, "Prewarm artwork before the measured publication boundary.")
                    }
                }
                return try await Fixture(
                    scene: scene, server: server, state: ContentState(poster: poster, backdrop: redURL, logo: logo),
                    artwork: [
                        FirstPaintArtwork(
                            image: try XCTUnwrap(ArtworkImageCache.shared.cachedImage(for: redURL, variant: .heroBackdrop)),
                            reference: .remote(redURL), variant: .heroBackdrop
                        ),
                        FirstPaintArtwork(
                            image: try XCTUnwrap(ArtworkImageCache.shared.cachedImage(for: blueURL, variant: .heroBackdrop)),
                            reference: .remote(blueURL), variant: .heroBackdrop
                        )
                    ], presentForFocus: presentForFocus
                )
            } catch {
                server.stop()
                throw error
            }
        }

        func prepareFocus() async throws {
            try await Self.waitUntil {
                self.window.layoutIfNeeded()
                return self.descendants(NativePosterButton.self, in: self.window)
                    .contains { $0.accessibilityLabel == "Layout 0-0" }
            }
            focusSystem = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
            let first = try poster(named: "Layout 0-0")
            host.target = first
            focusSystem.requestFocusUpdate(to: host)
            focusSystem.updateFocusIfNeeded()
            try await Self.waitUntil { self.focusSystem.focusedItem === first }
            try await Self.waitUntil {
                self.window.layoutIfNeeded()
                return self.probe.rowSizes.count == self.state.rows.count
            }
        }

        func prepare() async throws {
            try await prepareFocus()
            try await Self.waitUntil {
                self.window.layoutIfNeeded()
                return self.probe.rowSizes.count == self.state.rows.count
                    && self.probe.artwork?.backgroundSample != nil
                    && self.probe.artwork?.displayed?.artwork.variant == .heroBackdrop
            }
            try await Task.sleep(for: .milliseconds(650))
            backdrop = try XCTUnwrap(descendants(HeroWipeContainerView.self, in: window).first)
            let display = try XCTUnwrap(probe.artwork)
            itemID = try XCTUnwrap(display.displayed?.itemID)
            XCTAssertTrue(display.displayed?.artwork.image === backdrop?.frontImage,
                          "Start from the production renderer's real reported bitmap.")
            display.activate(owner: owner, itemID: itemID)
            reporter = HeroArtworkDisplayReporter(state: display, owner: owner, itemID: itemID, isActive: true)
            XCTAssertGreaterThan(probe.counts.sizeQueries, 0)
            XCTAssertGreaterThan(probe.counts.cardInputs, 0)
            XCTAssertGreaterThan(probe.fitting.rowCalls, 0, "The scoped hook must see the production row hosts.")
            XCTAssertGreaterThan(probe.fitting.columnCalls, 0)
            XCTAssertGreaterThan(probe.fitting.maskCalls, 0)
            // Warm both ambient keys, including their deliberate 180 ms first-use delay.
            _ = try await adopt(0)
            let redPixel = try pixel(at: CGPoint(x: 1700, y: 220))
            _ = try await adopt(1)
            let bluePixel = try pixel(at: CGPoint(x: 1700, y: 220))
            XCTAssertGreaterThan(redPixel[0] - redPixel[2], 50, "The real Home backdrop must paint red.")
            XCTAssertGreaterThan(bluePixel[2] - bluePixel[0], 50, "The real Home backdrop must paint blue.")
            try await Task.sleep(for: .milliseconds(950))
        }

        /// Cold view graph with already-decoded artwork, not a cold network or
        /// four-minute provider refresh. The interval includes initial layout
        /// and automatic renderer publication, unlike the settled-artwork probe.
        func remountAndWaitForArtwork() async throws -> Int {
            let previousArtwork = probe.artwork
            probe.artwork?.release(owner: owner)
            reporter = nil
            backdrop = nil
            window.rootViewController = nil
            probe.artwork = nil
            probe.ambient = nil
            probe.rowSizes.removeAll()
            probe.environments.removeAll()
            host = Host(state: state, probe: probe)
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            focusSystem.requestFocusUpdate(to: host)
            focusSystem.updateFocusIfNeeded()
            try await Self.waitUntil {
                self.window.layoutIfNeeded()
                guard self.probe.rowSizes.count == self.state.rows.count,
                      let display = self.probe.artwork,
                      display !== previousArtwork,
                      display.backgroundSample != nil,
                      display.displayed?.artwork.variant == .heroBackdrop else { return false }
                guard let focused = self.focusSystem.focusedItem as? NativePosterButton else { return false }
                return focused.isDescendant(of: self.host.view)
            }
            let display = try XCTUnwrap(probe.artwork)
            let front = try XCTUnwrap(descendants(HeroWipeContainerView.self, in: window).first)
            XCTAssertTrue(display.displayed?.artwork.image === front.frontImage,
                          "Measure real production bitmap adoption and reporting, not a test-only notification.")
            XCTAssertEqual((focusSystem.focusedItem as? NSObject)?.accessibilityLabel, "Layout 0-0")
            return display !== previousArtwork && display.displayed?.artwork.image === front.frontImage ? 1 : 0
        }

        func adopt(_ index: Int) async throws -> (publications: Int, samples: Int, palettes: Int) {
            let display = try XCTUnwrap(probe.artwork)
            let ambient = try XCTUnwrap(probe.ambient)
            let next = artwork[index]
            let changed = display.displayed?.artwork.image !== next.image
            let publications = ChangeCounter(), samples = ChangeCounter(), palettes = ChangeCounter()
            withObservationTracking { _ = display.displayed } onChange: {
                MainActor.assumeIsolated { publications.count += 1 }
            }
            // The sampler clears its previous answer first; count the eventual
            // matching answer below rather than mistaking that reset for work done.
            withObservationTracking { _ = ambient.colors } onChange: {
                MainActor.assumeIsolated { palettes.count += 1 }
            }
            // Exactly the existing same-slide bitmap adoption/report boundary.
            // No rootView replacement, focus move, or row mutation is timed here.
            backdrop?.frontImage = next.image
            reporter?.publish(next, itemID: itemID)
            try await Task.sleep(for: .milliseconds(1))
            try await Self.waitUntil {
                self.window.layoutIfNeeded()
                CATransaction.flush()
                guard display.displayed?.artwork.image === next.image,
                      let sample = display.sample(for: self.itemID),
                      let color = ambient.colors?.first else { return false }
                let components = Self.components(UIColor(color))
                return index == 0
                    ? sample.red > 0.95 && components[0] > 0.95
                    : sample.blue > 0.95 && components[2] > 0.95
            }
            if changed, display.sample(for: itemID) != nil { samples.count += 1 }
            XCTAssertTrue(backdrop?.frontImage === next.image)
            XCTAssertEqual(publications.count, changed ? 1 : 0)
            XCTAssertEqual(palettes.count, changed ? 1 : 0)
            return (publications.count, samples.count, palettes.count)
        }

        func assertSizes(equalTo expected: [String: CGSize]) {
            XCTAssertEqual(Set(probe.rowSizes.keys), Set(expected.keys))
            for (id, size) in expected {
                XCTAssertEqual(probe.rowSizes[id]?.width ?? 0, size.width, accuracy: 0.5, id)
                XCTAssertEqual(probe.rowSizes[id]?.height ?? 0, size.height, accuracy: 0.5, id)
            }
        }

        func checkContentAndFocus() async throws {
            let first = try poster(named: "Layout 0-0")
            var items = state.rows[0].items
            items[0].title = "Edited 0-0"
            state.rows[0] = FocusHeroRow(
                id: "row-0", itemIDs: items.map(\.stablePresentationID), leadItem: items.first, items: items
            )
            try await Self.waitUntil { first.accessibilityLabel == "Edited 0-0" }
            XCTAssertTrue(focusSystem.focusedItem === first, "A real title update must preserve native focus.")
            let last = try poster(named: "Layout 1-6")
            host.target = last
            focusSystem.requestFocusUpdate(to: host)
            focusSystem.updateFocusIfNeeded()
            try await Self.waitUntil { self.focusSystem.focusedItem === last }
            try await Task.sleep(for: .milliseconds(650))
            let frame = last.convert(last.bounds, to: window)
            XCTAssertTrue(window.bounds.intersects(frame), "Native row handoff must reveal its focused card.")
            let firstPortrait = try poster(named: "Layout 1-0")
            var ancestor = firstPortrait.superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            let scroll = try XCTUnwrap(ancestor as? UIScrollView)
            let middlePortrait = try poster(named: "Layout 1-3")
            host.target = middlePortrait
            focusSystem.requestFocusUpdate(to: host)
            focusSystem.updateFocusIfNeeded()
            try await Self.waitUntil { self.focusSystem.focusedItem === middlePortrait }
            try await Task.sleep(for: .milliseconds(950))
            let start = firstPortrait.convert(firstPortrait.bounds, to: window)
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x + start.maxX - 60, y: 0), animated: false)
            try await Task.sleep(for: .milliseconds(150))
            let visible = firstPortrait.convert(firstPortrait.bounds, to: window)
            XCTAssertEqual(visible.maxX, 60, accuracy: 1)
            let point = CGPoint(x: 30, y: visible.midY)
            let white = try pixel(at: point)
            let originalImage = try XCTUnwrap(firstPortrait.image)
            let originalPreparation = firstPortrait.prepareArtwork
            let black = UIGraphicsImageRenderer(size: originalImage.size).image {
                UIColor.black.setFill()
                $0.fill(CGRect(origin: .zero, size: originalImage.size))
            }
            defer {
                firstPortrait.prepareArtwork = originalPreparation
                firstPortrait.updateImage(originalImage)
            }
            firstPortrait.prepareArtwork = { _ in black }
            firstPortrait.updateImage(black)
            let dark = try pixel(at: point)
            XCTAssertEqual(firstPortrait.convert(firstPortrait.bounds, to: window), visible)
            XCTAssertTrue(focusSystem.focusedItem === middlePortrait)
            // PinnedSidebarFeather deliberately retains only 10% beneath the
            // icons. Subtract the same background instead of requiring opacity.
            XCTAssertEqual(Double(white[0] - dark[0]), 255 * 0.1, accuracy: 5,
                           "The overscan gutter must paint the real bitmap through the 10% sidebar feather.")
        }

        func poster(named title: String) throws -> NativePosterButton {
            try XCTUnwrap(descendants(NativePosterButton.self, in: window).first { $0.accessibilityLabel == title })
        }

        private func descendants<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants(type, in: $0) }
        }

        private func pixel(at point: CGPoint) throws -> [Int] {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let crop = try XCTUnwrap(image.cgImage?.cropping(to: CGRect(origin: point, size: CGSize(width: 1, height: 1))))
            var bytes = [UInt8](repeating: 0, count: 4)
            try bytes.withUnsafeMutableBytes {
                let context = try XCTUnwrap(CGContext(
                    data: $0.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                ))
                context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            return bytes.map(Int.init)
        }

        private static func components(_ color: UIColor) -> [CGFloat] {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            _ = color.getRed(&r, green: &g, blue: &b, alpha: &a)
            return [r, g, b]
        }

        static func waitUntil(
            file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
        ) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !condition(), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            guard condition() else {
                XCTFail("Production Home did not reach the required artwork/layout state.", file: file, line: line)
                throw FixtureError.timeout
            }
        }

        func close() {
            probe.artwork?.release(owner: owner)
            reporter = nil
            if window === previous {
                host.dismiss(animated: false)
            } else {
                window.isHidden = true
                window.rootViewController = nil
                previous?.makeKeyAndVisible()
            }
            server.stop()
        }
    }

    private enum FixtureError: Error { case timeout }
}
#endif
