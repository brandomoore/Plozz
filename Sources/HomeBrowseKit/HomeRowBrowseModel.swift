import CoreModels
import CoreNetworking
import Foundation
import Observation

public typealias HomeRowBrowseQuery = HomeContentQuery

@MainActor
@Observable
public final class HomeRowBrowseModel: Identifiable, Hashable {
    public typealias PageLoader = @Sendable (Int, Int) async throws -> HomeRowPage
    public typealias ShelfLoader = @Sendable () async throws -> [MediaItem]
    public let id = UUID()
    public nonisolated static func == (lhs: HomeRowBrowseModel, rhs: HomeRowBrowseModel) -> Bool { lhs.id == rhs.id }
    public nonisolated func hash(into hasher: inout Hasher) { hasher.combine(id) }
    public let title: String // l10n:content — original Home row heading
    public let localizedTitle: LocalizedStringResource?
    public let titleSuffix: String?
    public let style: LibrarySection.Style
    private var loadedItems: [MediaItem] = []
    public private(set) var items: [MediaItem] {
        get { isCurrent() ? loadedItems : [] }
        set { loadedItems = newValue }
    }
    public private(set) var error: AppError?
    public private(set) var isLoading = false
    public private(set) var hasMore: Bool
    public var query = HomeRowBrowseQuery()
    public private(set) var appliedQuery = HomeRowBrowseQuery()
    @ObservationIgnored private let loaders: [PageLoader]
    @ObservationIgnored private var completeShelves: [Int: ShelfLoader]
    @ObservationIgnored private let previewPositions: [String: Int]
    @ObservationIgnored private var contentPager: HomeContentPager?
    @ObservationIgnored private var discoverPager: (@Sendable () async throws -> (HomeContentPager, AppError?))?
    @ObservationIgnored private var discoveryError: AppError?
    @ObservationIgnored private let expandedContentPager: HomeContentPager?
    @ObservationIgnored private var usesExpandedPager = false
    @ObservationIgnored private let isCurrent: @MainActor () -> Bool
    @ObservationIgnored private let merge: @Sendable ([[MediaItem]]) -> [MediaItem]
    @ObservationIgnored private let snapshotProvider: (@MainActor () -> [MediaItem]?)?
    @ObservationIgnored private let watchlistDates: Bool
    public let preservesNextUpSuggestions: Bool
    @ObservationIgnored private let trackerOnly: Bool
    @ObservationIgnored private var mutations: [MediaItemMutation] = []
    @ObservationIgnored private var openingPreview: [MediaItem]?
    @ObservationIgnored private var groups: [[MediaItem]]
    @ObservationIgnored private var offsets: [Int?]
    @ObservationIgnored private var generation = 0

    public init(
        title: String, localizedTitle: LocalizedStringResource? = nil, titleSuffix: String? = nil, // l10n:content — original Home row heading; app copy uses localizedTitle
        style: LibrarySection.Style = .poster,
        snapshot: [MediaItem] = [], loaders: [PageLoader] = [],
        completeShelves: [Int: ShelfLoader] = [:], contentPager: HomeContentPager? = nil,
        expandedContentPager: HomeContentPager? = nil,
        snapshotProvider: (@MainActor () -> [MediaItem]?)? = nil, watchlistDates: Bool = false,
        preservesNextUpSuggestions: Bool = false,
        query: HomeRowBrowseQuery = .init(),
        trackerOnly: Bool = false,
        isCurrent: @escaping @MainActor () -> Bool = { true },
        merge: @escaping @Sendable ([[MediaItem]]) -> [MediaItem] = { $0.flatMap { $0 } }
    ) {
        self.title = title
        self.localizedTitle = localizedTitle
        self.titleSuffix = titleSuffix
        self.style = style
        self.loaders = loaders
        self.completeShelves = completeShelves
        self.contentPager = contentPager
        self.expandedContentPager = expandedContentPager
        self.isCurrent = isCurrent
        self.merge = merge
        self.snapshotProvider = snapshotProvider
        self.watchlistDates = watchlistDates
        self.preservesNextUpSuggestions = preservesNextUpSuggestions
        self.trackerOnly = trackerOnly
        self.query = query
        let snapshot = isCurrent() ? snapshot : []
        groups = contentPager != nil ? [[]] : loaders.isEmpty ? [snapshot] : Array(repeating: [], count: loaders.count)
        offsets = Array(repeating: 0, count: loaders.count)
        let isPaged = contentPager != nil || !loaders.isEmpty
        hasMore = isPaged
        // A Home preview can be filtered or merged across servers. It is display
        // data, not a fetched page or a count of consumed provider records.
        openingPreview = isPaged && !snapshot.isEmpty ? snapshot : nil
        var ranks = [String: Int]()
        if isPaged && query.sort == nil {
            for (position, item) in snapshot.enumerated() {
                Self.forEachPresentationKey(of: item) { key in
                    if ranks[key] == nil { ranks[key] = position }
                }
            }
        }
        previewPositions = ranks
        items = query.applying(to: snapshot, watchlistDates: watchlistDates)
        appliedQuery = query
    }

