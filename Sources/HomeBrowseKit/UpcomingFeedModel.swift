import CoreModels
import CoreNetworking
import Foundation
import Observation

public struct UpcomingFeedSnapshot: Sendable {
    public var releases: [UpcomingRelease]
    public var failedSourceCount: Int
    public var failedAccountIDs: Set<String>
    var deniedAccountIDs = Set<String>()
    public var requestsFailed: Bool
    public var failedTitleInterests: [String: Set<UpcomingInterest>]
    public var failedEpisodeStateTitles: Set<String>

    public init(
        releases: [UpcomingRelease] = [], failedSourceCount: Int = 0,
        failedAccountIDs: Set<String> = [], requestsFailed: Bool = false,
        failedTitleInterests: [String: Set<UpcomingInterest>] = [:],
        failedEpisodeStateTitles: Set<String> = []
    ) {
        self.releases = releases
        self.failedSourceCount = failedSourceCount
        self.failedAccountIDs = failedAccountIDs
        self.requestsFailed = requestsFailed
        self.failedTitleInterests = failedTitleInterests
        self.failedEpisodeStateTitles = failedEpisodeStateTitles
    }
}

@MainActor
@Observable
public final class UpcomingFeedModel {
    public enum Layout: String { case timeline, week, month }
    @ObservationIgnored private var layoutKey: String?
    public var layout: Layout = .timeline {
        didSet {
            if let layoutKey { defaults.set(layout.rawValue, forKey: layoutKey) }
        }
    }
    public private(set) var releases: [UpcomingRelease] = [] {
        didSet { updateHomeRow() }
    }
    public private(set) var isLoading = false
    @ObservationIgnored private var fallback: HomePresentationRow.Fallbacks.Upcoming = .loading {
        didSet { updateHomeRow() }
    }
    package private(set) var homeRowFallback: HomePresentationRow.Fallbacks.Upcoming = .loading
    private var homeRowReleases: [UpcomingRelease] = []
    @ObservationIgnored private var resumeHomeUpdatesAt: ContinuousClock.Instant?
    @ObservationIgnored private nonisolated(unsafe) var homeUpdate: Task<Void, Never>?
    public private(set) var failedSourceCount = 0
    public private(set) var confirmedReleases: [UpcomingRelease]?
    public private(set) var scopeKey: String?
    public var filters = UpcomingFilters()
    public private(set) var hiddenTitles = Set<String>()
    private var lastHiddenKeys = Set<String>()
    public var canUndoHide: Bool { !lastHiddenKeys.isEmpty }
    public var refreshRevision = 0 {
        didSet {
            refreshedAt = nil
            confirmedReleases = nil
        }
    }
    @ObservationIgnored public var droppedShows: DroppedShowsModel?
    @ObservationIgnored package weak var trackerHistory: TrackerWatchHistory?
    @ObservationIgnored private var lastHistoryPlan: HistoryRowPlan?
    @ObservationIgnored private var hiddenKey: String?
    @ObservationIgnored private var refreshedAt: Date?
    @ObservationIgnored private nonisolated(unsafe) var task: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var interestObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var isRetired = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let cache: UpcomingFeedCache?

