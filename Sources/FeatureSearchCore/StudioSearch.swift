import Foundation
import Observation
import CoreModels
import CoreNetworking

public struct SearchStudio: Identifiable, Hashable, Sendable {
    struct Source: Hashable, Sendable {
        let accountID: String
        let libraryID: String
        let studio: LibraryStudio
    }

    public let name: String
    let sources: [Source]
    public var id: String { (isCombined ? "matches:" : "studio:") + Self.key(name) }
    public private(set) var isCombined = false

    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func find(_ query: LibrarySearchQuery, accounts: [ResolvedAccount], scope: LibraryMatchScope,
                     current: @escaping @MainActor @Sendable () -> Bool) async throws -> [Self] {
        let providers = accounts.compactMap { resolved in
            (resolved.provider as? any LibraryStudioProviding).map { (resolved.account.id, $0) }
        }
        let results = await withTaskGroup(of: (Int, [Result<[Source], AppError>]).self) { group in
            for (index, entry) in providers.enumerated() {
                let (accountID, provider) = entry
                group.addTask {
                    do {
                        var libraries: [Result<[Source], AppError>] = []
                        guard await current() else { throw CancellationError() }
                        for library in try await provider.studioLibraries()
                            where [.movie, .mixedLibrary, .video].contains(library.kind)
                                && !library.isMusic && !library.isServerCollectionDirectory
                                && scope.allows(accountID: accountID, libraryID: library.id) {
                            guard !Task.isCancelled, await current() else { throw CancellationError() }
                            do {
                                let studios = try await provider.movieStudios(matching: query.text, in: library.id)
                                libraries.append(.success(studios.filter {
                                    !$0.id.isEmpty && query.matchesCreditName($0.name)
                                }.map { Source(accountID: accountID, libraryID: library.id, studio: $0) }))
                            } catch {
                                let failure = error as? AppError ?? (error is CancellationError ? .cancelled : .unknown(""))
                                if failure.deniesLibraryAccess || failure == .cancelled { throw failure }
                                libraries.append(.failure(failure))
                                if failure.interruptsAccountReads { break }
                            }
                        }
                        return (index, libraries)
                    } catch {
                        return (index, [.failure(error as? AppError ?? (error is CancellationError ? .cancelled : .unknown("")))])
                    }
                }
            }
            var results: [(Int, [Result<[Source], AppError>])] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
        try Task.checkCancellation()
        var groups: [String: [Source]] = [:]
        var failures: [AppError] = []
        for result in results {
            switch result {
            case .success(let hits):
                for hit in hits where groups[Self.key(hit.studio.name)]?.contains(hit) != true {
                    groups[Self.key(hit.studio.name), default: []].append(hit)
                }
            case .failure(let error): failures.append(error)
            }
        }
        if failures.count == results.count, let error = failures.first { throw error }
        if !failures.isEmpty { PlozzLog.networking.debug("Studio lookup unavailable on some library accounts.") }
        let exact = Self.key(query.text)
        return groups.compactMap { _, sources in
            sources.first.map { Self(name: $0.studio.name, sources: sources) }
        }.sorted { (Self.key($0.name) == exact ? 0 : 1, $0.id) < (Self.key($1.name) == exact ? 0 : 1, $1.id) }
    }

    /// Keep differently credited studios distinct. A combined browse still lets a
    /// query span providers that use a short name and a full company name.
    static func combined(_ studios: [Self], query: String) -> Self {
        Self(name: query, sources: studios.flatMap(\.sources), isCombined: true)
    }
}

@MainActor @Observable
public final class StudioMoviesModel {
    private var publishedItems: [MediaItem] = []
    public var items: [MediaItem] { current() ? publishedItems : [] }
    public private(set) var error: AppError?
    public private(set) var loading = false
    public var hasMore: Bool { !offsets.isEmpty }
    public var isAuthorized: Bool { current() }
    private var offsets: [SearchStudio.Source: Int]
    private var batches: [SearchStudio.Source: [MediaItem]] = [:]
    private let studio: SearchStudio
    private let accounts: [ResolvedAccount]
    private let current: @MainActor () -> Bool

    init(studio: SearchStudio, accounts: [ResolvedAccount], current: @escaping @MainActor () -> Bool) {
        self.studio = studio
        self.accounts = accounts
        self.current = current
        offsets = Dictionary(studio.sources.map { ($0, 0) }, uniquingKeysWith: min)
    }

    public func loadMore() async {
        guard current(), !loading, hasMore else { return }
        loading = true
        defer { loading = false }
        error = nil
        var interrupted = Set<String>()
        let info = accounts.sourceServerInfo()
        for source in studio.sources {
            guard !Task.isCancelled, current() else { return }
            guard !interrupted.contains(source.accountID) else { continue }
            guard let start = offsets[source], let account = accounts.first(where: { $0.account.id == source.accountID }),
                  let provider = account.provider as? any LibraryStudioProviding else { continue }
            do {
                let page = try await provider.studioMovies(source.studio, in: source.libraryID,
                                                          page: .init(startIndex: start, limit: 40))
                try Task.checkCancellation()
                guard current() else { return }
                guard page.startIndex == start, !page.hasMore || page.endIndex > start,
                      page.items.allSatisfy({ $0.kind == .movie && !$0.isPersonalVideo && $0.libraryID == source.libraryID }) else {
                    throw AppError.invalidResponse
                }
                batches[source, default: []] += page.items.map { $0.taggingSource(source.accountID) }
                offsets[source] = page.hasMore ? page.endIndex : nil
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), current() else { return }
                let failure = error as? AppError ?? .unknown("")
                if failure.deniesLibraryAccess {
                    for route in studio.sources where route.accountID == source.accountID {
                        batches[route] = nil
                        offsets[route] = 0
                    }
                }
                if failure.deniesLibraryAccess || failure.interruptsAccountReads { interrupted.insert(source.accountID) }
                self.error = failure
            }
            publishedItems = SearchDeduplicator.deduplicate(HomeContentPager.interleave(studio.sources.compactMap { batches[$0] }),
                                                             serverInfo: { info[$0] })
        }
    }
}