    public var liveSnapshot: [MediaItem]? { isCurrent() ? snapshotProvider?() : nil }
    public var scopeIsCurrent: Bool { isCurrent() }
    @ObservationIgnored private var tagHistory: HistoryScope?
    public var routeIsCurrent: Bool { tagHistory?.routeIsCurrent() ?? isCurrent() }

    package struct HistoryScope {
        package let trackerOnly: Bool
        package let isCurrent: @MainActor @Sendable () -> Bool
        package let routeIsCurrent: @MainActor () -> Bool

        @MainActor package init(accounts: [ResolvedAccount], scopeIsCurrent: @escaping @MainActor () -> Bool) {
            let histories = accounts.compactMap { $0.provider.trackerWatchHistory }
            let revisions = histories.map(\.revision)
            let modes = histories.map(\.enabled)
            trackerOnly = modes.contains(true)
            isCurrent = { scopeIsCurrent() && histories.map(\.revision) == revisions }
            routeIsCurrent = {
                guard scopeIsCurrent() else { return false }
                return histories.map(\.revision) == revisions || histories.map(\.enabled) == modes
            }
        }
    }

    /// A detail can open before Home has discovered this viewer's libraries.
    package static func tagged(
        _ tag: String, excluding subject: MediaItem, accounts: [ResolvedAccount],
        disabledKeys: Set<String>, identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
        discover: @escaping @Sendable ([ResolvedAccount]) async -> FanoutResult<[AggregatedLibrary]>,
        isCurrent scopeIsCurrent: @escaping @MainActor @Sendable () -> Bool
    ) -> HomeRowBrowseModel {
        let eligible = accounts.filter { $0.provider is any MediaTagProviding }
        let history = HistoryScope(accounts: eligible, scopeIsCurrent: scopeIsCurrent)
        let isCurrent = history.isCurrent
        let model = HomeRowBrowseModel(title: tag, trackerOnly: history.trackerOnly, isCurrent: isCurrent)
        model.tagHistory = history
        model.rebuildForHistoryChange = {
            guard history.routeIsCurrent(), !isCurrent() else { return nil }
            return tagged(tag, excluding: subject, accounts: eligible, disabledKeys: disabledKeys,
                          identitySources: identitySources, discover: discover, isCurrent: scopeIsCurrent)
        }
        let scope = LibraryMatchScope(accountIDs: Set(eligible.map(\.account.id)), disabledKeys: disabledKeys)
        let servers = eligible.sourceServerInfo()
        let scopedIndex = scope.scopedIndex(identitySources)
        model.hasMore = true
        model.discoverPager = {
            guard await isCurrent() else { throw CancellationError() }
            let discovery = await discover(eligible)
            try Task.checkCancellation()
            guard await isCurrent() else { throw CancellationError() }
            let sources = discovery.value.compactMap { entry -> HomeContentSource? in
                let library = entry.library
                guard !library.isMusic, [.movie, .series, .mixedLibrary].contains(library.kind),
                      discovery.failures[entry.accountID] == nil,
                      scope.allows(accountID: entry.accountID, libraryID: library.id),
                      let owner = eligible.first(where: { $0.account.id == entry.accountID }) else { return nil }
                return .init(feed: .library(library.kind), accountID: entry.accountID,
                             serverUserID: owner.plexHomeUserID ?? owner.provider.session.userID,
                             libraryID: library.id, title: library.title)
            }
            let alternateIDs = Set((subject.sources + scopedIndex(subject)).filter { $0.kind == nil || $0.kind == subject.kind }.map(\.id))
            let subjectIdentities = Set(MediaItemIdentity.identities(for: subject))
            let subjectServer = subject.sourceAccountID.flatMap { servers[$0]?.serverID }
            let pager = HomeContentPager(
                sources: sources, serverInfo: servers, identitySources: scopedIndex,
                filtersInventory: true
            ) { source, start, limit in
                guard await isCurrent() else { throw CancellationError() }
                guard case let .library(kind) = source.feed, let libraryID = source.libraryID,
                      let owner = eligible.first(where: source.matches),
                      let provider = owner.provider as? any MediaTagProviding else { throw AppError.notFound }
                let page = try await provider.taggedPage(tag, in: libraryID, kind: kind, start: start, limit: limit)
                guard await isCurrent() else { throw CancellationError() }
                let items = try page.items.compactMap { item -> MediaItem? in
                    try Task.checkCancellation()
                    let accountID = owner.account.id
                    guard !item.id.isEmpty, item.sourceAccountID == nil || item.sourceAccountID == accountID,
                          item.libraryID == nil || item.libraryID == libraryID else { return nil }
                    let card = item.taggingSource(accountID).taggingLibrary(libraryID)
                    if card.kind == subject.kind {
                        if card.id == subject.id, accountID == subject.sourceAccountID { return nil }
                        let sameServerItem = card.id == subject.id && subjectServer != nil && servers[accountID]?.serverID == subjectServer
                        let possibleCopy = sameServerItem || alternateIDs.contains("\(accountID):\(card.id)")
                            || !subjectIdentities.isDisjoint(with: MediaItemIdentity.identities(for: card))
                        if possibleCopy, !MediaItemMerger.plausiblyContradicts(subject, card) { return nil }
                    }
                    return card
                }
                return HomeRowPage(items: items, nextOffset: page.nextOffset)
            }
            return (pager, eligible.compactMap { discovery.failures[$0.account.id] }.first)
        }
        return model
    }

