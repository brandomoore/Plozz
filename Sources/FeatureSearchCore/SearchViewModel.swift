import Foundation
import Observation
import CoreModels
import CoreNetworking

/// Drives the Search screen: holds the live query, debounces input, runs the
/// provider search, and guards against stale (out-of-order) responses.
///
/// The owning view binds `query` to a `.searchable` field and re-runs `search()`
/// via `.task(id: query)`, so SwiftUI cancels the previous in-flight task each
/// time the query changes. The debounce + cancellation checks here turn that
/// into a single trailing-edge request per pause in typing.
@MainActor
@Observable
public final class SearchViewModel {
    public var query: String = ""
    private var titleState: LoadState<[SearchSection]> = .idle
    private var loadedLibraryKeys = Set<String>()
    private var loadedMusicLibraries: [String: [String]] = [:]
    private let visibleMusicLibraries: @MainActor () -> [String: [String]]
    public var musicLibraries: [String: [String]] { visibleMusicLibraries() }
    private let trackerWatchHistory: TrackerWatchHistory?
    private var loadedHistoryRevision: UInt64?
    public var watchHistoryRevision: UInt64? { trackerWatchHistory?.revision }
    public var state: LoadState<[SearchSection]> {
        if case .loaded = titleState {
            guard libraryIsCurrent(), loadedLibraryKeys == disabledLibraryKeys(), loadedHistoryRevision == watchHistoryRevision,
                  loadedMusicLibraries == musicLibraries,
                  let loadedQuery, SearchPolicy.isCurrent(requestedQuery: loadedQuery, liveQuery: query)
            else { return .loading }
        }
        return titleState
    }
    private var loadedQuery: String?
    private var generation = 0
    package private(set) var hasSourceFailures = false
    package private(set) var discoveryFailed = false

    private let accounts: [ResolvedAccount]
    private let limit: Int
    private let debounce: Duration
    private let diagnostics: PerformanceDiagnostics
    private let searchDiagnostics: SearchDiagnosticJournal
    /// Shared identity-index lookup folded into dedup so each result card carries
    /// its full cross-server source set even before the detail picker probes.
    private let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    private let titleIndex: IdentityIndexSnapshotStore?
    private let spellingCorrection: @MainActor (SearchTitleTypo) -> String?
    /// The profile's app-wide **disabled** library keys (`"accountID:libraryID"`),
    /// read fresh per search so a disabled library is kept out of results. Empty
    /// (the default) means every library is searchable — the zero-cost common path.
    /// Called only on the main actor (its `Set` result — `Sendable` — is what the
    /// per-account search tasks capture), so it needn't be `@Sendable` itself.
    private let disabledLibraryKeys: () -> Set<String>
    private let libraryIsCurrent: @MainActor () -> Bool
    private let searchesStudioCredits: Bool
    /// Optional Seerr (Overseerr/Jellyseerr) discovery search. When set, its hits
    /// are folded into a trailing "Not in Your Library" section — titles the user
    /// can request rather than play. Runs concurrently with the library search and
    /// is best effort. Failure omits discovery without authorizing another read.
    /// `nil` disables the discovery section entirely
    /// (the zero-cost path when Seerr isn't connected).
    private let seerSearch: (@Sendable (String) async throws -> MediaSearchPage)?
    /// Resolves season-level coverage only for a partial Seerr series that also
    /// matched a playable library result. The cue is shown only when at least one
    /// season is genuinely requestable, never from aggregate partial status alone.
    private let seerRequestAvailability: (@Sendable (MediaItem) async -> MediaRequestAvailability?)?
    /// Best-effort cue enrichment runs after the playable search results publish.
    /// A new query cancels it so stale availability can never mutate fresh results.
    private nonisolated(unsafe) var availabilityCueEnrichmentTask: Task<Void, Never>?

