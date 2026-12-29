import XCTest
import CoreModels
@testable import FeatureHomeCore

@MainActor
final class HomeEmptySectionPresentationTests: XCTestCase {
    private func definition(_ id: String, account: String = "server") -> HomeServerRowDefinition {
        .init(
            accountID: account, serverName: "Media server", providerKind: .silo,
            section: .init(id: id, kind: .recommendations, title: id)
        )
    }

    private func issue(_ row: HomeServerRowDefinition, reason: HomeSectionIssue.Reason = .empty) -> HomeSectionIssue {
        .init(choice: HomeRowChoice(serverRow: row), reason: reason)
    }

    private func visibility(_ rows: [HomeServerRowDefinition]) -> HomeLibraryVisibility {
        .init(rowCustomization: .init(
            defaults: .custom, order: rows.map(\.id), shown: Set(rows.map(\.id)), serverRows: rows
        ))
    }

    func testDismissalHidesOnlyTheSelectedEmptyRowWithoutChangingItsEnabledState() {
        let seasonal = definition("seasonal")
        let another = definition("another")
        let otherAccount = definition("seasonal", account: "other")
        var settings = visibility([seasonal, another, otherAccount])
        settings.dismissedEmptyHomeRows = [seasonal.id]
        var content = HomeViewModel.Content()
        content.sectionIssues = [issue(seasonal), issue(another), issue(otherAccount)]
        let rows = HomePresentationRow.resolve(rows: [], content: content, visibility: settings)
        XCTAssertEqual(rows.map(\.id), [another.id, otherAccount.id])
        XCTAssertTrue(settings.isHomeRowVisible(HomeRowChoice(serverRow: seasonal)))
        XCTAssertEqual(content.sectionIssues.count, 3, "The editor retains completed-load evidence.")
    }