    @ObservationIgnored package var rebuildForHistoryChange: (@MainActor () -> HomeRowBrowseModel?)?

    package func refreshedForHistoryChange() -> HomeRowBrowseModel? {
        guard let fresh = rebuildForHistoryChange?() else { return nil }
        fresh.query = query
        return fresh
    }

    private nonisolated static func forEachPresentationKey(of item: MediaItem, _ visit: (String) -> Void) {
        visit(item.stablePresentationID)
        guard item.watchlistAliasID == nil, item.sourceAccountID != nil else { return }
        // A richer copy may become the primary when a merged Home row is expanded.
        for source in item.sources where source.kind == item.kind {
            visit("account:\(source.accountID):\(source.itemID)")
        }
    }

    package func page(start: Int, limit: Int) async throws -> HomeRowPage {
        guard start >= 0, limit > 0, start < Int.max - limit, isCurrent() else { throw AppError.notFound }
        let end = start + limit
        while items.count <= end && hasMore {
            try Task.checkCancellation()
            await load()
            if let error { throw error }
        }
        try Task.checkCancellation()
        guard isCurrent() else { throw AppError.notFound }
        return .init(items: Array(items.dropFirst(start).prefix(limit)), nextOffset: items.count > end || hasMore ? end : nil)
    }

    public func applyMutation(_ mutation: MediaItemMutation) async {
        guard isCurrent() else { invalidate(); return }
        if trackerOnly {
            guard let favorite = mutation.favorite else { return }
            mutations.append(.init(itemIDs: mutation.itemIDs, scopedItemIDs: mutation.scopedItemIDs, favorite: favorite))
        } else {
            mutations.append(mutation)
        }
        do {
            try await project(query: appliedQuery, generation: generation, isMutation: true)
        } catch is CancellationError {
            // A newer projection retains the mutation and owns publication.
        } catch {
            self.error = (error as? AppError) ?? .unknown("Home row could not be updated")
            PlozzLog.app.error("Home row mutation projection failed")
        }
    }

