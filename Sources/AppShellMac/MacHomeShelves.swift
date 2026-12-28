#if os(macOS)
import CoreModels
import Foundation
import HomeBrowseKit
import Observation

@MainActor @Observable
final class MacHomeShelves {
    struct ServerRequest: Equatable {
        let revision: UUID
        let preset: UUID
        let followsServer: Bool
        let selected: Set<HomeServerRowDefinition>
        let disabled: Set<String>
        let hideWatched: Bool
        let mergeNextUp: Bool
    }

    struct Request: Hashable, Sendable {
        let entry: AggregatedLibrary
        let kind: LibraryHomeRowKind
        let revision: UUID
        let hideWatched: Bool
        let discover: Bool

        var id: HomeRowID { .library(entry.key, kind: kind) }

        func fetch(from provider: any MediaProvider, visibility: HomeLibraryVisibility) async throws -> [LibrarySection] {
            try await HomeAggregator.librarySections(for: entry, kind: kind, provider: provider, visibility: visibility,
                                                     limit: HomeRecentlyAddedPolicy.rowLimit, discovering: discover)
        }
    }

    private var loaded: [HomeRowID: (request: Request, sections: [LibrarySection])] = [:]
    private(set) var failures: [HomeRowID: AppError] = [:]
    private(set) var loading = false
    private var pendingRows = Set<HomeRowID>()
    private var customIssues: [HomeRowID: (MacCustomRowRequest, HomeSectionIssue.Reason)] = [:]
    @ObservationIgnored private var generation = UUID()
    private(set) var serverRows: [HomeServerRow] = []
    private(set) var loadingServerRows = false
    @ObservationIgnored private var serverGeneration = UUID()
    @ObservationIgnored private var previousRequest: ServerRequest?

    func retire() {
        generation = UUID()
        loaded.removeAll()
        failures.removeAll()
        pendingRows.removeAll()
        customIssues.removeAll()
        loading = false
        serverGeneration = UUID()
        serverRows = []
        loadingServerRows = false
    }

    func record(_ issue: HomeSectionIssue.Reason?, for section: CollectionSection, in library: MacLibrary) {
        customIssues[section.rowID] = issue.map { (MacCustomRowRequest(library: library, section: section), $0) }
    }

    func customIssue(for choice: HomeRowChoice, in library: MacLibrary) -> HomeSectionIssue? {
        guard let section = choice.collectionSection, library.active else { return nil }
        if let (request, reason) = customIssues[choice.id], request == MacCustomRowRequest(library: library, section: section) {
            return HomeSectionIssue(choice: choice, reason: reason)
        }
        if library.loaded && library.customRowSources(for: section).isEmpty {
            return HomeSectionIssue(choice: choice, reason: .sourceUnavailable)
        }
        return nil
    }

    func section(for id: HomeRowID) -> LibrarySection? {
        guard case let .library(key, section) = id, let kind = id.libraryKind else { return nil }
        return loaded[.library(key, kind: kind)]?.sections.first { $0.id == section }
    }

    func catalog(for libraries: [AggregatedLibrary], serverRows: [HomeServerRowDefinition] = []) -> HomeSectionCatalog {
        var recommendations: [String: [LibrarySection]] = [:]
        for entry in libraries {
            recommendations[entry.key] = loaded[.library(entry.key, kind: .hubs)]?.sections
        }
        return HomeSectionCatalog(libraries: libraries, serverRows: serverRows, recommendations: recommendations)
    }

    // Layout discovery must not hold up the sidebar, hero or global history feeds.
    func loadServerRows(for root: MacLibrary) async {
        guard root.active, !Task.isCancelled else { return }
        let token = UUID()
        serverGeneration = token
        let request = root.serverHomeRequest
        if previousRequest?.disabled != request.disabled || previousRequest?.hideWatched != request.hideWatched ||
            previousRequest?.mergeNextUp != request.mergeNextUp {
            serverRows = []
        }
        previousRequest = request
        let accounts = root.serverFeedAccounts
        let owners = Set(accounts.map(\.account.id))
        serverRows.removeAll { !owners.contains($0.definition.accountID) }
        let current = { @MainActor [weak self, weak root] in
            guard let self, let root, root.active, self.serverGeneration == token,
                  request == root.serverHomeRequest else { return false }
            let allowed = Set(accounts.compactMap { source in
                root.source(source.account.id)?.authorized == true ? source.account.id : nil
            })
            guard allowed == owners else {
                self.serverRows.removeAll { !allowed.contains($0.definition.accountID) }
                return false
            }
            return true
        }
        loadingServerRows = true
        defer { if serverGeneration == token { loadingServerRows = false } }
        await root.home.prepareServerDefaults(accounts: accounts, isCurrent: current)
        guard !Task.isCancelled, current() else { return }
        let visibility = root.home.visibility
        let planned = Set(HomeServerRow.plannedDefinitions(accounts: accounts, visibility: visibility))
        serverRows.removeAll { !planned.contains($0.definition) }
        guard !planned.isEmpty else { return }
        let loader = HomeAggregator(globalRows: [], includesServerRows: true)
        _ = await loader.feeds(from: accounts, visibility: visibility) { [weak self] progress in
            await self?.publishServerRows(progress.content.serverRows, root: root, current: current)
        }
    }

