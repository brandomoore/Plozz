#if os(macOS)
import CoreModels
import Foundation
import HomeBrowseKit
import Observation

@MainActor @Observable
final class MacHomeShelves {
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
                .filter { !$0.items.isEmpty }
        }
    }

    private var loaded: [HomeRowID: (request: Request, sections: [LibrarySection])] = [:]
    private(set) var failures: [HomeRowID: AppError] = [:]
    private(set) var loading = false
    @ObservationIgnored private var generation = UUID()

    func retire() {
        generation = UUID()
        loaded.removeAll()
        failures.removeAll()
        loading = false
    }

    func section(for id: HomeRowID) -> LibrarySection? {
        guard case let .library(key, section) = id, let kind = id.libraryKind else { return nil }
        return loaded[.library(key, kind: kind)]?.sections.first { $0.id == section }
    }

    func catalog(for libraries: [AggregatedLibrary]) -> HomeSectionCatalog {
        var recommendations: [String: [LibrarySection]] = [:]
        for entry in libraries {
            recommendations[entry.key] = loaded[.library(entry.key, kind: .hubs)]?.sections
        }
        return HomeSectionCatalog(libraries: libraries, recommendations: recommendations)
    }

    func groups(for libraries: [AggregatedLibrary]) -> [HomeLibrarySectionGroup] {
        libraries.map { entry in
            let sections = LibraryHomeRowKind.allCases.flatMap {
                loaded[.library(entry.key, kind: $0)]?.sections ?? []
            }
            let errors = Dictionary(uniqueKeysWithValues: LibraryHomeRowKind.allCases.compactMap { kind in
                failures[.library(entry.key, kind: kind)].map { (kind, $0) }
            })
            return HomeLibrarySectionGroup(library: entry, sections: sections, failures: errors)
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
        guard !pending.isEmpty else { return }
        defer { if generation == token { loading = false } }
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
    var homeIssues: [HomeSectionIssue] {
        guard !feeds.rowFailures.isEmpty || !shelves.failures.isEmpty else { return [] }
        let libraries = homeLibraries
        let content = HomeContent(libraries: libraries, librarySections: shelves.groups(for: libraries))
        return HomeSectionIssueResolver.resolve(
            content: content, failures: feeds.rowFailures, visibility: home.visibility, accounts: customRowAccounts
        ).filter { issue in
            if case .failed = issue.reason { return true }
            return false
        }
    }

    func homePresentations(saved: [MediaItem]) -> [HomePresentationRow] {
        let visibility = home.visibility
        let libraries = homeLibraries
        let content = HomeContent(continueWatching: continuing, latest: recent, watchlist: saved, libraries: libraries,
                                  mergeLibraries: visibility.mergeLibrariesOnHome, librarySections: shelves.groups(for: libraries))
        let rows = HomeRow.rows(for: content, isLibraryVisible: visibility.isEnabled,
                                isLibraryTileVisible: visibility.isVisibleOnHome,
                                isGlobalRowEnabled: visibility.isGlobalRowEnabled)
        return HomePresentationRow.resolve(rows: rows, content: content, visibility: visibility)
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
