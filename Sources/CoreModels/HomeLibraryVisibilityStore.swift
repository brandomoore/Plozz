import Foundation
import Observation

/// Persists `HomeLibraryVisibility` across launches.
public protocol HomeLibraryVisibilityStoring: Sendable {
    func load() -> HomeLibraryVisibility
    func save(_ visibility: HomeLibraryVisibility)
    func loadServerDefaults() -> CachedHomeRowDefaults?
    func saveServerDefaults(_ snapshot: CachedHomeRowDefaults)
}

public extension HomeLibraryVisibilityStoring {
    func loadServerDefaults() -> CachedHomeRowDefaults? { nil }
    func saveServerDefaults(_ snapshot: CachedHomeRowDefaults) {}
}

public final class HomeLibraryVisibilityStore: HomeLibraryVisibilityStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    /// - Parameter namespace: per-profile scope. `nil` (the default/primary
    ///   profile) uses the legacy un-suffixed key so upgrading installs keep
    ///   their Home customization; other profiles pass their `Profile.id` so each
    ///   profile gets its own independent set of hidden libraries.
    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped("com.plozz.homeLibraryVisibility", namespace: namespace)
    }

    public func load() -> HomeLibraryVisibility {
        guard let data = defaults.data(forKey: key),
              let visibility = try? JSONDecoder().decode(HomeLibraryVisibility.self, from: data) else {
            return .default
        }
        return visibility
    }

    public func save(_ visibility: HomeLibraryVisibility) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if let data = try? encoder.encode(visibility) {
            defaults.set(data, forKey: key)
        }
    }

    public func loadServerDefaults() -> CachedHomeRowDefaults? {
        guard let data = defaults.data(forKey: key + ".serverDefaults") else { return nil }
        return try? JSONDecoder().decode(CachedHomeRowDefaults.self, from: data)
    }

    public func saveServerDefaults(_ snapshot: CachedHomeRowDefaults) {
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: key + ".serverDefaults")
        }
    }
}

/// Observable wrapper so the Settings checklist can two-way bind the per-library
/// toggles (enabled + show-on-home) and the merge switch, and have each choice
/// persisted immediately + broadcast to Home / Search / Music.
@MainActor
@Observable
public final class HomeLibraryVisibilityModel {
    public let sectionDiagnostics = HomeSectionDiagnosticsModel()
    public private(set) var visibility: HomeLibraryVisibility
    public private(set) var serverMatchFailures: [String: AppError] = [:]
    public private(set) var rowDefaultsRevision = UUID()

    public var rowPreset: HomeRowCustomization.Defaults {
        switch visibility.rowCustomization?.defaults {
        case .matchServer: .matchServer
        case .combined: .combined
        default: .custom
        }
    }

    private let store: HomeLibraryVisibilityStoring
    @ObservationIgnored private var cachedServerDefaults: CachedHomeRowDefaults?
    @ObservationIgnored private var lastServerCheck: Date?
    @ObservationIgnored private var lastServerCheckScope: [String] = []
    @ObservationIgnored private var serverRequestScope: [String] = []
    @ObservationIgnored private var serverRequestID = UUID()
    @ObservationIgnored private var serverRequest: Task<[String: Result<ServerHomeLayout?, AppError>], Never>?

    public init(store: HomeLibraryVisibilityStoring = HomeLibraryVisibilityStore()) {
        self.store = store
        self.visibility = store.load()
        self.cachedServerDefaults = store.loadServerDefaults()
    }

    package func prepareRowDay(now: Date = .now) {
        var updated = visibility
        updated.prepareRowDay(HomeRowDay(now))
        if updated != visibility { visibility = updated }
    }

    private static func serverScope(_ sources: [ResolvedAccount]) -> [String] {
        ["server-home-v2"] + sources.flatMap {
            [$0.account.id, $0.account.server.provider.rawValue,
             $0.account.server.identityKey, $0.provider.session.userID,
             $0.plexHomeUserID.map { "home:\($0)" } ?? "owner"]
        }
    }