    public init(defaults: UserDefaults = .standard, cache: UpcomingFeedCache? = nil) {
        self.defaults = defaults
        self.cache = cache
        interestObservers = [
            Notification.Name.universalWatchlistDidChange, .universalWatchlistCacheDidLoad,
            .personalRequestsDidChange
        ].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isRetired else { return }
                    self.refreshRevision += 1
                }
            }
        }
    }

    deinit {
        task?.cancel()
        homeUpdate?.cancel()
        for observer in interestObservers { NotificationCenter.default.removeObserver(observer) }
    }

    public var visibleReleases: [UpcomingRelease] {
        undroppedReleases.filter { !$0.isHidden(by: hiddenTitles) && filters.includes($0) }
    }

    public func homeReleases(continuingEpisodes: [MediaItem] = [], now: Date = Date()) -> UpcomingHomeReleases {
        let undropped = excludingDroppedShows(homeRowReleases)
        var rows = UpcomingHomeReleases(
            undropped, hiddenTitles: hiddenTitles,
            continuingEpisodes: continuingEpisodes, now: now
        )
        rows.counts.dropped = homeRowReleases.count - undropped.count
        return rows
    }

    package func recordPresentation(_ rows: [HomePresentationRow], releases: UpcomingHomeReleases) {
        guard let trackerHistory, trackerHistory.enabled else { return }
        let refresh = trackerHistory.diagnosticRefresh
        var plan = HistoryRowPlan(refresh: refresh, counts: isLoading ? nil : releases.counts)
        for row in rows {
            if row.id.isUpcoming, plan.upcoming != .populated { plan.upcoming = HistoryRowPlan.state(row) }
            if plan.continuing != .populated,
               row.id == .global(.continueWatching) || row.choice.serverRow?.section.kind == .continueWatching {
                plan.continuing = HistoryRowPlan.state(row)
            }
        }
        guard plan != lastHistoryPlan else { return }
        if let counts = plan.counts, lastHistoryPlan?.refresh != refresh || lastHistoryPlan?.counts != counts {
            LibraryDiagnosticJournal.shared.recordUpcoming(.homeFilter(counts: counts), refresh: refresh)
        }
        if lastHistoryPlan?.refresh != refresh || lastHistoryPlan?.continuing != plan.continuing
            || lastHistoryPlan?.upcoming != plan.upcoming {
            LibraryDiagnosticJournal.shared.recordContinuing(.presentation(
                continuing: plan.continuing, upcoming: plan.upcoming
            ), refresh: refresh)
        }
        lastHistoryPlan = plan
    }

    private struct HistoryRowPlan: Equatable {
        let refresh: UUID?
        let counts: LibraryDiagnosticJournal.ReleaseCounts?
        var continuing = LibraryDiagnosticJournal.RowState.absent
        var upcoming = LibraryDiagnosticJournal.RowState.absent

        static func state(_ row: HomePresentationRow) -> LibraryDiagnosticJournal.RowState {
            if row.showsHomeMedia { return .populated }
            switch row.source {
            case .releases: return .loading
            case .home(let home):
                if home.failure != nil { return .failed }
                return home.loadingPlaceholderCount > 0 ? .loading : .empty
            case .library(let library):
                if library.failure != nil { return .failed }
                if case .failed = library.issue?.reason { return .failed }
                return library.isLoading ? .loading : .empty
            case .liveTV: return .absent
            }
        }
    }

    private var undroppedReleases: [UpcomingRelease] { excludingDroppedShows(releases) }

    public func excludingDroppedShows(_ releases: [UpcomingRelease]) -> [UpcomingRelease] {
        guard let droppedShows, droppedShows.hasDroppedShows else { return releases }
        return releases.filter { !droppedShows.isDropped($0.item) }
    }

    package func deferHomeUpdates(until deadline: ContinuousClock.Instant) {
        resumeHomeUpdatesAt = deadline
    }

    private func updateHomeRow() {
        guard !isRetired, homeUpdate == nil else { return }
        if let deadline = resumeHomeUpdatesAt, deadline > .now {
            homeUpdate = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) }
                catch { return }
                guard !Task.isCancelled, let self else { return }
                self.homeUpdate = nil
                self.updateHomeRow()
            }
            return
        }
        if homeRowReleases != releases { homeRowReleases = releases }
        if homeRowFallback != fallback { homeRowFallback = fallback }
    }

    public func hide(_ release: UpcomingRelease) {
        guard !isRetired else { return }
        lastHiddenKeys = release.titleKeys.subtracting(hiddenTitles)
        hiddenTitles.formUnion(lastHiddenKeys)
        saveHiddenTitles()
    }

    public func undoHide() {
        guard !lastHiddenKeys.isEmpty else { return }
        hiddenTitles.subtract(lastHiddenKeys)
        lastHiddenKeys = []
        saveHiddenTitles()
    }

    public func restoreHiddenTitles() {
        hiddenTitles = []
        lastHiddenKeys = []
        saveHiddenTitles()
    }

    private func saveHiddenTitles() {
        guard let hiddenKey else { return }
        defaults.set(hiddenTitles.sorted(), forKey: hiddenKey)
    }

    public func hiddenTitles(for namespace: String?) -> Set<String> {
        let key = SettingsKey.scoped("upcoming.hiddenTitles", namespace: namespace)
        return hiddenKey == key ? hiddenTitles : Set(defaults.stringArray(forKey: key) ?? [])
    }

    public func refreshIfStale(now: Date = Date()) {
        guard !isRetired, task == nil, needsRefresh(now: now) else { return }
        refreshRevision += 1
    }

    private func needsRefresh(now: Date = Date()) -> Bool {
        guard let refreshedAt else { return true }
        let freshness: TimeInterval = failedSourceCount == 0 ? 6 * 60 * 60 : 60
        return !Calendar.current.isDate(refreshedAt, inSameDayAs: now)
            || now.timeIntervalSince(refreshedAt) >= freshness
    }

    private func cancelRefresh() {
        generation = UUID()
        task?.cancel()
        task = nil
        homeUpdate?.cancel()
        homeUpdate = nil
        resumeHomeUpdatesAt = nil
    }

    /// SwiftUI can retire this model while building the replacement Home, so stop work without
    /// publishing empty rows to the outgoing view.
    package func retire() {
        isRetired = true
        cancelRefresh()
    }

    package func historyDidChange(sameViewer: Bool) {
        if sameViewer {
            cancelRefresh()
            isLoading = true
        } else {
            invalidate()
        }
        refreshRevision += 1
    }

    public func invalidate() {
        cancelRefresh()
        lastHistoryPlan = nil
        fallback = .loading
        confirmedReleases = nil
        scopeKey = nil
        releases = []
        refreshedAt = nil
        isLoading = false
        failedSourceCount = 0
        filters = UpcomingFilters()
        hiddenTitles = []
        lastHiddenKeys = []
        hiddenKey = nil
        layoutKey = nil
        layout = .timeline
    }

    public func refresh(
        scope: String, namespace: String?, force: Bool = false,
        cacheScope: String? = nil,
        rehydrate: @escaping @MainActor ([MediaItem]) -> [MediaItem] = { $0 },
        isCurrent: @escaping @MainActor () -> Bool,
        load: @escaping @Sendable () async throws -> UpcomingFeedSnapshot
    ) async {
        await refresh(
            scope: scope, namespace: namespace, force: force, cacheScope: cacheScope,
            rehydrate: rehydrate, isCurrent: isCurrent
        ) { _ in
            try await load()
        }
    }

    public func refresh(
        scope: String, namespace: String?, force: Bool = false,
        cacheScope: String? = nil,
        rehydrate: @escaping @MainActor ([MediaItem]) -> [MediaItem] = { $0 },
        isCurrent: @escaping @MainActor () -> Bool,
        load:
            @escaping @Sendable (
                @escaping @MainActor @Sendable ([UpcomingRelease]) -> Void
            ) async throws -> UpcomingFeedSnapshot
    ) async {
        guard !isRetired, !Task.isCancelled else { return }
        let changedScope = scopeKey != scope
        if scopeKey != scope {
            invalidate()
            scopeKey = scope
            let key = SettingsKey.scoped("upcoming.hiddenTitles", namespace: namespace)
            hiddenTitles = hiddenTitles(for: namespace)
            hiddenKey = key
            let preference = SettingsKey.scoped("upcoming.layout", namespace: namespace)
            let saved = defaults.string(forKey: preference)
                ?? defaults.string(forKey: SettingsKey.scoped("upcoming.prototypeLayout", namespace: namespace))
            layout = saved.flatMap(Layout.init(rawValue:)) ?? .timeline
            layoutKey = preference
        }
        guard isCurrent() else {
            invalidate()
            return
        }
        if let task {
            await task.value
            guard !Task.isCancelled, scopeKey == scope, isCurrent() else { return }
            if refreshedAt == nil {
                await refresh(
                    scope: scope, namespace: namespace, force: force, cacheScope: cacheScope,
                    rehydrate: rehydrate, isCurrent: isCurrent, load: load
                )
            }
            return
        }
        let refresh = trackerHistory?.enabled == true ? trackerHistory?.diagnosticRefresh : nil
        if !force, !needsRefresh() {
            if let refresh {
                LibraryDiagnosticJournal.shared.recordUpcoming(.published(
                    releases: releases.count, hidden: hiddenTitles.count, stale: false, cached: true
                ), refresh: refresh)
            }
            return
        }
        isLoading = true
        if fallback == .hidden { fallback = .loading }
        confirmedReleases = nil
        let generation = generation
        let revision = refreshRevision
        let work = Task { [weak self] in
            let start = ContinuousClock.now
            var settled = false
            defer {
                if !settled {
                    LibraryDiagnosticJournal.shared.recordUpcoming(
                        self?.generation != generation || self?.refreshRevision != revision ? .superseded : .cancelled,
                        refresh: refresh, since: start
                    )
                }
                if let self, self.generation == generation {
                    if self.refreshRevision == revision, self.fallback == .loading {
                        self.fallback = .hidden
                    }
                    self.isLoading = false
                    self.task = nil
                }
            }
            do {
                if changedScope, let self, let cacheScope, let cache = self.cache,
                   let cached = await cache.load(scope: cacheScope, namespace: namespace) {
                    try Task.checkCancellation()
                    guard self.generation == generation, isCurrent() else { return }
                    let items = rehydrate(cached.releases.map(\.item))
                    if items.count == cached.releases.count {
                        self.releases = zip(cached.releases, items).map { release, item in
                            var release = release
                            release.item = item
                            return release
                        }
                        self.failedSourceCount = cached.failedSourceCount
                        if self.refreshRevision == revision, revision == 0, !force {
                            self.refreshedAt = cached.savedAt
                            if !self.needsRefresh() {
                                LibraryDiagnosticJournal.shared.recordUpcoming(.published(
                                    releases: self.releases.count, hidden: self.hiddenTitles.count, stale: false, cached: true
                                ), refresh: refresh, since: start)
                                settled = true
                                self.fallback = cached.failedSourceCount == 0 ? .empty : .failed
                                return
                            }
                        }
                    } else {
                        PlozzLog.networking.error("Upcoming cached artwork could not be restored; refreshing releases")
                    }
                }
                let snapshot = try await LibraryDiagnosticJournal.$refreshID.withValue(refresh) {
                    try await load { [weak self] releases in
                        guard let self, self.generation == generation, isCurrent() else { return }
                        self.releases = UpcomingReleaseBuilder.merging(releases + self.releases)
                    }
                }
                try Task.checkCancellation()
                guard let self, self.generation == generation, isCurrent() else { return }
                var refreshed = snapshot.releases
                if !snapshot.failedEpisodeStateTitles.isEmpty {
                    let prior = Dictionary(self.releases.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    for index in refreshed.indices where snapshot.failedEpisodeStateTitles.contains(refreshed[index].titleKey) {
                        if let previous = prior[refreshed[index].id] {
                            refreshed[index].retainHomeExclusions(from: previous)
                        }
                    }
                }
                for previous in self.releases {
                    guard snapshot.deniedAccountIDs.isEmpty ||
                        snapshot.deniedAccountIDs.isDisjoint(with: previous.item.allSourceAccountIDs) else { continue }
                    var retainedInterests = Set<UpcomingInterest>()
                    if previous.item.sourceAccountID.map(snapshot.failedAccountIDs.contains) == true,
                       previous.interests.contains(.watching) {
                        retainedInterests.insert(.watching)
                    }
                    if snapshot.requestsFailed, previous.interests.contains(.requested) {
                        retainedInterests.insert(.requested)
                    }
                    retainedInterests.formUnion(snapshot.failedTitleInterests[previous.titleKey] ?? [])
                    guard !retainedInterests.isEmpty else { continue }
                    if let index = refreshed.firstIndex(where: {
                            $0.id == previous.id
                                || ($0.kind == previous.kind && $0.date == previous.date
                                    && MediaItemMerger.merge([$0.item, previous.item]).count == 1)
                        }) {
                        if retainedInterests.contains(.watching), !refreshed[index].interests.contains(.watching) {
                            refreshed[index].item = previous.item
                        }
                        if retainedInterests.contains(.watching) {
                            refreshed[index].retainHomeExclusions(from: previous)
                        }
                        refreshed[index].interests.formUnion(retainedInterests)
                    } else {
                        var retained = previous
                        retained.interests = retainedInterests
                        refreshed.append(retained)
                    }
                }
                self.releases = UpcomingReleaseBuilder.merging(refreshed)
                if self.refreshRevision == revision {
                    self.fallback = snapshot.failedSourceCount == 0 ? .empty : .failed
                    self.confirmedReleases = snapshot.failedSourceCount == 0 ? self.releases :
                        snapshot.releases.filter { !snapshot.failedEpisodeStateTitles.contains($0.titleKey) }
                }
                self.failedSourceCount = snapshot.failedSourceCount
                LibraryDiagnosticJournal.shared.recordUpcoming(.published(
                    releases: self.releases.count, hidden: self.hiddenTitles.count,
                    stale: self.refreshRevision != revision, cached: false
                ), refresh: refresh, since: start)
                settled = true
                self.refreshedAt = self.refreshRevision == revision ? Date() : nil
                if self.refreshRevision == revision, let cacheScope, let cache = self.cache {
                    await cache.save(
                        releases: self.releases, failedSourceCount: self.failedSourceCount,
                        scope: cacheScope, namespace: namespace, savedAt: Date()
                    )
                }
            } catch is CancellationError {
                return
            } catch {
                LibraryDiagnosticJournal.shared.recordUpcoming(.interrupted(reason: .init(error)), refresh: refresh, since: start)
                settled = true
                guard let self, self.generation == generation, isCurrent() else { return }
                PlozzLog.networking.error("Upcoming releases could not be refreshed")
                self.failedSourceCount = max(1, self.failedSourceCount)
                if self.refreshRevision == revision { self.fallback = .failed }
                self.refreshedAt = self.refreshRevision == revision ? Date() : nil
            }
        }
        task = work
        await work.value
    }
}