    public init(
        accounts: [ResolvedAccount],
        limit: Int = 40,
        debounceMilliseconds: Int = 350,
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
        titleIndex: IdentityIndexSnapshotStore? = nil,
        spellingCorrection: (@MainActor (SearchTitleTypo) -> String?)? = nil,
        disabledLibraryKeys: @escaping () -> Set<String> = { [] },
        musicLibraries: @escaping @MainActor () -> [String: [String]] = { [:] },
        libraryIsCurrent: @escaping @MainActor () -> Bool = { true },
        searchesStudioCredits: Bool = true,
        seerSearch: (@Sendable (String) async throws -> MediaSearchPage)? = nil,
        seerRequestAvailability: (@Sendable (MediaItem) async -> MediaRequestAvailability?)? = nil,
        diagnostics: PerformanceDiagnostics = .shared,
        searchDiagnostics: SearchDiagnosticJournal = .shared
    ) {
        self.accounts = accounts
        self.trackerWatchHistory = accounts.lazy.compactMap(\.provider.trackerWatchHistory).first
        self.limit = limit
        self.debounce = .milliseconds(debounceMilliseconds)
        self.identitySources = identitySources
        self.titleIndex = titleIndex
        self.spellingCorrection = spellingCorrection ?? SearchSpelling.correction
        self.disabledLibraryKeys = disabledLibraryKeys
        self.visibleMusicLibraries = musicLibraries
        self.libraryIsCurrent = libraryIsCurrent
        self.searchesStudioCredits = searchesStudioCredits
        self.seerSearch = seerSearch
        self.seerRequestAvailability = seerRequestAvailability
        self.diagnostics = diagnostics
        self.searchDiagnostics = searchDiagnostics
    }

    deinit {
        availabilityCueEnrichmentTask?.cancel()
    }

    /// Runs a debounced search for the current `query`. Safe to call on every
    /// keystroke via `.task(id: query)`: an empty query resets to idle, and a
    /// query that changes mid-flight discards the obsolete result.
    public func search() async {
        await search(knownTitles: [], onProgress: nil)
    }