    /// Restore only the layout for this viewer. This is not a freshness check.
    package func restoreServerDefaults(accounts: [ResolvedAccount]) {
        guard rowPreset == .matchServer else { return }
        let scope = Self.serverScope(accounts.sorted { $0.account.id < $1.account.id })
        let resolved = cachedServerDefaults?.scope == scope ? cachedServerDefaults?.defaults : nil
        if visibility.rowCustomization?.resolvedDefaults != resolved {
            visibility.rowCustomization?.resolvedDefaults = resolved
        }
    }

    /// Called only by a real Home refresh or the open arranger, never a timer.
    ///
    /// When `refreshCachedInBackground` is `true` and a persisted server layout
    /// already matches the active scope, the cached layout is applied immediately
    /// and the network refresh runs in the background so `HomeAggregator` starts
    /// without serially waiting on a cold `loadServerLayouts` round-trip. That
    /// refresh does not stage `homeLoad`'s inventory: Home has already moved on.
    public func prepareServerDefaults(
        accounts: [ResolvedAccount],
        now: Date = Date(),
        homeLoad: HomeLoadLibraryInventory? = nil,
        isCurrent: @escaping @MainActor () -> Bool = { true },
        refreshCachedInBackground: Bool = false,
        onBackgroundUpdate: (@MainActor () -> Void)? = nil
    ) async {
        guard !Task.isCancelled, isCurrent() else { return }
        // Settings discovery must not roll over a Home already being browsed.
        if homeLoad != nil { prepareRowDay(now: now) }
        guard rowPreset == .matchServer else { return }
        let sources = accounts.sorted { $0.account.id < $1.account.id }
        let scope = Self.serverScope(sources)
        // Effective revisions fence live work, but are not persisted: Plex Home
        // overrides get new revisions after a relaunch for the same viewer.
        let requestScope = scope + sources.map { $0.credentialRevision.rawValue.uuidString }
        if scope == cachedServerDefaults?.scope,
           requestScope == lastServerCheckScope,
           let lastServerCheck, now.timeIntervalSince(lastServerCheck) < 120 {
            serverRequest?.cancel()
            serverRequest = nil
            serverRequestID = UUID()
            serverMatchFailures = [:]
            visibility.rowCustomization?.resolvedDefaults = cachedServerDefaults?.defaults
            return
        }
        var seen = Set<[String]>()
        let representatives = sources.filter {
            seen.insert([
                $0.account.server.provider.rawValue, $0.account.server.identityKey,
                $0.provider.session.userID, $0.plexHomeUserID.map { "home:\($0)" } ?? "owner"
            ]).inserted
        }
        guard !representatives.isEmpty else {
            serverRequestID = UUID()
            acceptServerDefaults(
                .init(mode: .providerFallback), scope: scope, requestScope: requestScope, now: now
            )
            return
        }
        let cachedMatch = cachedServerDefaults?.scope == scope ? cachedServerDefaults?.defaults : nil
        visibility.rowCustomization?.resolvedDefaults = cachedMatch
        let refreshesInBackground = refreshCachedInBackground && cachedMatch != nil
        let homeLoad = refreshesInBackground ? nil : homeLoad
        let request: Task<[String: Result<ServerHomeLayout?, AppError>], Never>
        let inventoryOwner: HomeLoadLibraryInventory?
        if serverRequestScope == requestScope, let pending = serverRequest {
            request = pending
            // Only the Home load that started the read can accept its staged inventory.
            inventoryOwner = nil
        } else {
            serverRequest?.cancel()
            serverRequestID = UUID()
            if serverRequestScope != requestScope { serverMatchFailures = [:] }
            serverRequestScope = requestScope
            inventoryOwner = homeLoad
            request = Task { await Self.loadServerLayouts(representatives, homeLoad: homeLoad) }
            serverRequest = request
        }
        let requestID = serverRequestID
        let finish = { @MainActor [weak self] (results: [String: Result<ServerHomeLayout?, AppError>]) -> Bool in
            guard isCurrent() else { return false }
            return self?.finishServerDefaultsRequest(
                results: results,
                representatives: representatives,
                scope: scope,
                requestScope: requestScope,
                requestID: requestID,
                now: now,
                previousResolved: cachedMatch,
                inventoryOwner: inventoryOwner
            ) ?? false
        }
        guard refreshesInBackground else {
            let results = await request.value
            guard !Task.isCancelled else { return }
            _ = finish(results)
            return
        }
        Task(priority: .utility) { @MainActor in
            let results = await request.value
            guard !Task.isCancelled, finish(results) else { return }
            onBackgroundUpdate?()
        }
    }

