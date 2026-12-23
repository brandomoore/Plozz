import CoreModels
import CoreNetworking
import Foundation
import MetadataKit

/// A bounded, read-only probe. Never open a playback session
/// just to find out whether a candidate has a trailer.
actor CinemaPreviewCatalog {
    static let width = 3
    static let probeLimit = 12
    private static let shelfSize = 24
    private let accounts: [ResolvedAccount]
    private let inventory: [ResolvedAccount]
    private let scope: LibraryMatchScope
    private let libraries: LibraryContentLayout
    private let metadata: DetailMetadataResolver?
    private struct Shelf: Sendable {
        let account: ResolvedAccount
        let libraryID: String
        var key: String { "\(account.account.id):\(libraryID)" }
    }
    private var selectedShelves: [Shelf]?
    private nonisolated let checkCurrent: @MainActor @Sendable () throws -> Void
    private nonisolated let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    private var interrupted = Set<String>()
    private var denied = Set<String>()
    nonisolated var expired: Bool { ContinuousClock.now >= deadline }

    init(
        origin: ResolvedAccount, accounts: [ResolvedAccount], scope: LibraryMatchScope, libraries: LibraryContentLayout,
        metadata: DetailMetadataResolver?, checkCurrent: @escaping @MainActor @Sendable () throws -> Void
    ) {
        self.metadata = metadata
        // IPTV VOD can be the feature, but its search would bootstrap a full
        // catalog. It has neither a bounded title lookup nor attached trailers.
        var ordered = [origin] + accounts.filter { $0.account.id != origin.account.id }
        inventory = ordered.filter { $0.provider.kind != .iptv }
        if !libraries.order.isEmpty {
            let ranks = ordered.map { account in
                libraries.order.firstIndex {
                    $0.hasPrefix("\(account.account.id):") && !libraries.hidden.contains($0)
                } ?? Int.max
            }
            ordered = zip(ordered, ranks).sorted { $0.1 < $1.1 }.map(\.0)
        }
        self.accounts = Array(ordered.filter { $0.provider.kind != .iptv }.prefix(4))
        self.scope = scope
        self.libraries = libraries
        self.checkCurrent = checkCurrent
    }

    func authorized(_ previews: [CinemaPreview]) -> [CinemaPreview] {
        previews.filter {
            // An untagged provider extra still belongs to the movie we queried.
            guard let owner = $0.advertised?.sourceAccountID ?? $0.clip.sourceAccountID else { return false }
            return !denied.contains(owner)
        }
    }

    func authorizedFeature(_ item: MediaItem, on source: ResolvedAccount) async throws -> MediaItem? {
        let owner = source.account.id
        if scope.allows(accountID: owner, libraryID: item.libraryID) { return item }
        guard item.libraryID == nil, scope.includesAccount(owner) else { return nil }
        let library = try await read(until: deadline) {
            try await source.provider.cinemaFeatureLibraryID(for: item.id)
        }
        guard let library, !library.isEmpty, scope.allows(accountID: owner, libraryID: library) else { return nil }
        return item.taggingLibrary(library)
    }

    func serverPreviews(for item: MediaItem, trailerCount: Int) async throws -> [CinemaPreview] {
        guard let source = inventory.first(where: { $0.account.id == item.sourceAccountID }) else { return [] }
        let requiresLibraryID = !scope.disabledLibraryIDs(for: source.account.id).isEmpty
        return try await read(until: deadline) {
            try await source.provider.cinemaPreviews(
                for: item, trailerCount: trailerCount, requiresLibraryID: requiresLibraryID
            )
        }
    }

    func identifyingPromotions(_ previews: [CinemaPreview]) async throws -> [CinemaPreview] {
        let pending = previews.filter {
            $0.promotionalAssetID != nil && $0.advertised == nil && $0.clip.productionYear != nil
        }
        guard let metadata, !pending.isEmpty else { return previews }
        let matches: [[CinemaPreview]] = try await collect(
            Array(pending.prefix(5)), key: { "promotion:\($0.clip.id)" }, budget: .milliseconds(1200)
        ) { preview in
            guard let year = preview.clip.productionYear,
                  let movie = try await metadata.promotedMovie(
                      title: preview.clip.title, year: year
                  ), !HeroDiscoveryIdentityVerification.hasConflictingStrongIdentity(preview.clip, movie)
            else { return [] }
            var identified = preview
            identified.advertised = movie
            return [identified]
        }
        let resolved = matches.flatMap { $0 }
        return previews.map { preview in resolved.first { $0.clip.id == preview.clip.id } ?? preview }
    }

    func identifyingFolderMovies(_ previews: [CinemaPreview]) async throws -> [CinemaPreview] {
        var seen = Set<Int>()
        let tagged = previews.compactMap { CinemaPreview.folderMovieID(in: $0.clip.title) }
            .filter { seen.insert($0).inserted }
        guard let metadata, !tagged.isEmpty else { return previews }
        let movies: [[MediaItem]] = try await collect(
            Array(tagged.prefix(5)), key: { "movie:\($0)" }, budget: .milliseconds(850)
        ) { id in
            guard let movie = try await metadata.promotedMovie(tmdbID: id) else { return [] }
            return [movie.removingDiscoveryOwnership()]
        }
        let resolved = movies.flatMap { $0 }
        return previews.map { preview in
            guard let id = CinemaPreview.folderMovieID(in: preview.clip.title) else { return preview }
            var result = preview
            result.advertised = resolved.first { $0.requestTMDbID == id }
            return result
        }
    }

    func standaloneTrailers(in folder: CinemaTrailerFolder) async throws -> [CinemaPreview] {
        let key = folder.libraryKey
        guard !libraries.hidden.contains(key),
              let account = inventory.first(where: { key.hasPrefix("\($0.account.id):") }),
              account.provider.kind == .mediaShare || account.provider.kind.usesMediaBrowserAPI,
              !interrupted.contains(account.account.id), !expired else { return [] }
        let id = account.account.id
        let libraryID = String(key.dropFirst(id.count + 1))
        guard !libraryID.isEmpty, scope.allows(accountID: id, libraryID: libraryID) else { return [] }
        let isShare = account.provider.kind == .mediaShare
        guard !isShare || scope.disabledLibraryIDs(for: id).isEmpty else { return [] }
        let results: [[CinemaPreview]] = try await collect(
            [account], key: \.account.id, budget: .milliseconds(1500)
        ) { [checkCurrent] account in
            let provider = account.provider
            let available: [MediaLibrary]
            if isShare, let browser = provider as? any MediaFileBrowsing {
                available = [browser.fileBrowserLibrary]
            } else {
                available = try await provider.libraries()
            }
            guard let library = available.first(where: { $0.id == libraryID }),
                  CinemaPreviewSettings.offersTrailerFolder(library, on: provider.kind),
                  library.synthesizedName != .browseFiles || !folder.path.isEmpty else { return [] }
            var current = CinemaTrailerFolder.rootID(library, provider: provider)
            var visited: Set<String> = [current]
            var remaining = 32
            // Re-establish every parent link. Never treat a saved child ID as an access grant.
            for child in folder.path {
                guard visited.insert(child.id).inserted else { return [] }
                var offset = 0
                while remaining > 0 {
                    try await checkCurrent()
                    remaining -= 1
                    let page = try await provider.items(in: current, kind: .folder, page: .init(startIndex: offset, limit: 200))
                    let entries = CinemaTrailerFolder.children(in: page, accountID: id, libraryID: libraryID)
                    if entries.contains(where: { $0.kind == .folder && $0.id == child.id }) {
                        current = child.id
                        break
                    }
                    guard page.hasMore, page.endIndex > offset else { return [] }
                    offset = page.endIndex
                }
                guard current == child.id else { return [] }
            }
            var pending = [current]
            var clips: [CinemaPreview] = []
            while !pending.isEmpty, remaining > 0 {
                let directory = pending.removeFirst()
                var offset = 0
                while remaining > 0 {
                    try await checkCurrent()
                    remaining -= 1
                    let request = PageRequest(startIndex: offset, limit: 200, sort: .init(field: .dateAdded, direction: .descending))
                    let page = try await provider.items(in: directory, kind: .folder, page: request)
                    for file in CinemaTrailerFolder.children(in: page, accountID: id, libraryID: libraryID) {
                        if file.kind == .folder {
                            if folder.includeSubfolders, pending.count < remaining, visited.insert(file.id).inserted {
                                pending.append(file.id)
                            }
                            continue
                        }
                        guard file.runtime.map({ $0 > 0 && $0 <= 600 }) ?? true,
                              !file.isExtra || file.isTrailer else { continue }
                        var clip = file.taggingSource(id).taggingLibrary(libraryID)
                        clip.allowsTitleBasedMetadataMatching = false
                        clips.append(CinemaPreview(clip: clip, isTrailer: true))
                        if clips.count == Self.shelfSize { return clips }
                    }
                    guard page.hasMore, page.endIndex > offset else { break }
                    offset = page.endIndex
                }
            }
            return clips
        }
        return results.flatMap { $0 }
    }

    private func orderedShelves() async throws -> [Shelf] {
        let inventory: [[Shelf]] = try await collect(
            accounts, key: \.account.id, budget: .milliseconds(550)
        ) { [scope] account in
            let available: [MediaLibrary]
            if let cached = LibraryInventoryStore.shared.load(for: account) {
                available = cached
            } else {
                available = try await account.provider.libraries()
            }
            return available.compactMap { library in
                guard CinemaPreviewSettings.offersTrailers(library, on: account.provider.kind),
                      scope.allows(accountID: account.account.id, libraryID: library.id) else { return nil }
                return Shelf(account: account, libraryID: library.id)
            }
        }
        let shelves = inventory.flatMap { $0 }
        let byKey = Dictionary(shelves.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return libraries.sections(available: shelves.map(\.key)).enabled.prefix(Self.probeLimit).compactMap { byKey[$0] }
    }

    private func movies(in shelves: [Shelf], recommendations: Bool) async throws -> [[MediaItem]] {
        let sources = shelves.filter {
            !recommendations || $0.account.provider.kind.usesMediaBrowserAPI || $0.account.provider.kind == .plex
        }
        let limiter = ConcurrencyLimiter(limit: 4)
        return try await collect(
            sources, key: \.key, owner: { $0.account.account.id },
            budget: recommendations ? .milliseconds(550) : .milliseconds(1_100)
        ) { [scope, checkCurrent] shelf in
            try await limiter.runUnlessCancelled {
                try await checkCurrent()
                let provider = shelf.account.provider
                let items: [MediaItem]
                if recommendations {
                    let hubs = try await provider.libraryHubs(libraryID: shelf.libraryID, kind: .movie, limit: Self.width * 2)
                    items = hubs.prefix(3).flatMap(\.items)
                } else {
                    let page = PageRequest(limit: Self.shelfSize, sort: .init(field: .dateAdded, direction: .descending))
                    items = try await provider.items(in: shelf.libraryID, kind: .movie, page: page).items
                }
                return items.prefix(Self.shelfSize).compactMap { item in
                    guard item.libraryID == nil || item.libraryID == shelf.libraryID else { return nil }
                    return CinemaPreviewDiscovery.movie(
                        item.taggingLibrary(shelf.libraryID), on: shelf.account, scope: scope
                    )
                }
            }
        }
    }

    func recentMovies() async throws -> [[MediaItem]] {
        if libraries != .init() {
            let shelves = try await orderedShelves()
            selectedShelves = shelves
            return try await movies(in: shelves, recommendations: false)
        }
        return try await collect(accounts, key: \.account.id, budget: .milliseconds(1_100)) { [scope, checkCurrent] account in
            let id = account.account.id
            let provider = account.provider
            let recent: [MediaItem]
            // MediaBrowser's global shelf doesn't reliably carry library IDs.
            // Silo's unrestricted feed would issue a request per library.
            if provider.kind == .silo || (provider.kind.usesMediaBrowserAPI && !scope.disabledLibraryIDs(for: id).isEmpty) {
                let visible = try await provider.libraries().filter {
                    !$0.isMusic && ($0.kind == .movie || $0.kind == .mixedLibrary || (provider.kind == .silo && $0.kind == .video))
                        && scope.allows(accountID: id, libraryID: $0.id)
                }
                guard !visible.isEmpty else { return [] }
                try await checkCurrent()
                if provider.kind == .silo {
                    // Silo's generic video libraries contain both movies and
                    // series. Its latest feed would query type=video instead.
                    let page = PageRequest(limit: Self.shelfSize, sort: .init(field: .dateAdded, direction: .descending))
                    var movies: [MediaItem] = []
                    for library in visible.prefix(3) {
                        try await checkCurrent()
                        let result = try await provider.items(in: library.id, kind: .movie, page: page)
                        movies += result.items.filter { $0.libraryID == library.id }
                    }
                    recent = movies.sorted {
                        ($0.librarySortValues?.dateAdded ?? .distantPast) > ($1.librarySortValues?.dateAdded ?? .distantPast)
                    }
                } else {
                    recent = try await provider.latest(limit: Self.shelfSize, inLibraries: visible.prefix(3).map(\.id))
                }
            } else {
                recent = try await provider.latest(limit: Self.shelfSize, inLibraries: nil)
            }
            var seen = Set<String>()
            return recent.prefix(Self.shelfSize).compactMap { item in
                guard let movie = CinemaPreviewDiscovery.movie(item, on: account, scope: scope),
                      seen.insert(movie.id).inserted else { return nil }
                return movie
            }
        }
    }

    /// Use one native recommendation shelf per server only if recent movies
    /// haven't filled the queue. Never request the unbounded account Watchlist.
    func recommendations(for feature: MediaItem) async throws -> [[MediaItem]] {
        if let selectedShelves { return try await movies(in: selectedShelves, recommendations: true) }
        let sources = accounts.filter { $0.provider.kind.usesMediaBrowserAPI || $0.provider.kind == .plex }
        return try await collect(sources, key: \.account.id, budget: .milliseconds(550)) { [scope, checkCurrent] account in
            let id = account.account.id
            let library: String
            if feature.kind == .movie, id == feature.sourceAccountID, let current = feature.libraryID {
                library = current
            } else {
                let libraries = try await account.provider.libraries()
                guard let first = libraries.first(where: {
                    !$0.isMusic && $0.kind == .movie && scope.allows(accountID: id, libraryID: $0.id)
                }) else { return [] }
                library = first.id
                try await checkCurrent()
            }
            let hubs = try await account.provider.libraryHubs(libraryID: library, kind: .movie, limit: Self.width * 2)
            return hubs.prefix(3).flatMap(\.items).prefix(Self.shelfSize).compactMap {
                guard $0.libraryID == nil || $0.libraryID == library else { return nil }
                return CinemaPreviewDiscovery.movie($0, on: account, scope: scope)
            }
        }
    }

    func trailers(for movies: [MediaItem]) async throws -> [CinemaPreview] {
        let batches: [[CinemaPreview]] = try await collect(
            movies, key: \.stablePresentationID, owner: { $0.sourceAccountID }, budget: .milliseconds(850)
        ) { [accounts] movie in
            guard let account = accounts.first(where: { $0.account.id == movie.sourceAccountID }) else {
                throw AppError.accessRestricted
            }
            let clips = try await account.provider.cinemaTrailers(for: movie.id)
            return clips.prefix(Self.probeLimit).compactMap {
                guard $0.id != movie.id else { return nil }
                return CinemaPreview(clip: $0, advertised: movie, isTrailer: true)
            }
        }
        return authorized(batches.flatMap { $0 })
    }

    /// Candidate search is only a hint. The queue verifies a common strong
    /// identity with no contradictory IDs before using another viewer's result.
    func otherCopies(of movies: [MediaItem], forDiscovery: Bool = false, plexOnly: Bool = false) async throws -> [MediaItem] {
        var seen = Set<String>()
        let subjects = movies.filter {
            (forDiscovery || (!$0.hasBeenPlayed && !$0.isPlayed)) && MediaItemIdentity.hasStrongRetargetIdentity($0)
                && seen.insert($0.stablePresentationID).inserted
        }.prefix(6)
        let peers = (forDiscovery ? inventory : accounts).filter { account in
            (!plexOnly || account.provider.kind == .plex) && subjects.contains { $0.sourceAccountID != account.account.id }
        }
        let requiresInventory = forDiscovery && !plexOnly
        if requiresInventory && (expired || peers.contains(where: { interrupted.contains($0.account.id) })) {
            throw AppError.serverUnreachable
        }
        guard !expired, !peers.isEmpty else { return [] }
        let lookup: @Sendable (ResolvedAccount) async throws -> [MediaItem] = { [scope, checkCurrent] account in
            let disabled = scope.disabledLibraryIDs(for: account.account.id)
            let titles = Array(subjects.filter { $0.sourceAccountID != account.account.id })
            var hits: [MediaItem] = []
            if let catalog = account.provider as? any LibraryCatalogCandidateProviding {
                hits = try await catalog.libraryCandidates(for: titles, kind: .movie, excludingLibraries: disabled)
            } else {
                for movie in titles where !movie.title.isEmpty {
                    try await checkCurrent()
                    hits += try await account.provider.search(query: movie.title, limit: 8, excludingLibraries: disabled)
                }
            }
            return hits.prefix(48).compactMap { CinemaPreviewDiscovery.movie($0, on: account, scope: scope) }
        }
        var copies: [MediaItem] = []
        for start in stride(from: 0, to: peers.count, by: 4) {
            let batch = Array(peers.dropFirst(start).prefix(4))
            let matches = try await collect(
                batch, key: \.account.id, budget: .milliseconds(650), requireAll: requiresInventory, fetch: lookup
            )
            copies += matches.joined()
        }
        return copies
    }

    private func collect<Input: Sendable, Item: Sendable>(
        _ inputs: [Input], key: (Input) -> String, owner: ((Input) -> String?)? = nil, budget: Duration,
        requireAll: Bool = false,
        fetch: @escaping @Sendable (Input) async throws -> [Item]
    ) async throws -> [[Item]] {
        let available = inputs.filter { !interrupted.contains(owner?($0) ?? key($0)) }
        let keys = available.map(key)
        let jobs = Dictionary(zip(keys, available), uniquingKeysWith: { first, _ in first })
        let until = min(deadline, ContinuousClock.now.advanced(by: budget))
        let result = await Fanout.run(sources: keys, publication: .completeOnly) { [self] id -> Result<[Item], AppError> in
            guard let input = jobs[id] else { return .failure(.invalidResponse) }
            do {
                return .success(try await read(until: until) { try await fetch(input) })
            } catch is CancellationError {
                return .failure(.cancelled)
            } catch let error as AppError {
                return .failure(error)
            } catch let error {
                return .failure((error as? URLError)?.code == .cancelled ? .cancelled : .serverUnreachable)
            }
        } merge: { $0 } onProgress: { _ in }
        try await checkCurrent()
        if result.failures.values.contains(.cancelled) { throw CancellationError() }
        for (id, error) in result.failures where error.deniesLibraryAccess || error.interruptsAccountReads {
            guard let job = jobs[id] else { continue }
            let account = owner?(job) ?? id
            interrupted.insert(account)
            if error.deniesLibraryAccess { denied.insert(account) }
        }
        if !result.failures.isEmpty {
            PlozzLog.playback.error("Cinema previews: some catalog reads were unavailable.")
            if requireAll { throw AppError.serverUnreachable }
        }
        return result.value
    }

    /// Don't hold up a healthy server while a peer's transport drains. A
    /// cancelled worker cannot publish to the next play intent or start new reads.
    private nonisolated func read<Value: Sendable>(
        until limit: ContinuousClock.Instant, _ fetch: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await checkCurrent()
        guard ContinuousClock.now < limit else { throw AppError.serverUnreachable }
        let (stream, output) = AsyncThrowingStream<Value, Error>.makeStream()
        let worker = Task { [checkCurrent] in
            do {
                try await checkCurrent()
                output.yield(try await fetch())
                output.finish()
            } catch let error {
                output.finish(throwing: error)
            }
        }
        let timer = Task {
            try await ContinuousClock().sleep(until: limit)
            output.finish(throwing: AppError.serverUnreachable)
        }
        defer { worker.cancel(); timer.cancel(); output.finish() }
        var iterator = stream.makeAsyncIterator()
        guard let value = try await iterator.next() else { throw CancellationError() }
        try await checkCurrent()
        return value
    }
}
