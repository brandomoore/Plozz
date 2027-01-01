import XCTest
@testable import CoreModels

@MainActor
final class DroppedShowsTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var model: DroppedShowsModel!

    override func setUp() async throws {
        suiteName = "DroppedShowsTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        model = DroppedShowsModel(defaults: defaults)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: Model

    func testDroppingAnEpisodeDropsItsShowEverywhere() {
        model.setDropped(true, for: episode(), at: date(10))
        XCTAssertTrue(model.isDropped(series()))
        XCTAssertTrue(model.isDropped(episode(id: "e2", number: 2)))
        XCTAssertFalse(model.isDropped(series(tvdb: "999")))
        XCTAssertEqual(model.droppedRecords(namespace: nil).map(\.title), ["Silo"])

        model.setDropped(false, for: series(), at: date(20))
        XCTAssertFalse(model.isDropped(episode()))
        XCTAssertEqual(model.records(namespace: nil).count, 1, "Undropping keeps the newer decision")
    }

    func testViewerDecisionBeatsARecordFromAClockThatRanAhead() {
        XCTAssertTrue(model.applySyncRecords([record(dropped: true, at: date(500))], namespace: nil))
        model.setDropped(false, for: series(), at: date(100))
        let current = model.record(for: series())
        XCTAssertEqual(current?.isDropped, false)
        XCTAssertGreaterThan(current?.changedAt ?? .distantPast, date(500))
    }

    func testOlderTrackerAndSyncDecisionsLoseAndTiesGoToUndropped() {
        model.setDropped(false, for: series(), at: date(50))
        XCTAssertFalse(model.applyTrackerDecision(
            true, identities: identities(), title: nil, year: nil, at: date(40), namespace: nil
        ))
        XCTAssertFalse(model.applySyncRecords([record(dropped: true, at: date(50))], namespace: nil))
        XCTAssertFalse(model.isDropped(series()))

        XCTAssertTrue(model.applyTrackerDecision(
            true, identities: identities(), title: nil, year: nil, at: date(60), namespace: nil
        ))
        XCTAssertTrue(model.isDropped(series()))
    }

    func testContradictoryIDsNameADifferentShow() throws {
        model.setDropped(true, for: series(), at: date(10))
        let lookalike = series(tvdb: "999", tmdb: "200")
        XCTAssertFalse(model.isDropped(lookalike), "A shared TMDb id doesn't outweigh a different TVDb id")
    }

    func testFinishingAnEpisodeUndropsOnlyWhenNewerThanTheDrop() {
        model.setDropped(true, for: series(), at: date(100))
        XCTAssertFalse(model.noteWatched(episode(), at: date(105), tolerance: DroppedShowsModel.serverWatchTolerance))
        XCTAssertTrue(model.isDropped(series()))
        XCTAssertTrue(model.noteWatched(episode(), at: date(100 + 11 * 60), tolerance: DroppedShowsModel.serverWatchTolerance))
        XCTAssertFalse(model.isDropped(series()))
    }

    func testAWatchInAnotherAppUndropsOnlyWellAfterTheDrop() {
        model.setDropped(true, for: series(), at: date(100))
        var watched = episode()
        watched.lastPlayedAt = date(100 + 5 * 60)
        model.noteServerWatches([watched])
        XCTAssertTrue(model.isDropped(series()), "Within clock drift of the drop")
        watched.lastPlayedAt = date(100 + 60 * 60)
        model.noteServerWatches([watched])
        XCTAssertFalse(model.isDropped(series()))
    }

    func testMergedRecordKeepsItsKeyAndStaysWellFormed() throws {
        let original = try XCTUnwrap(DroppedShowRecord(
            identities: [identity("tmdb", "100")], title: "Silo", year: nil, isDropped: true, changedAt: date(10)
        ))
        XCTAssertTrue(model.applySyncRecords([original], namespace: nil))
        model.setDropped(false, for: series(), at: date(20))
        let stored = try XCTUnwrap(model.records(namespace: nil).first)
        XCTAssertEqual(stored.key, "tmdb:100")
        XCTAssertTrue(stored.identities.contains(identity("tvdb", "1")))
        XCTAssertTrue(stored.isWellFormed)

        let renamed = try XCTUnwrap(DroppedShowRecord(
            identities: [identity("tvdb", "2")], title: "Other", year: nil, isDropped: true, changedAt: date(30)
        ))
        let forged = try JSONDecoder().decode(
            DroppedShowRecord.self,
            from: JSONEncoder().encode(renamed)
                .replacing(Data("tvdb:2".utf8), with: Data("tmdb:100".utf8))
        )
        XCTAssertFalse(forged.isWellFormed)
        XCTAssertFalse(model.applySyncRecords([forged], namespace: nil))
    }

    func testProfilesKeepSeparateDecisions() {
        model.bind { "kid" }
        model.setDropped(true, for: series(), at: date(10))
        XCTAssertTrue(model.isDropped(series()))
        XCTAssertTrue(model.records(namespace: nil).isEmpty)
        model.bind { nil }
        XCTAssertFalse(model.isDropped(series()))
    }

    func testDropActionFollowsStateAndNeedsAShow() {
        XCTAssertNil(MediaItemActionCatalog.dropAction(for: series(), isDropped: false))
        XCTAssertNil(MediaItemActionCatalog.dropAction(for: episode(), isDropped: false))
        XCTAssertEqual(MediaItemActionCatalog.dropAction(for: series(), isDropped: true), .undropShow)
        XCTAssertNil(MediaItemActionCatalog.dropAction(for: episode(), isDropped: nil))
        XCTAssertNil(MediaItemActionCatalog.dropAction(
            for: MediaItem(id: "m", title: "Movie", kind: .movie, providerIDs: ["Tmdb": "5"]), isDropped: false
        ))
        var started = series()
        started.hasBeenPlayed = true
        XCTAssertEqual(MediaItemActionCatalog.dropAction(for: started, isDropped: false), .dropShow)
        var partial = episode()
        partial.resumePosition = 25
        XCTAssertEqual(MediaItemActionCatalog.dropAction(for: partial, isDropped: false), .dropShow)
    }

    func testNextUpNeedsViewingEvidenceForTheSameShowButCanAlwaysBeDismissed() {
        let next = ContinueWatchingPolicy.serverMember(episode(id: "second", number: 2))
        func actions(_ siblings: [MediaItem]) -> [MediaItemAction] {
            MediaItemActionCatalog.actions(
                for: next, supportsWatchState: true, isDropped: false,
                context: .init(orderedSiblings: siblings, isWatchHistoryRow: true)
            )
        }
        XCTAssertTrue(actions([]).contains(.removeFromContinueWatching))
        XCTAssertFalse(actions([]).contains(.dropShow))
        var dated = next
        dated.lastPlayedAt = Date()
        XCTAssertEqual(MediaItemActionCatalog.dropAction(
            for: dated, isDropped: false, context: .init(isWatchHistoryRow: true)
        ), .dropShow)
        var previous = episode()
        previous.isPlayed = true
        XCTAssertTrue(actions([previous, next]).contains(.dropShow))
        var extra = previous
        extra.isExtra = true
        XCTAssertFalse(actions([extra, next]).contains(.dropShow))
        previous.providerIDs = ["SeriesTvdb": "2"]
        XCTAssertFalse(actions([previous, next]).contains(.dropShow))
    }

    func testTrackerWatchEnablesDropOnAnUnplayedSuccessorOnlyForThatSeries() throws {
        let history = TrackerWatchHistory(enabled: true)
        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer", observations: [
            .init(recordID: "watch", kind: .episode, identities: [.external(source: "series-tvdb:s1e1", value: "1")],
                  season: 1, episode: 1, fact: .watched(at: Date()))
        ], expectedCount: 1)])
        let next = episode(id: "second", number: 2)
        XCTAssertEqual(MediaItemActionCatalog.dropAction(for: next, isDropped: false, trackerHistory: history), .dropShow)
        XCTAssertNil(MediaItemActionCatalog.dropAction(for: series(tvdb: "2"), isDropped: false, trackerHistory: history))
    }

    func testTrackerPlaybackAtZeroDoesNotEnableDrop() throws {
        let history = TrackerWatchHistory(enabled: true)
        for percent in [0.0, 1.0] {
            history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer", observations: [
                .init(recordID: "pause", kind: .episode, identities: [.external(source: "series-tvdb:s1e1", value: "1")],
                      season: 1, episode: 1, fact: .resumePercentage(percent: percent, updatedAt: Date()))
            ], expectedCount: 1)])
            XCTAssertEqual(MediaItemActionCatalog.dropAction(for: series(), isDropped: false, trackerHistory: history),
                           percent == 0 ? nil : .dropShow)
        }
    }

    func testWatchingADroppedAnimeAdvancesItsList() throws {
        let dropped = try TrackerAnimeListProgress(
            status: .dropped, episodesWatched: 4, repeats: nil, score: nil, updatedAt: nil
        )
        let result = try AnimeListPlay.episode(5).update(existing: dropped, total: 12)
        XCTAssertEqual(result?.progress, 5)
        XCTAssertEqual(result?.completed, false)
    }

    // MARK: Tracker sync

    func testFirstSyncImportsTrackerDropsAndPushesPlozzDrops() async throws {
        model.setDropped(true, for: series(tvdb: "7", tmdb: "70", title: "Severance"), at: date(10))
        let tracker = FakeDroppedDestination(entries: [
            DroppedShowEntry(identities: [identity("tvdb", "1")], title: "Silo", droppedAt: date(5))
        ])
        let report = try await sync(tracker)

        XCTAssertEqual(report, .init(imported: 1, pushed: 1, failed: 0))
        XCTAssertTrue(model.isDropped(series()))
        let writes = await tracker.writes
        XCTAssertEqual(writes, [.init(dropped: true, tvdb: "7")])
    }

    func testTrackerUndropSinceLastSyncUndropsPlozz() async throws {
        let tracker = FakeDroppedDestination(entries: [
            DroppedShowEntry(identities: [identity("tvdb", "1")], title: "Silo", droppedAt: date(5))
        ])
        _ = try await sync(tracker, now: date(20))
        XCTAssertTrue(model.isDropped(series()))

        await tracker.setEntries([])
        let report = try await sync(tracker, now: date(30))
        XCTAssertEqual(report.imported, 1)
        XCTAssertFalse(model.isDropped(series()))
        let writes = await tracker.writes
        XCTAssertTrue(writes.isEmpty, "The tracker already agrees")
    }

    func testPlozzUndropAfterTheTrackerDropIsPushed() async throws {
        let tracker = FakeDroppedDestination(entries: [
            DroppedShowEntry(identities: [identity("tvdb", "1")], title: "Silo", droppedAt: date(5))
        ])
        _ = try await sync(tracker, now: date(20))
        model.setDropped(false, for: series(), at: date(25))

        let report = try await sync(tracker, now: date(30))
        XCTAssertEqual(report.pushed, 1)
        let writes = await tracker.writes
        XCTAssertEqual(writes, [.init(dropped: false, tvdb: "1")])
        XCTAssertFalse(model.isDropped(series()))
    }

    func testOlderPlozzUndropLosesToANewerDatedTrackerDrop() async throws {
        model.setDropped(false, for: series(), at: date(10))
        let tracker = FakeDroppedDestination(entries: [
            DroppedShowEntry(identities: [identity("tvdb", "1")], droppedAt: date(15))
        ])
        _ = try await sync(tracker)
        XCTAssertTrue(model.isDropped(series()))
        let writes = await tracker.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testRefusedShowIsNotRetriedUntilTheViewerDecidesAgain() async throws {
        model.setDropped(true, for: series(), at: date(10))
        let tracker = FakeDroppedDestination(entries: [], refuses: true)
        let first = try await sync(tracker, now: date(20))
        let repeated = try await sync(tracker, now: date(30))
        model.setDropped(false, for: series(), at: date(40))
        model.setDropped(true, for: series(), at: date(50))
        let redecided = try await sync(tracker, now: date(60))
        XCTAssertEqual([first.failed, repeated.failed, redecided.failed], [1, 0, 1])
    }

    func testAnotherAccountStartsFromScratch() async throws {
        let tracker = FakeDroppedDestination(entries: [
            DroppedShowEntry(identities: [identity("tvdb", "1")], droppedAt: date(5))
        ])
        _ = try await sync(tracker, now: date(20))
        let other = FakeDroppedDestination(entries: [], scope: "trakt#other")
        let report = try await sync(other, now: date(30))
        XCTAssertEqual(report.imported, 0, "A missing show on a different account isn't an undrop")
        XCTAssertTrue(model.isDropped(series()))
    }

    func testAnimeEntriesGainLibraryIDsFromTheBridge() {
        let bridge = AnimeIDBridge(mappings: [AnimeIDMapping(aniList: "21", tvdb: "1")])
        let widened = DroppedShowTrackerSync.widen([identity("anilist", "21")], bridge: bridge)
        XCTAssertEqual(widened, [identity("anilist", "21"), identity("tvdb", "1")])
        let contradicted = DroppedShowTrackerSync.widen([identity("anilist", "21"), identity("tvdb", "9")], bridge: bridge)
        XCTAssertEqual(contradicted, [identity("anilist", "21"), identity("tvdb", "9")])
    }

    // MARK: Helpers

    private func sync(_ tracker: FakeDroppedDestination, now: Date? = nil) async throws -> DroppedShowTrackerSync.Report {
        let clock = now ?? date(100)
        return try await DroppedShowTrackerSync(model: model, defaults: defaults, now: { clock })
            .sync(tracker, namespace: nil, isCurrent: { true })
    }

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_000_000 + seconds) }

    private func identity(_ namespace: String, _ value: String) -> DroppedShowIdentity {
        DroppedShowIdentity(namespace: namespace, value: value)!
    }

    private func identities() -> [DroppedShowIdentity] {
        [identity("tmdb", "100"), identity("tvdb", "1")]
    }

    private func record(dropped: Bool, at date: Date) -> DroppedShowRecord {
        DroppedShowRecord(identities: identities(), title: "Silo", year: 2023, isDropped: dropped, changedAt: date)!
    }

    private func series(tvdb: String = "1", tmdb: String = "100", title: String = "Silo") -> MediaItem {
        MediaItem(id: "series-\(tvdb)", title: title, kind: .series, providerIDs: ["Tvdb": tvdb, "Tmdb": tmdb])
    }

    private func episode(id: String = "e1", number: Int = 1) -> MediaItem {
        MediaItem(
            id: id, title: "Episode \(number)", kind: .episode, parentTitle: "Silo", seasonNumber: 1,
            episodeNumber: number, seriesID: "series-1", providerIDs: ["SeriesTvdb": "1", "SeriesTmdb": "100"]
        )
    }
}