    /// Applies a finished server layout request; returns whether the resolved
    /// defaults changed from `previousResolved`.
    private func finishServerDefaultsRequest(
        results: [String: Result<ServerHomeLayout?, AppError>],
        representatives: [ResolvedAccount],
        scope: [String],
        requestScope: [String],
        requestID: UUID,
        now: Date,
        previousResolved: HomeResolvedRowDefaults?,
        inventoryOwner: HomeLoadLibraryInventory?
    ) -> Bool {
        guard serverRequestID == requestID,
              visibility.rowCustomization?.defaults == .matchServer else { return false }
        serverRequest = nil
        let previous = cachedServerDefaults?.scope == scope ? cachedServerDefaults?.defaults : nil
        var resolved = HomeResolvedRowDefaults(mode: representatives.count > 1 ? .combined : .server)
        var failures: [String: AppError] = [:]
        for source in representatives {
            switch results[source.account.id] ?? .failure(.cancelled) {
            case let .success(layout?):
                resolved.serverRows += layout.sections.map {
                    HomeServerRowDefinition(
                        accountID: source.account.id, serverName: source.account.server.name,
                        providerKind: source.account.server.provider, section: $0
                    )
                }
                resolved.omitsMusic = resolved.omitsMusic || layout.omitsMusic
                resolved.omitsReading = resolved.omitsReading || layout.omitsReading
                if representatives.count == 1 { resolved.source = layout.source }
            case .success(nil):
                resolved.fallbackAccountIDs.insert(source.account.id)
            case let .failure(error):
                guard error != .cancelled else { return false }
                failures[source.account.id] = error
                let retained = previous?.serverRows.filter { $0.accountID == source.account.id } ?? []
                resolved.serverRows += retained
                if previous == nil || previous?.fallbackAccountIDs.contains(source.account.id) == true {
                    resolved.fallbackAccountIDs.insert(source.account.id)
                }
                resolved.omitsMusic = resolved.omitsMusic || previous?.omitsMusic == true
                resolved.omitsReading = resolved.omitsReading || previous?.omitsReading == true
            }
        }
        if representatives.count == 1, !failures.isEmpty {
            serverMatchFailures = failures
            return false
        }
        if resolved.mode == .combined {
            let shared = HomeRowChoice.shared.map(\.id)
            let native = resolved.serverRows.map(\.id).filter { !shared.contains($0) }
            resolved.order = shared.filter { $0 != .libraries && $0 != .liveTV }
                + native + [.libraries, .liveTV]
        } else if !resolved.fallbackAccountIDs.isEmpty {
            resolved.mode = .providerFallback
        } else {
            resolved.order = resolved.serverRows.map(\.id)
        }
        var ordered = Set<HomeRowID>()
        resolved.order = resolved.order.filter { ordered.insert($0).inserted }
        acceptServerDefaults(resolved, scope: scope, requestScope: requestScope, now: now)
        inventoryOwner?.accept()
        serverMatchFailures = failures
        if !failures.isEmpty { lastServerCheck = nil }
        return resolved != previousResolved
    }