    private func publishServerRows(_ rows: [HomeServerRow], root: MacLibrary, current: @MainActor () -> Bool) async {
        guard !Task.isCancelled, current() else { return }
        let pending = await root.trackers?.pendingHomeMutations() ?? []
        guard !Task.isCancelled, current() else { return }
        let history = HomePendingHistory(pending)
        let trackerOnly = root.playback.trackerWatchHistory.enabled
        let previous = Dictionary(serverRows.map { ($0.definition, $0) }, uniquingKeysWith: { first, _ in first })
        serverRows = rows.map { row in
            var result = row.retainingContent(from: previous[row.definition], trackerOnly: trackerOnly)
            if row.definition.section.kind.isWatchHistory { result.items.removeAll(where: history.dismisses) }
            return result
        }
    }

    func groups(for libraries: [AggregatedLibrary]) -> [HomeLibrarySectionGroup] {
        libraries.map { entry in
            let sections = LibraryHomeRowKind.allCases.flatMap {
                loaded[.library(entry.key, kind: $0)]?.sections ?? []
            }
            let errors = Dictionary(uniqueKeysWithValues: LibraryHomeRowKind.allCases.compactMap { kind in
                failures[.library(entry.key, kind: kind)].map { (kind, $0) }
            })
            let loadingRows = Set(LibraryHomeRowKind.allCases.filter { pendingRows.contains(.library(entry.key, kind: $0)) })
            return HomeLibrarySectionGroup(library: entry, sections: sections, loadingRows: loadingRows, failures: errors)
        }
    }

    func load(_ requests: [Request], for root: MacLibrary) async {
        guard !Task.isCancelled, root.active, requests.allSatisfy({ $0.revision == root.revision }) else { return }
        let token = UUID()
        generation = token
        let visibility = root.home.visibility
        let accounts = Set(requests.map(\.entry.accountID)).filter { root.source($0)?.authorized == true }
        let ids = Set(requests.map(\.id))
        loaded = loaded.filter { ids.contains($0.key) && accounts.contains($0.value.request.entry.accountID) }
        failures = [:]
        let pending = requests.filter { request in
            guard let previous = loaded[request.id]?.request else { return true }
            return previous.entry != request.entry || previous.revision != request.revision
                || previous.hideWatched != request.hideWatched || (request.discover && !previous.discover)
        }
        loading = !pending.isEmpty
        pendingRows = Set(pending.map(\.id))
        guard !pending.isEmpty else { return }
        defer { if generation == token { loading = false; pendingRows = [] } }
        await withTaskGroup(of: (Request, Result<[LibrarySection], AppError>).self) { group in
            var iterator = pending.makeIterator()
            @MainActor func enqueue() {
                guard !Task.isCancelled, generation == token, let request = iterator.next() else { return }
                let owner = root.source(request.entry.accountID)
                let provider = owner?.authorized == true ? owner?.provider : nil
                group.addTask {
                    guard let provider else { return (request, .failure(.unauthorized)) }
                    do {
                        try Task.checkCancellation()
                        return (request, .success(try await request.fetch(from: provider, visibility: visibility)))
                    } catch {
                        return (request, .failure((error as? AppError) ?? .invalidResponse))
                    }
                }
            }
            for _ in 0..<4 { enqueue() }
            while let (request, result) = await group.next() {
                guard generation == token, !Task.isCancelled, root.active, root.revision == request.revision else {
                    group.cancelAll()
                    return
                }
                defer { enqueue() }
                pendingRows.remove(request.id)
                guard root.home.isVisibleOnHome(request.entry),
                      root.source(request.entry.accountID)?.authorized == true else {
                    loaded[request.id] = nil
                    failures[request.id] = .unauthorized
                    continue
                }
                switch result {
                case .success(let sections): loaded[request.id] = (request, sections)
                case .failure(let error):
                    loaded[request.id] = nil
                    failures[request.id] = error
                }
            }
        }
    }
}