    /// Alternate ordering/filtering operates on the complete shelf, never just
    /// the first loaded page. Default server order remains incrementally loaded.
    public func load() async {
        guard isCurrent() else { invalidate(); return }
        generation += 1
        if loaders.isEmpty, let snapshot = liveSnapshot { groups = [snapshot] }
        isLoading = true
        error = nil
        let token = generation
        let requested = query
        let expanded = !requested.isDefault && expandedContentPager != nil
        if expanded != usesExpandedPager {
            usesExpandedPager = expanded
            hasMore = true
        }
        defer { if token == generation { isLoading = false } }
        do {
            if let discoverPager, contentPager == nil || !hasMore || !requested.isDefault {
                let (pager, failure) = try await discoverPager()
                try Task.checkCancellation()
                guard token == generation, isCurrent() else { throw CancellationError() }
                if !requested.isDefault, let failure { throw failure }
                if let failure, let contentPager, pager.sources == contentPager.sources, !hasMore {
                    throw failure
                }
                contentPager = pager
                if failure == nil { self.discoverPager = nil }
                discoveryError = failure
                hasMore = true
            }
            if !requested.isDefault {
                for index in loaders.indices {
                    guard let load = completeShelves[index] else { continue }
                    try Task.checkCancellation()
                    guard token == generation, isCurrent() else { throw CancellationError() }
                    let items = try await load()
                    try Task.checkCancellation()
                    guard token == generation, isCurrent() else { throw CancellationError() }
                    var seen = Set<String>()
                    groups[index] = items.filter { seen.insert($0.stablePresentationID).inserted }
                    offsets[index] = nil
                    hasMore = offsets.contains { $0 != nil }
                    completeShelves[index] = nil
                }
            }
            // An empty inventory window is not a visible page. Keep the opening
            // placeholder mounted instead of relying on a footer appearance to resume.
            let scansInventory = contentPager?.filtersInventory == true
                || contentPager?.sources.contains(where: \.isMDBList) == true
            repeat {
                if hasMore { try await appendPage(generation: token, complete: !requested.isDefault) }
                try Task.checkCancellation()
                guard token == generation, isCurrent() else { throw CancellationError() }
            } while hasMore && error == nil && (!requested.isDefault
                || (scansInventory && groups.allSatisfy(\.isEmpty)))
            if !requested.isDefault, let error { throw error }
            try await project(query: requested, generation: token)
            appliedQuery = requested
            // Finish paging reachable libraries before offering to rediscover a missing server.
            if let discoveryError, !hasMore {
                error = discoveryError
            }
        } catch {
            guard token == generation else { return }
            if !isCurrent() { invalidate(); return }
            if error is CancellationError || (error as? AppError) == .cancelled { return }
            self.error = (error as? AppError) ?? .unknown("Home row could not be loaded")
            PlozzLog.app.error("Home row browse failed: \(HandoffDiagnostics.errorCode(self.error ?? .invalidResponse))")
        }
    }