    private nonisolated static func loadServerLayouts(
        _ sources: [ResolvedAccount], homeLoad: HomeLoadLibraryInventory?
    ) async -> [String: Result<ServerHomeLayout?, AppError>] {
        await withTaskGroup(of: (String, Result<ServerHomeLayout?, AppError>).self) { group in
            var next = 0
            func enqueue() {
                guard next < sources.count, !Task.isCancelled else { return }
                let source = sources[next]
                next += 1
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        if let homeLoad, let provider = source.provider as? any HomeLayoutInventoryProviding {
                            let read = try await provider.serverHomeLayoutWithInventory(for: source)
                            if let inventory = read.inventory {
                                await homeLoad.stage(inventory, from: source, providerID: provider.homeInventoryProviderID)
                            }
                            return (source.account.id, .success(read.layout))
                        }
                        return (source.account.id, .success(try await source.provider.serverHomeLayout()))
                    } catch is CancellationError {
                        return (source.account.id, .failure(.cancelled))
                    } catch {
                        return (source.account.id, .failure((error as? AppError) ?? .invalidResponse))
                    }
                }
            }
            for _ in 0..<min(3, sources.count) { enqueue() }
            var results: [String: Result<ServerHomeLayout?, AppError>] = [:]
            while let (id, result) = await group.next() {
                results[id] = result
                enqueue()
            }
            return results
        }
    }

    private func acceptServerDefaults(
        _ defaults: HomeResolvedRowDefaults, scope: [String], requestScope: [String], now: Date
    ) {
        serverRequest?.cancel()
        serverRequest = nil
        serverMatchFailures = [:]
        lastServerCheck = now
        lastServerCheckScope = requestScope
        let snapshot = CachedHomeRowDefaults(scope: scope, defaults: defaults)
        if cachedServerDefaults != snapshot { store.saveServerDefaults(snapshot) }
        cachedServerDefaults = snapshot
        visibility.rowCustomization?.resolvedDefaults = defaults
    }

    public func applyRows(
        _ sections: OrderedVisibilityList.Sections<HomeRowID>, choices: [HomeRowChoice]
    ) {
        visibility.applyRows(sections, choices: choices)
        store.save(visibility)
    }

    public func setHomeRowName(_ name: String, for id: HomeRowID) {
        var updated = visibility
        updated.setHomeRowName(name, for: id)
        guard updated != visibility else { return }
        visibility = updated
        store.save(visibility)
    }

    public func setShufflesRowsDaily(_ enabled: Bool) {
        guard visibility.shufflesRowsDaily != enabled else { return }
        visibility.shufflesRowsDaily = enabled
        store.save(visibility)
    }

    public func setRowPinned(_ id: HomeRowID, pinned: Bool) {
        guard visibility.isRowPinned(id) != pinned else { return }
        visibility.setRowPinned(id, pinned: pinned)
        store.save(visibility)
    }

    public func setHomeRowAppearance(_ appearance: HomeRowAppearance, for id: HomeRowID) {
        var updated = visibility
        updated.setHomeRowAppearance(appearance, for: id)
        guard updated != visibility else { return }
        visibility = updated
        store.save(visibility)
    }

    public func setUpcomingCategories(_ categories: Set<UpcomingHomeCategory>, for id: HomeRowID) {
        var updated = visibility
        updated.setUpcomingCategories(categories, for: id)
        guard updated != visibility else { return }
        visibility = updated
        store.save(visibility)
    }

    @discardableResult
    public func addUpcomingRow(name: String, categories: Set<UpcomingHomeCategory>,
                               appearance: HomeRowAppearance = .init(), catalog: HomeSectionCatalog) throws -> HomeRowID {
        let id = HomeRowID.upcomingCopy(UUID())
        var updated = visibility
        updated.setUpcomingCategories(categories, for: id)
        updated.setHomeRowName(name, for: id)
        updated.setHomeRowAppearance(appearance, for: id)
        visibility = try catalog.settingVisible(true, id: id, in: updated)
        store.save(visibility)
        return id
    }

    public func setEmptyHomeRowDismissed(_ dismissed: Bool, id: HomeRowID) {
        guard visibility.dismissedEmptyHomeRows.contains(id) != dismissed else { return }
        if dismissed {
            visibility.dismissedEmptyHomeRows.insert(id)
        } else {
            visibility.dismissedEmptyHomeRows.remove(id)
        }
        store.save(visibility)
    }

    public func setHomeSectionVisible(
        _ visible: Bool, id: HomeRowID, catalog: HomeSectionCatalog
    ) throws {
        let updated = try catalog.settingVisible(visible, id: id, in: visibility)
        guard updated != visibility else { return }
        visibility = updated
        store.save(visibility)
    }

    public func reorderHomeSections(_ order: [HomeRowID], catalog: HomeSectionCatalog) throws {
        let updated = try catalog.reordering(order, in: visibility)
        guard updated != visibility else { return }
        visibility = updated
        store.save(visibility)
    }

    public func saveCollectionSection(_ section: CollectionSection, catalog: HomeSectionCatalog) throws {
        guard !section.id.isEmpty, !section.sources.isEmpty, section.sources.allSatisfy(\.isValid),
              !section.title.isEmpty else { throw AppError.invalidResponse }
        var updated = visibility
        if let index = updated.collectionSections.firstIndex(where: { $0.id == section.id }) {
            updated.collectionSections[index] = section
        } else {
            updated.collectionSections.append(section)
        }
        let choices = catalog.availableChoices(in: updated)
        guard choices.contains(where: { $0.id == section.rowID }) else { throw AppError.notFound }
        var sections = catalog.sections(in: updated)
        sections.disabled.removeAll { $0 == section.rowID }
        if !sections.enabled.contains(section.rowID) {
            let index = sections.enabled.firstIndex(of: .libraries) ?? sections.enabled.endIndex
            sections.enabled.insert(section.rowID, at: index)
        }
        updated.applyRows(sections, choices: choices)
        visibility = updated
        store.save(visibility)
    }

    public func useRowDefaults(_ defaults: HomeRowCustomization.Defaults) {
        serverRequest?.cancel()
        serverRequest = nil
        serverRequestID = UUID()
        visibility.rowCustomization = HomeRowCustomization(defaults: defaults)
        rowDefaultsRevision = UUID()
        serverMatchFailures = [:]
        store.save(visibility)
    }

    // MARK: - Merge

    /// Whether Home merges every library into unified cross-server rows.
    public var mergeLibrariesOnHome: Bool {
        visibility.mergeLibrariesOnHome
    }

    /// Sets the all-or-nothing "merge libraries on Home" switch and persists.
    public func setMergeLibrariesOnHome(_ merge: Bool) {
        guard visibility.mergeLibrariesOnHome != merge else { return }
        visibility.mergeLibrariesOnHome = merge
        store.save(visibility)
    }

    // MARK: - Global Home rows

    /// Whether a global Home row (Continue Watching / Watchlist / Recently Added)
    /// is shown (default on).
    public func isGlobalRowEnabled(_ row: HomeGlobalRow) -> Bool {
        visibility.isGlobalRowEnabled(row)
    }

    /// Shows/hides a global Home row and persists.
    public func setGlobalRowEnabled(_ enabled: Bool, for row: HomeGlobalRow) {
        visibility.setGlobalRowEnabled(enabled, for: row)
        store.save(visibility)
    }

    /// Whether Continue Watching identifies cards by show artwork + logo (default
    /// on) rather than by the episode thumbnail.
    public var continueWatchingShowsSeriesArtwork: Bool {
        visibility.continueWatchingShowsSeriesArtwork
    }

    public var continueWatchingUsesSeriesArtwork: Bool {
        visibility.continueWatchingUsesSeriesArtwork
    }

    public var continueWatchingLayout: ContinueWatchingCardLayout {
        visibility.continueWatchingLayout
    }

    public var continueWatchingPlaybackDetails: ContinueWatchingPlaybackDetails {
        visibility.continueWatchingPlaybackDetails
    }

    public var continueWatchingAction: ContinueWatchingAction {
        visibility.continueWatchingAction
    }

    public func setContinueWatchingAction(_ action: ContinueWatchingAction) {
        guard visibility.continueWatchingAction != action else { return }
        visibility.continueWatchingAction = action
        store.save(visibility)
    }

    public func setContinueWatchingPlaybackDetails(_ details: ContinueWatchingPlaybackDetails) {
        guard visibility.continueWatchingPlaybackDetails != details else { return }
        visibility.continueWatchingPlaybackDetails = details
        store.save(visibility)
    }

    public func setContinueWatchingLayout(_ layout: ContinueWatchingCardLayout) {
        guard visibility.continueWatchingLayout != layout else { return }
        visibility.continueWatchingLayout = layout
        store.save(visibility)
    }

    /// Sets the Continue Watching artwork treatment and persists.
    public func setContinueWatchingShowsSeriesArtwork(_ showsSeriesArtwork: Bool) {
        guard visibility.continueWatchingShowsSeriesArtwork != showsSeriesArtwork else { return }
        visibility.continueWatchingShowsSeriesArtwork = showsSeriesArtwork
        store.save(visibility)
    }

    public func setMergeNextUpIntoContinueWatching(_ merge: Bool) {
        guard visibility.mergeNextUpIntoContinueWatching != merge else { return }
        visibility.mergeNextUpIntoContinueWatching = merge
        store.save(visibility)
    }

    public func setHideWatchedRecentlyAdded(_ hide: Bool) {
        guard visibility.hideWatchedRecentlyAdded != hide else { return }
        visibility.hideWatchedRecentlyAdded = hide
        store.save(visibility)
    }

    // MARK: - Per-library Home rows (unmerged, opt-in)

    /// Whether a per-library row is opted in to Home (default off).
    public func isLibraryRowEnabled(_ libraryKey: String, kind: LibraryHomeRowKind) -> Bool {
        visibility.isLibraryRowEnabled(libraryKey, kind: kind)
    }

    /// Opts a per-library row in/out of Home and persists.
    public func setLibraryRowEnabled(_ enabled: Bool, libraryKey: String, kind: LibraryHomeRowKind) {
        visibility.setLibraryRowEnabled(enabled, libraryKey: libraryKey, kind: kind)
        store.save(visibility)
    }

    /// Seeds all provided per-library rows **on** the first time the user
    /// unmerges, then persists. Called when the merge switch is turned **off** so
    /// the unmerged Home starts populated rather than empty (see
    /// ``HomeLibraryVisibility/seedLibraryRowsIfNeeded(_:)``). A no-op once the
    /// one-time seeding has run, so it never re-seeds over the user's row choices.
    public func seedLibraryRowsIfNeeded(_ rows: [(libraryKey: String, kind: LibraryHomeRowKind)]) {
        if visibility.seedLibraryRowsIfNeeded(rows) {
            store.save(visibility)
        }
    }

    // MARK: - Per-library predicates

    /// Whether the library is on (not disabled).
    public func isEnabled(_ key: String) -> Bool {
        visibility.isEnabled(key)
    }

    /// Whether the library appears on Home (now just ``isEnabled(_:)`` — the
    /// separate Home-only opt-out was retired).
    public func isVisibleOnHome(_ key: String) -> Bool {
        visibility.isVisibleOnHome(key)
    }

    public func isVisibleOnHome(_ key: String, library: MediaLibrary) -> Bool {
        visibility.isVisibleOnHome(key, library: library)
    }

    public func isVisibleOnHome(_ library: AggregatedLibrary) -> Bool {
        visibility.isVisibleOnHome(library)
    }

    /// Compatibility alias for ``isVisibleOnHome(_:)``.
    public func isVisible(_ key: String) -> Bool {
        visibility.isVisible(key)
    }

    // MARK: - Per-library mutation

    @discardableResult
    public func setIncluded(_ included: Bool, library: AggregatedLibrary, choices: [AggregatedLibrary]) -> Bool {
        guard choices.contains(library), isVisibleOnHome(library) != included else { return false }
        setEnabled(included, for: library.key)
        return true
    }

    /// Turns a library on/off and persists immediately.
    public func setEnabled(_ enabled: Bool, for key: String) {
        visibility.setEnabled(enabled, for: key)
        store.save(visibility)
    }
}