private actor FakeDroppedDestination: DroppedShowDestination {
    struct Write: Equatable {
        let dropped: Bool
        let tvdb: String
    }

    nonisolated let id = WatchlistDestinationID(rawValue: "trakt")!
    nonisolated let reconciliationScope: String
    nonisolated var cacheIdentityScope: String { reconciliationScope }
    private(set) var writes: [Write] = []
    private var entries: [DroppedShowEntry]
    private let refuses: Bool

    init(entries: [DroppedShowEntry], refuses: Bool = false, scope: String = "trakt#account") {
        self.entries = entries
        self.refuses = refuses
        reconciliationScope = scope
    }

    func setEntries(_ entries: [DroppedShowEntry]) { self.entries = entries }

    func resolve(_ target: WatchlistMutationTarget) async throws -> WatchlistDestinationBinding? {
        guard let tvdb = target.externalIDs.first(where: { $0.namespace == .tvdb }) else { return nil }
        return WatchlistDestinationBinding(destinationID: id, opaqueValue: tvdb.value)
    }

    func fetchDroppedShows() async throws -> [DroppedShowEntry] { entries }

    func applyDropped(
        _ dropped: Bool, to binding: WatchlistDestinationBinding, expectedReconciliationScope: String
    ) async throws {
        guard !refuses else { throw WatchlistDestinationError.permanent }
        writes.append(Write(dropped: dropped, tvdb: binding.opaqueValue))
        let ids = [DroppedShowIdentity(namespace: "tvdb", value: binding.opaqueValue)!]
        if dropped {
            entries.append(DroppedShowEntry(identities: ids, droppedAt: Date()))
        } else {
            entries.removeAll { DroppedShowIdentity.sameShow($0.identities, ids) }
        }
    }
}