    func testDismissedRowReturnsWithContentAndHidesAgainOnlyWhenEmpty() throws {
        let seasonal = definition("seasonal")
        var settings = visibility([seasonal])
        settings.dismissedEmptyHomeRows = [seasonal.id]
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie)
        var content = HomeViewModel.Content(serverRows: [.init(definition: seasonal, items: [item])])
        content.sectionIssues = [issue(seasonal)]
        let rows = HomePresentationRow.resolve(rows: [], content: content, visibility: settings)
        XCTAssertEqual(rows.map(\.id), [seasonal.id])
        guard case let .library(row) = try XCTUnwrap(rows.first).source else {
            return XCTFail("Expected the populated row.")
        }
        XCTAssertEqual(row.section.items, [item])
        content.serverRows = [.init(definition: seasonal, items: [])]
        XCTAssertTrue(HomePresentationRow.resolve(rows: [], content: content, visibility: settings).isEmpty)
    }

    func testDismissalAndShowcaseNeverHideFailuresOrLoadingContent() {
        let seasonal = definition("seasonal")
        var settings = visibility([seasonal])
        settings.dismissedEmptyHomeRows = [seasonal.id]
        for reason: HomeSectionIssue.Reason in [.failed(.serverUnreachable), .notReturned, .sourceUnavailable] {
            var content = HomeViewModel.Content()
            content.sectionIssues = [issue(seasonal, reason: reason)]
            for showsMessages in [false, true] {
                let rows = HomePresentationRow.resolve(
                    rows: [], content: content, visibility: settings, showsEmptySectionMessages: showsMessages
                )
                XCTAssertEqual(rows.map(\.id), [seasonal.id])
            }
        }
        var loading = HomeViewModel.Content(serverRows: [
            .init(definition: seasonal, items: [], isLoading: true)
        ])
        loading.sectionIssues = [issue(seasonal)]
        XCTAssertEqual(HomePresentationRow.resolve(
            rows: [], content: loading, visibility: settings, showsEmptySectionMessages: false
        ).map(\.id), [seasonal.id])
    }

    func testShowcaseOmitsConfirmedEmptyRowsWithoutSavingADismissal() {
        let seasonal = definition("seasonal")
        let settings = visibility([seasonal])
        var content = HomeViewModel.Content()
        content.sectionIssues = [issue(seasonal)]
        XCTAssertTrue(HomePresentationRow.resolve(
            rows: [], content: content, visibility: settings, showsEmptySectionMessages: false
        ).isEmpty)
        XCTAssertEqual(HomePresentationRow.resolve(
            rows: [], content: content, visibility: settings
        ).map(\.id), [seasonal.id])
        XCTAssertTrue(settings.dismissedEmptyHomeRows.isEmpty)
    }

    func testUpcomingCopiesKeepSeparateEmptyMessagesAndRecoverFromFailure() async throws {
        let original = HomeRowID.global(.upcoming)
        let copy = HomeRowID.upcomingCopy(UUID())
        var settings = HomeLibraryVisibility(rowCustomization: .init(
            defaults: .custom, order: [original, copy], shown: [original, copy]
        ))
        settings.setUpcomingCategories([.movies], for: original)
        settings.setUpcomingCategories([.otherEpisodes], for: copy)
        let feed = UpcomingFeedModel()
        let date = Date()
        func rows() -> [HomePresentationRow] {
            HomePresentationRow.resolve(
                rows: [], content: .init(), visibility: settings, upcoming: feed.homeReleases(now: date),
                fallbacks: .init(upcoming: feed.homeRowFallback)
            )
        }
        XCTAssertEqual(rows().map(\.source), [.releases([]), .releases([])])
        await feed.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { .init() }
        settings.dismissedEmptyHomeRows = [original]
        XCTAssertEqual(rows().map(\.id), [copy])
        guard case let .library(empty) = try XCTUnwrap(rows().first).source else { return XCTFail("Missing empty copy") }
        XCTAssertEqual(empty.issue?.reason, .empty)

        await feed.refresh(scope: "viewer", namespace: nil, force: true, isCurrent: { true }) {
            .init(failedSourceCount: 1)
        }
        XCTAssertEqual(rows().map(\.id), [original, copy])
        for row in rows() {
            guard case let .library(status) = row.source, case .failed = status.issue?.reason else {
                return XCTFail("A dismissed empty message must not suppress Retry.")
            }
        }
        let release = UpcomingRelease(
            id: "film", titleKey: "film", item: .init(id: "film", title: "Film", kind: .movie),
            date: date, datePrecision: .dateOnly, kind: .digital, interests: [.watchlist]
        )
        feed.refreshRevision += 1
        await feed.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { .init(releases: [release]) }
        XCTAssertEqual(rows().first?.source, .releases([release]))
        XCTAssertEqual(rows().last?.source, .library(empty))
    }

    func testSupersededUpcomingRefreshKeepsTheSlotUntilTheNewRevisionFinishes() async {
        let feed = UpcomingFeedModel()
        await feed.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) {
            await MainActor.run { feed.refreshRevision += 1 }
            return .init()
        }
        XCTAssertEqual(feed.homeRowFallback, .loading)
        await feed.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { .init() }
        XCTAssertEqual(feed.homeRowFallback, .empty)
        await feed.refresh(scope: "other", namespace: nil, isCurrent: { true }) { throw CancellationError() }
        XCTAssertEqual(feed.homeRowFallback, .hidden)
    }

    func testUpcomingProgressAndCompletionCoalesceOnHomeOnlyDuringNavigation() async throws {
        let feed = UpcomingFeedModel()
        let date = Date()
        func film(_ id: String) -> UpcomingRelease {
            UpcomingRelease(
                id: id, titleKey: id, item: .init(id: id, title: id, kind: .movie),
                date: date, datePrecision: .dateOnly, kind: .digital, interests: [.watchlist]
            )
        }
        let first = film("first"), interim = film("interim"), final = film("final")
        await feed.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { .init(releases: [first]) }
        feed.deferHomeUpdates(until: .now + .milliseconds(200))
        await feed.refresh(scope: "viewer", namespace: nil, force: true, isCurrent: { true }) { progress in
            await progress([interim])
            await MainActor.run {
                XCTAssertTrue(feed.visibleReleases.contains(interim))
                XCTAssertEqual(feed.homeReleases(now: date).upcoming, [first])
            }
            return .init(releases: [final], failedSourceCount: 1)
        }
        XCTAssertEqual(feed.visibleReleases, [final])
        XCTAssertEqual(feed.homeRowFallback, .empty)
        XCTAssertEqual(feed.homeReleases(now: date).upcoming, [first])
        let deadline = ContinuousClock.now + .milliseconds(400)
        feed.deferHomeUpdates(until: deadline)
        let timeout = deadline + .seconds(2)
        while feed.homeRowFallback == .empty, ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertGreaterThanOrEqual(ContinuousClock.now, deadline)
        XCTAssertEqual(feed.homeReleases(now: date).upcoming, [final])
        XCTAssertEqual(feed.homeRowFallback, .failed)

        feed.deferHomeUpdates(until: .now + .seconds(5))
        await feed.refresh(scope: "viewer", namespace: nil, force: true, isCurrent: { true }) { .init(releases: [first]) }
        feed.invalidate()
        XCTAssertTrue(feed.homeReleases(now: date).upcoming.isEmpty)
        XCTAssertEqual(feed.homeRowFallback, .loading)
    }

    func testCustomReleaseSourceWaitsForTheFeedEvenAfterHomeFinishes() throws {
        let section = CollectionSection(name: "Next releases", sources: [.init(home: .upcoming)])
        let settings = HomeLibraryVisibility(
            rowCustomization: .init(defaults: .custom, hidden: [.global(.upcoming)], shown: [section.rowID]),
            collectionSections: [section], dismissedEmptyHomeRows: [section.rowID]
        )
        var content = HomeViewModel.Content(collectionRows: [.init(definition: section)])
        content.sectionIssues = [.init(choice: .init(collectionSection: section), reason: .empty)]
        let pending = HomePresentationRow.resolve(
            rows: [], content: content, visibility: settings, fallbacks: .init(upcoming: .loading)
        )
        XCTAssertEqual(pending.map(\.id), [section.rowID])
        guard case let .library(row) = try XCTUnwrap(pending.first).source else { return XCTFail("Missing custom row") }
        XCTAssertTrue(row.isLoading)
        XCTAssertNil(row.issue)
        XCTAssertTrue(HomePresentationRow.resolve(
            rows: [], content: content, visibility: settings, fallbacks: .init(upcoming: .empty)
        ).isEmpty)
    }

    func testSharedLoadingPlaceholdersSurviveAnEarlierEmptyResult() throws {
        let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.watchlist) })
        let settings = HomeLibraryVisibility(
            rowCustomization: .init(defaults: .custom, shown: [choice.id]),
            dismissedEmptyHomeRows: [choice.id]
        )
        var content = HomeViewModel.Content()
        content.sectionIssues = [.init(choice: choice, reason: .empty)]
        let rows = HomePresentationRow.resolve(
            rows: [.init(kind: .watchlist, loadingPlaceholderCount: 8)],
            content: content, visibility: settings, showsEmptySectionMessages: false
        )
        guard case let .home(row) = try XCTUnwrap(rows.first).source else {
            return XCTFail("Keep the active loading row.")
        }
        XCTAssertEqual(row.loadingPlaceholderCount, 8)
    }

    func testDismissalPersistsPerProfileAndCanBeRestored() throws {
        let name = "HomeEmptySectionPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = HomeLibraryVisibilityStore(defaults: defaults, namespace: "one")
        let other = HomeLibraryVisibilityStore(defaults: defaults, namespace: "two")
        let row = definition("seasonal")
        let initial = visibility([row])
        store.save(initial)
        let model = HomeLibraryVisibilityModel(store: store)
        model.setEmptyHomeRowDismissed(true, id: row.id)
        let restored = HomeLibraryVisibilityModel(store: store)
        XCTAssertEqual(restored.visibility.dismissedEmptyHomeRows, [row.id])
        XCTAssertEqual(restored.visibility.rowCustomization, initial.rowCustomization)
        XCTAssertTrue(other.load().dismissedEmptyHomeRows.isEmpty)
        restored.setEmptyHomeRowDismissed(false, id: row.id)
        XCTAssertEqual(store.load(), initial)
    }

    func testLegacySettingsDoNotDismissMessagesAndNewSettingsRoundTrip() throws {
        let legacy = try JSONDecoder().decode(HomeLibraryVisibility.self, from: Data("{}".utf8))
        XCTAssertTrue(legacy.dismissedEmptyHomeRows.isEmpty)
        var settings = visibility([definition("seasonal")])
        settings.dismissedEmptyHomeRows = [definition("seasonal").id]
        XCTAssertEqual(
            try JSONDecoder().decode(HomeLibraryVisibility.self, from: JSONEncoder().encode(settings)), settings
        )
    }
}