extension MacLibrary {
    var serverHomeRequest: MacHomeShelves.ServerRequest {
        // Resolved defaults are the result of this request, never a trigger for another one.
        let intent = home.visibility.intent
        let selected = (intent.rowCustomization?.availableServerRows ?? []).filter {
            intent.isHomeRowVisible(HomeRowChoice(serverRow: $0))
        }
        return .init(revision: revision, preset: home.rowDefaultsRevision, followsServer: home.rowPreset == .matchServer,
                     selected: Set(selected), disabled: intent.disabledKeys, hideWatched: intent.hideWatchedRecentlyAdded,
                     mergeNextUp: intent.mergesNextUpRows)
    }

    var homeCatalog: HomeSectionCatalog {
        let owners = Set(([self] + additional).filter(\.active).map(\.account.id))
        let rows = (home.visibility.rowCustomization?.availableServerRows ?? []).filter { owners.contains($0.accountID) }
        return shelves.catalog(for: homeLibraries, serverRows: rows)
    }

    var serverRowsFailed: Bool {
        (home.rowPreset == .matchServer && !home.serverMatchFailures.isEmpty)
            || shelves.serverRows.contains { $0.failure != nil }
    }

    var homeIssues: [HomeSectionIssue] {
        guard active, loaded else { return [] }
        let libraries = homeLibraries
        let content = HomeContent(libraries: libraries, librarySections: shelves.groups(for: libraries),
                                  serverRows: shelves.serverRows)
        return HomeSectionIssueResolver.resolve(
            content: content, failures: feeds.rowFailures, visibility: home.visibility, accounts: customRowAccounts
        ).filter { issue in
            // Custom rows are independent traversals, not absent aggregator responses.
            if issue.choice.collectionSection != nil { return false }
            if case .failed = issue.reason { return true }
            if issue.choice.serverRow != nil { return !shelves.loadingServerRows }
            return !feeds.refreshing
        }
    }

    func homePresentations(saved: [MediaItem], issues: [HomeSectionIssue]? = nil,
                           loadingRows: Set<HomeRowKind> = []) -> [HomePresentationRow] {
        let visibility = home.visibility
        let libraries = homeLibraries
        var content = HomeContent(continueWatching: continuing, latest: recent, watchlist: saved, libraries: libraries,
                                  mergeLibraries: visibility.mergeLibrariesOnHome, librarySections: shelves.groups(for: libraries),
                                  serverRows: shelves.serverRows)
        content.sectionIssues = issues ?? homeIssues
        let dropped = DroppedShowsModel.shared
        if dropped.hasDroppedShows { content = content.excludingDroppedShows(dropped.isDropped) }
        // HomeRow replaces pending items. Keep cached and progressively published cards instead.
        var pending = loadingRows
        if !continuing.isEmpty { pending.remove(.continueWatching) }
        if !recent.isEmpty { pending.remove(.recentlyAdded) }
        if !saved.isEmpty { pending.remove(.watchlist) }
        let rows = HomeRow.rows(for: content, isLibraryVisible: visibility.isEnabled,
                                isLibraryTileVisible: visibility.isVisibleOnHome,
                                isGlobalRowEnabled: visibility.isGlobalRowEnabled, loadingRows: pending)
        return HomePresentationRow.resolve(rows: rows, content: content, visibility: visibility, upcoming: homeReleases,
                                           presentation: homePresentation.settings, accounts: customRowAccounts)
    }

    func shelfRequests(discovering: Bool) -> [MacHomeShelves.Request] {
        let visibility = home.visibility
        return homeLibraries.flatMap { entry in
            var kinds = visibility.requestedRowKinds(for: entry)
            let discover = discovering && LibraryHomeRowKind.available(for: entry).contains(.hubs)
            if discover && !kinds.contains(.hubs) { kinds.append(.hubs) }
            return kinds.map { kind in
                MacHomeShelves.Request(entry: entry, kind: kind, revision: revision,
                                       hideWatched: kind == .recentlyAdded && visibility.hideWatchedRecentlyAdded,
                                       discover: kind == .hubs && discover)
            }
        }
    }
}
#endif
