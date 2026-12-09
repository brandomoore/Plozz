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
    private var studioResults: [SearchStudio] = []
    private var studioQuery = ""
    private var studioLibraryKeys = Set<String>()
    private var studioError: AppError?
    private var lookingForStudios = false
    public var state: LoadState<[SearchSection]> {
        guard !studioResults.isEmpty, libraryIsCurrent(), studioLibraryKeys == disabledLibraryKeys(),
              SearchPolicy.isCurrent(requestedQuery: studioQuery, liveQuery: query) else {
            if case .empty = titleState {
                if lookingForStudios { return .loading }
                if let studioError { return .failed(studioError) }
            }
            return titleState
        }
        var sections = titleState.value ?? []
        let top = sections.first ?? SearchSection(kind: .topResults, items: [])
        // A broad prefix can match many companies. Keep a single browse entry
        // in mixed results; the Studios scope owns the individual credits.
        sections = [.init(kind: .topResults, items: top.items, people: top.people, studios: Array(studioResults.prefix(1)))]
            + sections.dropFirst()
        sections.insert(.init(kind: .studios, items: [], studios: studioResults),
                        at: sections.dropFirst().first?.kind == .castAndCrew ? 2 : 1)
        return .loaded(sections)
    }
    private var loadedQuery: String?
    private var generation = 0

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
        libraryIsCurrent: @escaping @MainActor () -> Bool = { true },
        seerSearch: (@Sendable (String) async throws -> MediaSearchPage)? = nil,
        seerRequestAvailability: (@Sendable (MediaItem) async -> MediaRequestAvailability?)? = nil,
        diagnostics: PerformanceDiagnostics = .shared,
        searchDiagnostics: SearchDiagnosticJournal = .shared
    ) {
        self.accounts = accounts
        self.limit = limit
        self.debounce = .milliseconds(debounceMilliseconds)
        self.identitySources = identitySources
        self.titleIndex = titleIndex
        self.spellingCorrection = spellingCorrection ?? SearchSpelling.correction
        self.disabledLibraryKeys = disabledLibraryKeys
        self.libraryIsCurrent = libraryIsCurrent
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
        availabilityCueEnrichmentTask?.cancel()
        availabilityCueEnrichmentTask = nil
        generation += 1
        let currentGeneration = generation
        let searchQuery = LibrarySearchQuery(query)
        let keys = disabledLibraryKeys()
        studioResults = []
        studioError = nil
        lookingForStudios = libraryIsCurrent() && searchQuery.canSearchCredits
            && accounts.contains { $0.provider is any LibraryStudioProviding }
        async let studios: Void = updateStudios(query: searchQuery, keys: keys, generation: currentGeneration)
        await searchTitles(searchQuery, keys: keys, currentGeneration: currentGeneration)
        await studios
    }

    private func updateStudios(query: LibrarySearchQuery, keys: Set<String>, generation request: Int) async {
        guard lookingForStudios else { return }
        let current: @MainActor @Sendable () -> Bool = { [self] in
            !Task.isCancelled && generation == request && libraryIsCurrent() && disabledLibraryKeys() == keys
                && SearchPolicy.isCurrent(requestedQuery: query.text, liveQuery: self.query)
        }
        defer { if generation == request { lookingForStudios = false } }
        do {
            try await Task.sleep(for: debounce)
            guard current() else { return }
            let scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: keys)
            let studios = try await SearchStudio.find(query, accounts: accounts, scope: scope, current: current)
            guard current() else { return }
            studioQuery = query.text
            studioLibraryKeys = keys
            studioResults = studios.count > 1 ? [.combined(studios, query: query.text)] + studios : studios
        } catch {
            guard current(), !(error is CancellationError) else { return }
            studioResults = []
            studioError = error as? AppError ?? .unknown("")
            PlozzLog.networking.debug("Could not search movie studios in the current libraries.")
        }
    }

    public func studioMovies(for studio: SearchStudio) -> StudioMoviesModel {
        let keys = disabledLibraryKeys()
        let scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: keys)
        let allowed = studioLibraryKeys == keys && studioResults.contains(studio) && studio.sources.allSatisfy {
            scope.allows(accountID: $0.accountID, libraryID: $0.libraryID)
        }
        return .init(studio: studio, accounts: accounts) { [disabledLibraryKeys, libraryIsCurrent] in
            allowed && libraryIsCurrent() && disabledLibraryKeys() == keys
        }
    }

    private func searchTitles(_ searchQuery: LibrarySearchQuery, keys: Set<String>, currentGeneration: Int) async {
        let indexedTitles = titleIndex?.titleLookup()
        let requested = searchQuery.text
        func isCurrent() -> Bool {
            !Task.isCancelled && generation == currentGeneration && keys == disabledLibraryKeys()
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

        // Start the discovery (Seerr) search concurrently with the library search
        // so the two round-trips overlap. Structured `async let` so cancelling this
        // task (the user kept typing) cancels the discovery child too. Never throws
        // — a Seerr outage yields `[]` and leaves the library results intact.
        let discoverySearch = seerSearch
        let delay = debounce
        async let discoveryItemsTask: MediaSearchPage? = {
            guard let discoverySearch else { return nil }
            do { try await Task.sleep(for: delay) } catch { return nil }
            guard !Task.isCancelled else { return nil }
            return try? await discoverySearch(requested)
        }()

        // The library search may throw only when EVERY account fails; capture that
        // rather than throwing, so a library outage still lets Seerr hits show.
        var libraryHits = LibraryHits()
        var searchedAccounts: [ResolvedAccount] = []
        var libraryError: AppError?
        let serverInfo = accounts.sourceServerInfo()
        let scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: keys)
        let visibleSources = scope.scopedIndex(identitySources)
        func deduplicated(_ items: [MediaItem]) -> [MediaItem] {
            SearchDeduplicator.deduplicate(
                items,
                identitySources: visibleSources,
                serverInfo: { serverInfo[$0] }
            )
        }
        let keepExisting = loadedQuery == requested && state.value != nil
        do {
            (libraryHits, searchedAccounts) = try await aggregatedSearch(accounts: accounts, query: searchQuery, disabledKeys: keys, titleIndex: indexedTitles,
                                                                          diagnosticSearch: diagnosticSearch) { hits in
                guard !keepExisting, !hits.isEmpty, isCurrent() else { return }
                let partial = SearchSection.rankedSections(
                    library: deduplicated(hits.items), discovery: [], query: searchQuery, limit: limit,
                    people: SearchPerson.matches(hits.people, query: searchQuery, limit: limit)
                )
                loadedQuery = requested
                titleState = .loaded(partial)
            }
        } catch let error as AppError {
            libraryError = error
        } catch {
            libraryError = .unknown("")
        }

        let literalDiscovery = await discoveryItemsTask
        var discoveryItems = literalDiscovery?.items ?? []
        guard isCurrent() else { return }
        var libraryItems = libraryHits.items
        let discoveryPeople = literalDiscovery.map { SearchPerson.candidates(in: $0, accountID: nil) } ?? []
        let people = SearchPerson.matches(libraryHits.people + discoveryPeople, query: searchQuery, limit: limit)

        // A successful literal result anywhere (including a provider's alias or
        // metadata match) wins outright. Never retry a failed or forbidden source.
        let typo = libraryItems.isEmpty && discoveryItems.isEmpty && people.isEmpty ? SearchTitleTypo(searchQuery) : nil
        if let typo, !searchedAccounts.isEmpty || literalDiscovery != nil {
            let proposed = spellingCorrection(typo).flatMap { typo.accepts($0) ? $0 : nil }
            async let recoveredDiscovery: [MediaItem] = {
                guard literalDiscovery != nil, let discoverySearch, let proposed, !Task.isCancelled else { return [] }
                // Only a dictionary spelling of the user's input can go to Seerr.
                // Never send a private library's title or identity to discovery.
                let hits = (try? await discoverySearch(proposed))?.items ?? []
                return typo.confirmed(hits, correction: proposed)
            }()
            if !searchedAccounts.isEmpty, proposed != nil || titleIndex != nil {
                do {
                    let lookup = TypoLookup(typo: typo, index: indexedTitles, scope: scope, spelling: proposed)
                    libraryItems = try await aggregatedSearch(accounts: searchedAccounts, query: searchQuery,
                                                              disabledKeys: keys, diagnosticSearch: diagnosticSearch, lookup: lookup) { _ in }.hits.items
                } catch let error as AppError { libraryError = error }
                catch { libraryError = .unknown("") }
            }
            discoveryItems = await recoveredDiscovery
            guard isCurrent() else { return }
        }
        let dedupedLibrary = deduplicated(libraryItems)
        let sections = SearchSection.rankedSections(
            library: dedupedLibrary, discovery: discoveryItems, query: searchQuery, limit: limit,
            totalLimit: typo == nil ? nil : SearchTitleTypo.resultLimit, people: people, knownForIDs: literalDiscovery?.knownForIDs ?? []
        )
        outcome = libraryError == nil ? .succeeded : .failed
        metrics = .init(items: sections.first?.items.count ?? 0, rows: sections.count)

        if !sections.isEmpty {
            loadedQuery = requested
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
        guard case let .loaded(sections) = titleState else { return }
        titleState = .loaded(sections.map { section in
            SearchSection(kind: section.kind, items: section.items.map { item in
                mutation.applied(to: item)
            }, people: section.people)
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
                SearchSection(
                    kind: section.kind,
                    items: SearchSection.mergingDiscoveryAvailability(
                        into: section.items,
                        discoveryResults: discoveryResults,
                        requestableSeriesKeys: requestableSeriesKeys
                    ), people: section.people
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

    private struct TypoLookup: Sendable {
        let typo: SearchTitleTypo
        let index: IdentityIndexSnapshot.SearchTitles?
        let scope: LibraryMatchScope
        let spelling: String?
    }

    private struct LibraryHits: Sendable {
        var items: [MediaItem] = []
        var people: [SearchPerson] = []
        var usedCompactLookup = false
        var isEmpty: Bool { items.isEmpty && people.isEmpty }

        static func combining(_ sources: [Self], keepingFirst accountID: String?) -> Self {
            var remaining = sources
            let first = accountID.flatMap { id in remaining.firstIndex { $0.people.first?.accountID == id } }
                .map { remaining.remove(at: $0) } ?? Self()
            return Self(items: first.items + SearchViewModel.interleave(remaining.map(\.items)),
                        people: first.people + remaining.flatMap(\.people))
        }
    }

    /// Searches every active account concurrently and round-robin interleaves the
    /// per-account hits, tagging each with its owning account so a tapped result
    /// routes to the right provider. Resilient: if some accounts fail their hits
    /// are simply omitted; only when **every** account fails is the error
    /// surfaced, so a single server being down still shows results from the rest.
    private func aggregatedSearch(
        accounts: [ResolvedAccount], query: LibrarySearchQuery, disabledKeys: Set<String>, titleIndex: IdentityIndexSnapshot.SearchTitles? = nil,
        diagnosticSearch: SearchDiagnosticJournal.Search?, lookup: TypoLookup? = nil, onPartial: (LibraryHits) -> Void
    ) async throws -> (hits: LibraryHits, eligibleForTypo: [ResolvedAccount]) {
        let perAccountLimit = limit
        let delay = debounce
        let scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: disabledKeys)
        // Keep an already visible filmography (and its portrait's owning route) ahead of slower accounts.
        var firstPersonAccount = loadedQuery == query.text ? state.value?.first?.people.first(where: {
            $0.accountID != nil && query.matchesFullPersonName($0.person.name)
        })?.accountID : nil
        let results = await withTaskGroup(of: (Int, Result<LibraryHits, AppError>).self) { group in
            for (index, resolved) in accounts.enumerated() {
                let sourceIndex = lookup == nil ? index : self.accounts.firstIndex { $0.account.id == resolved.account.id } ?? index
                group.addTask {
                    if lookup == nil, !resolved.provider.searchesOnDevice {
                        do { try await Task.sleep(for: delay) } catch { return (index, .failure(.cancelled)) }
                    }
                    guard !Task.isCancelled else { return (index, .failure(.cancelled)) }
                    let accountID = resolved.account.id
                    let disabledForAccount: [String] = disabledKeys.compactMap { key in
                        let prefix = "\(accountID):"
                        return key.hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : nil
                    }
                    let diagnostic = diagnosticSearch?.source(
                        index: sourceIndex, provider: resolved.provider.kind,
                        limit: perAccountLimit, disabledLibraries: disabledForAccount.count
                    )
                    do {
                        if let interactive = resolved.provider as? any InteractiveBrowseActivityReporting {
                            await interactive.noteInteractiveBrowseActivity()
                        }
                        let (hits, usedCompactLookup) = try await SearchDiagnosticJournal.$currentSource.withValue(diagnostic) {
                            try await PerformanceDiagnostics.$provider.withValue(resolved.provider.kind) {
                                if let lookup {
                                    let correction: String?
                                    if let index = lookup.index {
                                        correction = try await index.correction(lookup.typo, accountID: accountID,
                                                                               scope: lookup.scope, otherwise: lookup.spelling)
                                    } else { correction = lookup.spelling }
                                    guard let correction else { return (MediaSearchPage(), false) }
                                    try Task.checkCancellation()
                                    let hits = try await resolved.provider.search(query: correction, limit: perAccountLimit,
                                                                                 excludingLibraries: disabledForAccount)
                                    return (MediaSearchPage(items: lookup.typo.confirmed(hits, correction: correction)), false)
                                }
                                var literalHits = try await resolved.provider.searchIncludingCredits(query: query.text, limit: perAccountLimit,
                                                                                    excludingLibraries: disabledForAccount)
                                try Task.checkCancellation()
                                let refinement: String
                                let compact: Bool
                                if let stem = query.refinementTitle(after: literalHits.items) {
                                    (refinement, compact) = (stem, false)
                                } else if query.compactTitleTerm != nil, let titleIndex, literalHits.people.isEmpty,
                                          !literalHits.items.contains(where: query.matchesWholeDisplayTitle),
                                          let spaced = try await titleIndex.spacedTitle(for: query, accountID: accountID, scope: scope) {
                                    (refinement, compact) = (spaced, true)
                                } else { return (literalHits, false) }
                                try Task.checkCancellation()
                                let extra: [MediaItem]
                                do {
                                    extra = try await resolved.provider.search(query: refinement, limit: perAccountLimit,
                                                                               excludingLibraries: disabledForAccount)
                                } catch {
                                    if Task.isCancelled || error is CancellationError || (error as? AppError) == .cancelled
                                        || (error as? AppError)?.deniesLibraryAccess == true || literalHits.items.isEmpty { throw error }
                                    diagnostic?.noteRefinementFailure(error as? AppError ?? .unknown(""))
                                    return (literalHits, compact)
                                }
                                var seen = Set(literalHits.items.map(\.id))
                                let combined = literalHits.items + extra.filter { item in
                                    let matches = compact ? query.matchesWholeDisplayTitle(item)
                                        && (MediaItemIdentity.normalizedTitle(item.title) == refinement
                                            || item.originalTitle.map(MediaItemIdentity.normalizedTitle) == refinement)
                                        : query.matchesExplicitYear(item)
                                    return matches && seen.insert(item.id).inserted
                                }
                                literalHits.items = Array(query.ranked(combined).prefix(perAccountLimit))
                                return (literalHits, compact)
                            }
                        }
                        diagnostic?.finish(resultCount: hits.items.count)
                        return (index, .success(LibraryHits(items: hits.items.map { $0.taggingSource(accountID) },
                                                            people: SearchPerson.candidates(in: hits, accountID: accountID),
                                                            usedCompactLookup: usedCompactLookup)))
                    } catch let error as AppError {
                        diagnostic?.finish(error: error)
                        return (index, .failure(error))
                    } catch {
                        diagnostic?.finish(error: error is CancellationError ? .cancelled : .unknown(""))
                        return (index, .failure(.unknown("")))
                    }
                }
            }
            var byIndex: [Int: Result<LibraryHits, AppError>] = [:]
            var publishedFirst = false
            for await (index, result) in group {
                byIndex[index] = result
                let completed = byIndex.count == accounts.count
                if completed && seerSearch != nil {
                    onPartial(LibraryHits.combining(accounts.indices.compactMap { index in
                        guard case let .success(items)? = byIndex[index] else { return nil }
                        return items
                    }, keepingFirst: firstPersonAccount))
                } else if !completed, !publishedFirst, case let .success(hits) = result, !hits.isEmpty {
                    publishedFirst = true
                    if firstPersonAccount == nil, hits.people.contains(where: { query.matchesFullPersonName($0.person.name) }) {
                        firstPersonAccount = accounts[index].account.id
                    }
                    onPartial(hits)
                }
            }
            return accounts.indices.map { byIndex[$0] ?? .success(LibraryHits()) }
        }

        var groups: [LibraryHits] = []
        var firstError: AppError?
        var eligibleForTypo: [ResolvedAccount] = []
        for (account, result) in zip(accounts, results) {
            switch result {
            case let .success(hits):
                groups.append(hits)
                if !hits.usedCompactLookup { eligibleForTypo.append(account) }
            case let .failure(error):
                if firstError == nil { firstError = error }
            }
        }
        if groups.isEmpty, let firstError { throw firstError }
        return (LibraryHits.combining(groups, keepingFirst: firstPersonAccount), eligibleForTypo)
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