    private func project(query: HomeRowBrowseQuery, generation token: Int, isMutation: Bool = false) async throws {
        let merge = merge
        let watchlistDates = watchlistDates
        let preservesNextUp = preservesNextUpSuggestions
        let positions = previewPositions
        while true {
            let preview = isMutation ? openingPreview : nil
            let groups = preview.map { [$0] } ?? self.groups
            let mutations = mutations
            let projection = Task.detached {
                try Task.checkCancellation()
                let updated = try mutations.isEmpty ? groups : groups.map { group in
                    try group.enumerated().compactMap { index, item -> MediaItem? in
                        if index.isMultiple(of: 256) { try Task.checkCancellation() }
                        var card = item
                        var dismissed = false
                        // A fresh server play supersedes the dismissal and earlier
                        // local watch updates, but not independent favorite changes.
                        let supersededThrough = preservesNextUp && item.lastPlayedAt != nil
                            ? mutations.lastIndex { $0.canUpdateHistory(of: item) && $0.historyDismissal?.includes(item) == false && $0.targets(item) }
                            : nil
                        for (offset, mutation) in mutations.enumerated() {
                            if supersededThrough.map({ offset <= $0 }) == true || (preservesNextUp && !mutation.canUpdateHistory(of: card)) {
                                if let favorite = mutation.favorite {
                                    card = MediaItemMutation(itemIDs: mutation.itemIDs, scopedItemIDs: mutation.scopedItemIDs,
                                                             favorite: favorite).applied(to: card)
                                }
                                continue
                            }
                            if preservesNextUp, mutation.targets(card) {
                                if mutation.dismissesWatchHistory {
                                    dismissed = true
                                } else if let position = mutation.resumePosition, position > 0,
                                          !ContinueWatchingPolicy.isBriefResume(position, duration: card.runtime) {
                                    dismissed = false
                                }
                                if mutation.preservesNextUp(card) { continue }
                            }
                            card = mutation.applied(to: card)
                        }
                        return dismissed ? nil : card
                    }
                }
                var all = merge(updated)
                try Task.checkCancellation()
                if query.sort == nil, !positions.isEmpty {
                    // Keep the rail's order, but use only current, admitted cards and their fresh metadata.
                    var prefix: [(Int, MediaItem)] = []
                    all.removeAll { item in
                        var rank: Int?
                        Self.forEachPresentationKey(of: item) { key in
                            if let index = positions[key] { rank = min(index, rank ?? index) }
                        }
                        guard let rank else { return false }
                        prefix.append((rank, item))
                        return true
                    }
                    all.insert(contentsOf: prefix.sorted { $0.0 < $1.0 }.map(\.1), at: 0)
                }
                return try query.applying(
                    to: all, watchlistDates: watchlistDates, checkCancellation: Task.checkCancellation
                )
            }
            let result = try await withTaskCancellationHandler {
                try await projection.value
            } onCancel: { projection.cancel() }
            try Task.checkCancellation()
            guard isCurrent() else { invalidate(); throw CancellationError() }
            guard token == generation else { throw CancellationError() }
            guard !isMutation || appliedQuery == query else { throw CancellationError() }
            guard preview == nil || openingPreview != nil else { continue }
            guard mutations.count == self.mutations.count else { continue }
            items = result
            if !isMutation { openingPreview = nil }
            return
        }
    }

    public func invalidate() {
        generation += 1
        discoverPager = nil
        openingPreview = nil
        completeShelves = [:]
        groups = []
        offsets = []
        items = []
        hasMore = false
        isLoading = false
        error = .notFound
    }

    private func appendPage(generation token: Int, complete: Bool = false) async throws {
        if let contentPager = usesExpandedPager ? expandedContentPager : contentPager {
            let result = complete ? try await contentPager.loadAll()
                : try await contentPager.loadNext(limit: PageRequest.defaultLimit)
            try Task.checkCancellation()
            guard token == generation, isCurrent() else { throw CancellationError() }
            groups = [result.items]
            hasMore = result.hasMore
            error = contentPager.sources.compactMap { result.failures[$0.id] }.first
            if error != nil { PlozzLog.app.error("Some custom Home row sources could not be loaded") }
            return
        }
        var nextGroups = groups
        var nextOffsets = offsets
        for index in loaders.indices {
            guard let start = offsets[index] else { continue }
            try Task.checkCancellation()
            guard token == generation, isCurrent() else { throw CancellationError() }
            let page = try await loaders[index](start, PageRequest.defaultLimit)
            try Task.checkCancellation()
            guard token == generation, isCurrent() else { throw CancellationError() }
            guard page.nextOffset.map({ $0 > start }) ?? true else { throw AppError.invalidResponse }
            var seen = Set(nextGroups[index].map(\.stablePresentationID))
            let fresh = page.items.filter { seen.insert($0.stablePresentationID).inserted }
            if !page.items.isEmpty && fresh.isEmpty && page.nextOffset != nil {
                throw AppError.invalidResponse
            }
            nextGroups[index] += fresh
            nextOffsets[index] = page.nextOffset
        }
        groups = nextGroups
        offsets = nextOffsets
        hasMore = nextOffsets.contains { $0 != nil }
    }
}