    /// Progressive snapshots are opt-in. The observed state still publishes one
    /// combined ranking, so a late server cannot move focus on TV or mobile.
    package func search(knownTitles: [MediaItem], onProgress: (@MainActor ([SearchSection]) -> Void)?) async {
        availabilityCueEnrichmentTask?.cancel()
        availabilityCueEnrichmentTask = nil
        hasSourceFailures = false
        discoveryFailed = false
        generation += 1
        let currentGeneration = generation
        let searchQuery = LibrarySearchQuery(query)
        let keys = disabledLibraryKeys()
        let musicScope = musicLibraries
        let indexedTitles = titleIndex?.titleLookup() ?? (knownTitles.isEmpty ? nil : .init(visibleItems: knownTitles))
        let requested = searchQuery.text
        let historyRevision = watchHistoryRevision
        let isCurrent: @MainActor @Sendable () -> Bool = { [self] in
            !Task.isCancelled && generation == currentGeneration && libraryIsCurrent() && keys == disabledLibraryKeys()
                && watchHistoryRevision == historyRevision && musicScope == musicLibraries
                && SearchPolicy.isCurrent(requestedQuery: requested, liveQuery: query)
        }

        guard SearchPolicy.shouldSearch(requested) else {
            titleState = .idle
            return
        }

        let span = diagnostics.begin(.search, metrics: .init(accounts: accounts.count))
        let diagnosticSearch = searchDiagnostics.beginSearch()
        var outcome = PerformanceDiagnostics.Outcome.cancelled
        var metrics = PerformanceDiagnostics.Metrics()
        defer { span?.finish(Task.isCancelled ? .cancelled : outcome, metrics: metrics) }
        // Background refreshes must not remove the card owning an open menu or focus.
        switch titleState {
        case .loaded where loadedQuery == requested:
            break
        default:
            titleState = .loading
        }

        let discoverySearch = seerSearch
        let delay = debounce
        let scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: keys)
        // Keep the visible portrait's route on refresh; otherwise use account order, not response time.
        let visiblePersonAccount = loadedQuery == requested ? state.value?.first?.people.first(where: {
            $0.accountID != nil && searchQuery.matchesFullPersonName($0.person.name)
        })?.accountID : nil
        let serverInfo = accounts.sourceServerInfo()
        let visibleSources = scope.scopedIndex(identitySources)
        func ranked(_ results: [AccountResults], discovery: MediaSearchPage?, correcting: Bool)
            -> (sections: [SearchSection], library: [MediaItem], discovery: [MediaItem]) {
            let hits = LibraryHits.combining(results.compactMap(\.hits), query: searchQuery, keepingFirst: visiblePersonAccount)
            let admitted = Set(zip(accounts, results).compactMap { $1.canContribute ? $0.account.id : nil })
            var library = SearchDeduplicator.deduplicate(hits.items, identitySources: { item in
                visibleSources(item).filter { admitted.contains($0.accountID) }
            }, serverInfo: { serverInfo[$0] })
            var outside = discovery?.items ?? []
            if let trackerWatchHistory, trackerWatchHistory.enabled {
                library = library.map(trackerWatchHistory.project)
                outside = outside.map(trackerWatchHistory.project)
            }
            let candidates = discovery.map { SearchPerson.candidates(in: $0, accountID: nil) } ?? []
            let sections = SearchSection.rankedSections(
                library: library, discovery: outside, query: searchQuery, limit: limit,
                totalLimit: correcting ? SearchTitleTypo.resultLimit : nil,
                people: SearchPerson.matches(hits.people + candidates, query: searchQuery, limit: limit),
                music: hits.music, knownForIDs: discovery?.knownForIDs ?? []
            )
            return (sections, library, outside)
        }
        func publish(_ results: [AccountResults], correcting: Bool) {
            guard let onProgress, isCurrent() else { return }
            onProgress(ranked(results, discovery: nil, correcting: correcting).sections)
        }
        // Discovery runs alongside the library reads. A failed request cannot authorize a retry.
        async let discoveryItemsTask: MediaSearchPage? = { @MainActor in
            guard let discoverySearch else { return nil }
            do { try await Task.sleep(for: delay) } catch { return nil }
            guard isCurrent() else { return nil }
            return try? await discoverySearch(requested)
        }()
        var results = await aggregatedSearch(query: searchQuery, scope: scope, musicScope: musicScope, diagnosticSearch: diagnosticSearch,
                                             current: isCurrent, progress: { publish($0, correcting: false) })
        var discovery = await discoveryItemsTask
        guard isCurrent() else { return }
        let literal = results.compactMap(\.hits)
        let hasPerson = literal.contains { hits in hits.people.contains { searchQuery.matchesPerson($0.person.name) } }
            || discovery?.people.contains { searchQuery.matchesPerson($0.name) } == true
        let outside = discovery?.items ?? []
        if let indexedTitles, searchQuery.compactTitleTerm != nil, !hasPerson,
           !literal.contains(where: { $0.items.contains(where: searchQuery.matchesWholeDisplayTitle) }),
           !outside.contains(where: searchQuery.matchesWholeDisplayTitle) {
            if literal.contains(where: { !$0.items.isEmpty }) { publish(results, correcting: false) }
            results = await refine(results, query: searchQuery, scope: scope, diagnosticSearch: diagnosticSearch,
                                   current: isCurrent, progress: { publish($0, correcting: false) }) { owner in
                try await indexedTitles.spacedTitle(for: searchQuery, accountID: owner, scope: scope)
            }
            guard isCurrent() else { return }
        }

        // A successful literal result anywhere (including a provider's alias or
        // metadata match) wins outright. Never retry a failed or forbidden source.
        let typo = !results.contains(where: \.hasItems) && outside.isEmpty && !hasPerson
            ? SearchTitleTypo(searchQuery) : nil
        let canRetryDiscovery = discovery != nil
        if let typo, results.contains(where: \.canRefine) || canRetryDiscovery {
            let proposed = spellingCorrection(typo).flatMap { typo.accepts($0) ? $0 : nil }
            async let recoveredDiscovery: [MediaItem] = {
                guard canRetryDiscovery, let discoverySearch, let proposed, await isCurrent() else { return [] }
                // Only a dictionary spelling of the user's input can go to Seerr.
                // Never send a private library's title or identity to discovery.
                let hits = (try? await discoverySearch(proposed))?.items ?? []
                return typo.confirmed(hits, correction: proposed)
            }()
            if proposed != nil || indexedTitles != nil {
                results = await refine(results, query: searchQuery, scope: scope, typo: typo, diagnosticSearch: diagnosticSearch,
                                       current: isCurrent, progress: { publish($0, correcting: true) }) { owner in
                    guard let indexedTitles else { return proposed }
                    return try await indexedTitles.correction(typo, accountID: owner, scope: scope, otherwise: proposed)
                }
            }
            discovery = MediaSearchPage(items: await recoveredDiscovery)
            guard isCurrent() else { return }
        }
        let (sections, dedupedLibrary, discoveryItems) = ranked(results, discovery: discovery, correcting: typo != nil)
        hasSourceFailures = results.contains(where: \.failed)
        discoveryFailed = discoverySearch != nil && discovery == nil
        let libraryError = results.allSatisfy(\.failed) ? results.flatMap(\.failures).first : nil
        outcome = libraryError == nil ? .succeeded : .failed
        metrics = .init(items: (sections.first?.items.count ?? 0) + (sections.first?.music.count ?? 0), rows: sections.count)

        if !sections.isEmpty {
            loadedQuery = requested
            loadedLibraryKeys = keys
            loadedMusicLibraries = musicScope
            loadedHistoryRevision = historyRevision
            titleState = .loaded(sections)
            scheduleAvailabilityCueEnrichment(
                requestedQuery: requested,
                discoveryResults: discoveryItems,
                libraryResults: dedupedLibrary
            )
        } else if let libraryError {
            // Nothing to show and the library search failed outright — surface the
            // error (matches prior behaviour). A Seerr-only failure just reads empty.
            titleState = .failed(libraryError)
        } else {
            titleState = .empty
        }
    }

    /// Applies a watched-state mutation to the loaded result sections **in place**
    /// so affected cards just flip their watched badge, keeping the grid and the
    /// user's focus stable (no re-search).
    public func applyWatchedState(_ mutation: MediaItemMutation) {
        guard let mutation = mutation.allowed(by: trackerWatchHistory) else { return }
        guard case let .loaded(sections) = titleState else { return }
        titleState = .loaded(sections.map { section in
            section.updatingItems(section.items.map { mutation.applied(to: $0) })
        })
    }

    /// Synchronization seam for deterministic tests of the off-critical-path cue.
    /// Production UI never waits for this work.
    func waitForAvailabilityCueEnrichment() async {
        await availabilityCueEnrichmentTask?.value
    }

    private func scheduleAvailabilityCueEnrichment(
        requestedQuery: String,
        discoveryResults: [MediaItem],
        libraryResults: [MediaItem]
    ) {
        guard let seerRequestAvailability else { return }
        let accounts = accounts
        availabilityCueEnrichmentTask = Task { [weak self] in
            let requestableSeriesKeys = await Self.requestablePartialSeriesKeys(
                discoveryResults: discoveryResults,
                libraryResults: libraryResults,
                accounts: accounts,
                availabilityResolver: seerRequestAvailability
            )
            guard !Task.isCancelled, !requestableSeriesKeys.isEmpty, let self else { return }
            guard SearchPolicy.isCurrent(requestedQuery: requestedQuery, liveQuery: self.query),
                  case let .loaded(currentSections) = self.titleState
            else { return }
            self.titleState = .loaded(currentSections.map { section in
                section.updatingItems(
                    SearchSection.mergingDiscoveryAvailability(
                        into: section.items,
                        discoveryResults: discoveryResults,
                        requestableSeriesKeys: requestableSeriesKeys
                    )
                )
            })
        }
    }

    /// Kind-scoped identity keys of the partially-available shows Seerr can still
    /// take a request for. Pairs library rows to discovery rows through the shared
    /// identity overlap rather than a TMDb id, so a show the library only exposes
    /// under IMDb/TVDB is no longer silently skipped.
    private nonisolated static func requestablePartialSeriesKeys(
        discoveryResults: [MediaItem],
        libraryResults: [MediaItem],
        accounts: [ResolvedAccount],
        availabilityResolver: @escaping @Sendable (MediaItem) async -> MediaRequestAvailability?
    ) async -> Set<String> {
        let libraryKeys = libraryResults.reduce(into: Set<String>()) { keys, item in
            guard item.kind == .series else { return }
            keys.formUnion(MediaItemIdentity.overlapKeys(for: item))
        }
        let partialDiscovery = discoveryResults.filter { item in
            item.kind == .series
                && item.availability == .partiallyAvailable
                && !MediaItemIdentity.overlapKeys(for: item).isDisjoint(with: libraryKeys)
        }
        let candidates = libraryResults.compactMap {
            libraryItem -> (Set<String>, MediaItem, MediaItem)? in
            guard libraryItem.kind == .series else { return nil }
            let keys = MediaItemIdentity.overlapKeys(for: libraryItem)
            guard let discoveryItem = partialDiscovery.first(where: {
                !MediaItemIdentity.overlapKeys(for: $0).isDisjoint(with: keys)
            }) else { return nil }
            return (keys, libraryItem, discoveryItem)
        }
        return await withTaskGroup(of: Set<String>?.self) { group in
            for (keys, libraryItem, discoveryItem) in candidates {
                group.addTask {
                    guard let availability = await availabilityResolver(discoveryItem),
                          let ownedSeasonNumbers = await ownedSeasonNumbers(
                            for: libraryItem,
                            accounts: accounts
                          )
                    else { return nil }
                    let reconciled = availability.markingAvailable(Array(ownedSeasonNumbers))
                    return reconciled.requestableSeasonNumbers.isEmpty ? nil : keys
                }
            }
            var result: Set<String> = []
            for await keys in group {
                if let keys { result.formUnion(keys) }
            }
            return result
        }
    }

    /// Returns `nil` unless ownership could be checked on every known source.
    /// Search cues are optional, so incomplete cross-server data fails closed
    /// rather than advertising seasons that detail may discover are already owned.
    private nonisolated static func ownedSeasonNumbers(
        for item: MediaItem,
        accounts: [ResolvedAccount]
    ) async -> Set<Int>? {
        var sources = item.sources
        if let sourceAccountID = item.sourceAccountID,
           !sources.contains(where: { $0.accountID == sourceAccountID && $0.itemID == item.id }) {
            sources.append(MediaSourceRef(accountID: sourceAccountID, itemID: item.id, kind: item.kind))
        }
        var seen = Set<String>()
        sources = sources.filter { seen.insert($0.id).inserted }
        guard !sources.isEmpty else { return nil }

        let providers = Dictionary(
            accounts.map { ($0.account.id, $0.provider) },
            uniquingKeysWith: { first, _ in first }
        )
        return await withTaskGroup(of: Set<Int>?.self) { group in
            for source in sources {
                guard let provider = providers[source.accountID] else { return nil }
                group.addTask {
                    do {
                        let children = try await provider.children(of: source.itemID)
                        return Set(children.compactMap { child in
                            child.kind == .season || child.kind == .episode ? child.seasonNumber : nil
                        })
                    } catch {
                        return nil
                    }
                }
            }
            var owned: Set<Int> = []
            for await sourceSeasons in group {
                guard let sourceSeasons else {
                    group.cancelAll()
                    return nil
                }
                owned.formUnion(sourceSeasons)
            }
            return owned
        }
    }

    private struct LibraryHits: Sendable {
        var items: [MediaItem] = []
        var people: [SearchPerson] = []
        var music: [MusicSearchHit] = []
        var isEmpty: Bool { items.isEmpty && people.isEmpty && music.isEmpty }

        static func combining(_ sources: [Self], query: LibrarySearchQuery, keepingFirst accountID: String?) -> Self {
            var remaining = sources
            let preferred = accountID ?? sources.lazy.compactMap { hits in
                hits.people.first { query.matchesFullPersonName($0.person.name) }?.accountID
            }.first
            let first = preferred.flatMap { id in remaining.firstIndex { $0.people.first?.accountID == id } }
                .map { remaining.remove(at: $0) } ?? Self()
            return Self(items: first.items + SearchViewModel.interleave(remaining.map(\.items)),
                        people: first.people + remaining.flatMap(\.people),
                        music: SearchViewModel.interleave(sources.map(\.music)))
        }
    }

    private enum SearchSource { case titles, studios, music }

    private struct AccountResults {
        var titles: Result<LibraryHits, AppError>?
        var studios: Result<LibraryHits, AppError>?
        var music: Result<LibraryHits, AppError>?
        var awaitingMusic = false
        var awaitingStudio = false
        var refined = false

        var canRefine: Bool {
            guard case .success = titles, !refined else { return false }
            return !failures.contains { $0.deniesLibraryAccess || $0.interruptsAccountReads }
        }

        var failures: [AppError] {
            [titles, studios, music].compactMap { if case let .failure(error) = $0 { error } else { nil } }
        }

        var canContribute: Bool {
            // Any read can revoke the others. Never publish half an account.
            guard titles != nil, !awaitingStudio, !awaitingMusic, !failures.contains(where: \.deniesLibraryAccess) else { return false }
            if case .failure = music, (try? titles?.get())?.isEmpty != false, (try? studios?.get())?.isEmpty != false { return false }
            if case .success = titles { return true }
            return (try? studios?.get())?.isEmpty == false || (try? music?.get())?.isEmpty == false
        }

        var failed: Bool {
            !canContribute || failures.contains(where: \.interruptsAccountReads)
        }

        var hasItems: Bool {
            canContribute && ((try? music?.get())?.isEmpty == false || [titles, studios].contains { (try? $0?.get())?.items.isEmpty == false })
        }

        var hits: LibraryHits? {
            guard canContribute else { return nil }
            var result = (try? titles?.get()) ?? LibraryHits()
            result.music = (try? music?.get())?.music ?? []
            guard let studios = try? studios?.get(), !studios.items.isEmpty else { return result }
            var seen = Set(result.items.map(\.id))
            result.items += studios.items.filter { seen.insert($0.id).inserted }
            return result
        }
    }

    private nonisolated static func admitted(_ page: MediaSearchPage, owner: String, scope: LibraryMatchScope) -> MediaSearchPage {
        var result = page
        result.items = page.items.filter { item in
            item.belongsToHomeAccounts([owner], allowingUntagged: true)
                && scope.allows(accountID: owner, libraryID: item.libraryID)
                && item.sources.allSatisfy { scope.allows(accountID: owner, libraryID: $0.libraryID) }
        }
        if !page.people.isEmpty, result.items.count != page.items.count || !scope.disabledLibraryIDs(for: owner).isEmpty {
            let visible = Set(result.items.flatMap(\.people).map(\.id))
            result.people.removeAll { !visible.contains($0.id) && page.omittedCreditWorkIDs[$0.id]?.isEmpty != false }
        }
        return result
    }

    private func aggregatedSearch(
        query: LibrarySearchQuery, scope: LibraryMatchScope, musicScope: [String: [String]],
        diagnosticSearch: SearchDiagnosticJournal.Search?, current: @escaping @MainActor @Sendable () -> Bool,
        progress: @MainActor ([AccountResults]) -> Void
    ) async -> [AccountResults] {
        let perAccountLimit = limit
        let delay = debounce
        return await withTaskGroup(of: (index: Int, source: SearchSource, result: Result<LibraryHits, AppError>).self) { group in
            var byIndex = Array(repeating: AccountResults(), count: accounts.count)
            for (index, resolved) in accounts.enumerated() {
                let accountID = resolved.account.id
                if let provider = resolved.provider as? any MusicSearchProvider,
                   let libraries = musicScope[accountID]?.filter({ scope.allows(accountID: accountID, libraryID: $0) }),
                   !libraries.isEmpty {
                    byIndex[index].awaitingMusic = true
                    group.addTask {
                        do {
                            try await Task.sleep(for: delay)
                            guard await current() else { throw CancellationError() }
                            let page = try await provider.searchMusic(query: query.text, limit: perAccountLimit, libraryIDs: libraries)
                            try Task.checkCancellation()
                            let hits = Self.interleave([
                                page.artists.map { MusicSearchHit.artist($0.taggingSource(accountID)) },
                                page.tracks.map { MusicSearchHit.track($0.taggingSource(accountID)) },
                                page.albums.map { MusicSearchHit.album($0.taggingSource(accountID)) },
                                page.playlists.map { MusicSearchHit.playlist($0.taggingSource(accountID)) }
                            ])
                            return (index, .music, .success(LibraryHits(music: hits)))
                        } catch {
                            if !Task.isCancelled { PlozzLog.networking.debug("Music search failed on one library account.") }
                            return (index, .music, .failure(error as? AppError ?? (error is CancellationError ? .cancelled : .invalidResponse)))
                        }
                    }
                }
                if searchesStudioCredits, query.canSearchCredits, let provider = resolved.provider as? any LibraryStudioProviding {
                    byIndex[index].awaitingStudio = true
                    group.addTask {
                        do {
                            if !provider.searchesOnDevice { try await Task.sleep(for: delay) }
                            let movies = try await StudioSearch.movies(query: query, accountID: resolved.account.id,
                                provider: provider, scope: scope, limit: perAccountLimit, current: current)
                            return (index, .studios, .success(LibraryHits(items: movies)))
                        } catch {
                            if !Task.isCancelled, !(error is CancellationError) {
                                PlozzLog.networking.debug("Studio search was unavailable on one library account.")
                            }
                            return (index, .studios, .failure(error as? AppError ?? (error is CancellationError ? .cancelled : .unknown(""))))
                        }
                    }
                }
                group.addTask {
                    if !resolved.provider.searchesOnDevice {
                        do { try await Task.sleep(for: delay) } catch { return (index, .titles, .failure(.cancelled)) }
                    }
                    guard !Task.isCancelled, await current() else { return (index, .titles, .failure(.cancelled)) }
                    let disabledForAccount = scope.disabledLibraryIDs(for: accountID)
                    let diagnostic = diagnosticSearch?.source(
                        index: index, provider: resolved.provider.kind,
                        limit: perAccountLimit, disabledLibraries: disabledForAccount.count
                    )
                    do {
                        if let interactive = resolved.provider as? any InteractiveBrowseActivityReporting {
                            await interactive.noteInteractiveBrowseActivity()
                        }
                        let page = try await SearchDiagnosticJournal.$currentSource.withValue(diagnostic) {
                            try await PerformanceDiagnostics.$provider.withValue(resolved.provider.kind) {
                                guard await current() else { throw CancellationError() }
                                var literalHits = try await resolved.provider.searchIncludingCredits(query: query.text, limit: perAccountLimit,
                                                                                    excludingLibraries: disabledForAccount)
                                try Task.checkCancellation()
                                guard let refinement = query.refinementTitle(after: literalHits.items) else { return literalHits }
                                guard await current() else { throw CancellationError() }
                                let extra: [MediaItem]
                                do {
                                    extra = try await resolved.provider.search(query: refinement, limit: perAccountLimit,
                                                                               excludingLibraries: disabledForAccount)
                                } catch {
                                    if Task.isCancelled || error is CancellationError || (error as? AppError) == .cancelled
                                        || (error as? AppError)?.deniesLibraryAccess == true || literalHits.items.isEmpty { throw error }
                                    diagnostic?.noteRefinementFailure(error as? AppError ?? .unknown(""))
                                    return literalHits
                                }
                                var seen = Set(literalHits.items.map(\.id))
                                let combined = literalHits.items + extra.filter { item in
                                    query.matchesExplicitYear(item) && seen.insert(item.id).inserted
                                }
                                literalHits.items = Array(query.ranked(combined).prefix(perAccountLimit))
                                return literalHits
                            }
                        }
                        let hits = Self.admitted(page, owner: accountID, scope: scope)
                        diagnostic?.finish(resultCount: hits.items.count)
                        return (index, .titles, .success(LibraryHits(items: hits.items.map { $0.taggingSource(accountID) },
                                                            people: SearchPerson.candidates(in: hits, accountID: accountID))))
                    } catch let error as AppError {
                        diagnostic?.finish(error: error)
                        return (index, .titles, .failure(error))
                    } catch {
                        let reason: AppError = error is CancellationError ? .cancelled : .unknown("")
                        diagnostic?.finish(error: reason)
                        return (index, .titles, .failure(reason))
                    }
                }
            }
            for await (index, source, result) in group {
                guard current() else { group.cancelAll(); break }
                switch source {
                case .studios:
                    byIndex[index].studios = result
                    byIndex[index].awaitingStudio = false
                case .music:
                    byIndex[index].music = result
                    byIndex[index].awaitingMusic = false
                case .titles: byIndex[index].titles = result
                }
                // A background refresh must withdraw the old page immediately if access is revoked.
                if case let .failure(error) = result, error.deniesLibraryAccess {
                    if case .loaded = titleState { titleState = .loading }
                    progress(byIndex)
                } else if !group.isEmpty || (seerSearch != nil && accounts[index].provider.searchesOnDevice),
                          byIndex[index].hits?.isEmpty == false {
                    // Discovery runs outside this group and may still be debouncing after the last local read.
                    progress(byIndex)
                }
            }
            return byIndex
        }
    }

    /// Wait for literal evidence across all owners before asking a provider to
    /// confirm a private spelling. A spacing attempt consumes its owner's retry.
    private func refine(
        _ initial: [AccountResults], query: LibrarySearchQuery, scope: LibraryMatchScope, typo: SearchTitleTypo? = nil,
        diagnosticSearch: SearchDiagnosticJournal.Search?, current: @escaping @MainActor @Sendable () -> Bool,
        progress: @MainActor ([AccountResults]) -> Void, suggestion: @escaping @Sendable (String) async throws -> String?
    ) async -> [AccountResults] {
        let limit = limit
        return await withTaskGroup(of: (Int, Result<[MediaItem], AppError>)?.self) { group in
            for (index, account) in accounts.enumerated() where initial[index].canRefine {
                group.addTask {
                    let owner = account.account.id
                    var diagnostic: SearchDiagnosticJournal.Source?
                    do {
                        guard let term = try await suggestion(owner), await current() else { return nil }
                        let disabled = scope.disabledLibraryIDs(for: owner)
                        diagnostic = diagnosticSearch?.source(index: index, provider: account.provider.kind,
                                                              limit: limit, disabledLibraries: disabled.count)
                        let items = try await SearchDiagnosticJournal.$currentSource.withValue(diagnostic) {
                            try await PerformanceDiagnostics.$provider.withValue(account.provider.kind) {
                                try await account.provider.search(query: term, limit: limit, excludingLibraries: disabled)
                            }
                        }
                        let visible = Self.admitted(.init(items: items), owner: owner, scope: scope).items
                        let confirmed = typo?.confirmed(visible, correction: term) ?? visible.filter { item in
                            query.matchesWholeDisplayTitle(item) && (MediaItemIdentity.normalizedTitle(item.title) == term
                                || item.originalTitle.map(MediaItemIdentity.normalizedTitle) == term)
                        }
                        diagnostic?.finish(resultCount: confirmed.count)
                        return (index, .success(confirmed.map { $0.taggingSource(owner) }))
                    } catch {
                        let reason = error as? AppError ?? (error is CancellationError ? .cancelled : .unknown(""))
                        diagnostic?.finish(error: reason)
                        return (index, .failure(reason))
                    }
                }
            }
            var results = initial
            for await response in group {
                guard current() else { group.cancelAll(); break }
                guard let (index, result) = response, case var .success(hits) = initial[index].titles else { continue }
                results[index].refined = true
                switch result {
                case .success(let extra):
                    guard !extra.isEmpty else { continue }
                    var seen = Set(hits.items.map(\.id))
                    hits.items += extra.filter { seen.insert($0.id).inserted }
                    hits.items = Array(query.ranked(hits.items).prefix(limit))
                    results[index].titles = .success(hits)
                case .failure(let error):
                    guard hits.isEmpty || error.deniesLibraryAccess || error.interruptsAccountReads else { continue }
                    results[index].titles = .failure(error)
                    if error.deniesLibraryAccess, case .loaded = titleState { titleState = .loading }
                }
                progress(results)
            }
            return results
        }
    }

    /// Round-robin interleave preserving each account's relevance order.
    nonisolated static func interleave<T>(_ groups: [[T]]) -> [T] {
        let maxCount = groups.map(\.count).max() ?? 0
        var result: [T] = []
        for offset in 0..<maxCount {
            for group in groups where offset < group.count {
                result.append(group[offset])
            }
        }
        return result
    }
}
