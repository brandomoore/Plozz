import Foundation
import CoreModels

class FakeMediaProvider: MediaProvider, InteractiveBrowseActivityReporting,
    SupplementalStreamFactsProviding, @unchecked Sendable {
    let kind: ProviderKind
    let session: UserSession
    var trackerWatchHistory: TrackerWatchHistory?
    var playbackInventoryRequiresEnrichment = false
    var playbackItemHandler: (@Sendable (String) async throws -> MediaItem)?

    private let stateLock = NSLock()
    private func withLock<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    var allItems: [MediaItem]
    var alphabetEntries: [LibraryLetterIndexEntry] = []
    var alphabetError: AppError?
    var alphabetJump: (@Sendable (String) async throws -> Int?)?

    func letterIndex(in containerID: String, kind: MediaItemKind,
                     sort: CoreModels.SortDescriptor) async throws -> [LibraryLetterIndexEntry] {
        if let alphabetError { throw alphabetError }
        return alphabetEntries
    }

    func letterPosition(in containerID: String, kind: MediaItemKind, letter: String,
                        sort: CoreModels.SortDescriptor) async throws -> Int? {
        if let alphabetJump { return try await alphabetJump(letter) }
        return alphabetEntries.first { $0.letter == letter }?.startIndex
    }
    var childrenByParent: [String: [MediaItem]]?
    var seasonEpisodeHandler: (@Sendable (String, String) async throws -> [MediaItem])?
    var childrenResponsesByParent: [String: [[MediaItem]]]?
    var childrenFailuresByParent: [String: Set<Int>]?
    private var _childrenCallCount: [String: Int] = [:]
    var childrenCallCount: [String: Int] { withLock { _childrenCallCount } }
    private var _itemCallCounts: [String: Int] = [:]
    var itemCallCounts: [String: Int] { withLock { _itemCallCounts } }
    func itemCallCount(for id: String) -> Int { withLock { _itemCallCounts[id, default: 0] } }
    var trailersByItem: [String: [MediaItem]]?
    var trailersHandler: (@Sendable (String) async throws -> [MediaItem])?
    private var _trailerCallCount: [String: Int] = [:]
    var trailerCallCount: [String: Int] { withLock { _trailerCallCount } }
    var extrasByItem: [String: [MediaExtra]]?
    var extrasErrorsByItem: [String: AppError]?
    private var _extrasCallCount: [String: Int] = [:]
    var extrasCallCount: [String: Int] { withLock { _extrasCallCount } }
    var itemGate: [String: @Sendable () async -> Void]?
    var itemErrors: [String: AppError] = [:]
    var failAtStartIndex: Int?
    var alwaysFail = false
    private var _requestedPages: [PageRequest] = []
    var requestedPages: [PageRequest] { withLock { _requestedPages } }
    private var activePageRequests = 0
    private var maximumPageRequests = 0
    var maximumActivePageRequests: Int { withLock { maximumPageRequests } }
    private var _requestedKinds: [MediaItemKind] = []
    var requestedKinds: [MediaItemKind] { withLock { _requestedKinds } }
    private var _interactiveBrowseActivityCount = 0
    var interactiveBrowseActivityCount: Int { withLock { _interactiveBrowseActivityCount } }
    var onItemsRequest: (@Sendable (PageRequest) -> Void)?
    var pageHooks: [Int: @Sendable () async throws -> Void] = [:]
    var supplementalFactsByItem: [String: ProbedStreamFacts] = [:]
    var supplementalFactsGate: (@Sendable () async -> Void)?
    var librariesGate: (@Sendable () async -> Void)?
    var librariesError: AppError?
    var libraryItems: [MediaLibrary] = []
    var latestItems: [MediaItem] = []
    var containerGates: [String: @Sendable () async -> Void] = [:]
    var containerErrors: [String: AppError] = [:]
    var latestError: AppError?
    private var _supplementalProbeCount = 0
    var supplementalProbeCount: Int { withLock { _supplementalProbeCount } }

    func noteInteractiveBrowseActivity() async {
        withLock { _interactiveBrowseActivityCount += 1 }
    }

    func supplementalStreamFacts(for item: MediaItem) async -> ProbedStreamFacts? {
        withLock { _supplementalProbeCount += 1 }
        await supplementalFactsGate?()
        return supplementalFactsByItem[item.id]
    }
    private var _cancelledPageStartIndices: [Int] = []
    var cancelledPageStartIndices: [Int] { withLock { _cancelledPageStartIndices } }

    init(
        allItems: [MediaItem],
        kind: ProviderKind = .jellyfin,
        accountID: String = "s",
        serverName: String = "Home",
        userName: String = "Alice"
    ) {
        self.allItems = allItems
        self.kind = kind
        self.session = UserSession(
            server: MediaServer(
                id: accountID,
                name: serverName,
                baseURL: URL(string: "http://host:8096")!,
                provider: kind
            ),
            userID: "u1", userName: userName, deviceID: "d1", accessToken: "TOKEN"
        )
    }

    func libraries() async throws -> [MediaLibrary] {
        withLock { _librariesCallCount += 1 }
        await librariesGate?()
        if let librariesError { throw librariesError }
        return libraryItems
    }
    private var _librariesCallCount = 0
    var librariesCallCount: Int { withLock { _librariesCallCount } }
    var continueWatchingItems: [MediaItem] = []
    var nextUpItems: [MediaItem] = []
    var separatesHomeResume = false
    func homeContinueWatching(
        limit: Int, inLibraries libraryIDs: [String]?, separateNextUp: Bool
    ) async throws -> [MediaItem] {
        let items = try await continueWatching(limit: limit, inLibraries: libraryIDs)
        return separatesHomeResume && separateNextUp ? items.filter { ($0.resumePosition ?? 0) > 0 } : items
    }
    func homeNextUp(libraryID: String, limit: Int) async throws -> [MediaItem] {
        Array(nextUpItems.prefix(limit))
    }
    var continueWatchingGate: (@Sendable () async -> Void)?
    var continueWatchingError: AppError?
    func continueWatching(limit: Int) async throws -> [MediaItem] {
        await continueWatchingGate?()
        if let continueWatchingError { throw continueWatchingError }
        return Array(continueWatchingItems.prefix(limit))
    }
    var recommendationHubs: [LibrarySection] = []
    var recommendationHubError: AppError?
    func libraryHubs(libraryID: String, kind: MediaItemKind, limit: Int) async throws -> [LibrarySection] {
        if let recommendationHubError { throw recommendationHubError }
        return recommendationHubs
    }
    var latestGate: (@Sendable () async -> Void)?
    private var _latestLibraryIDs: [String]?
    var latestLibraryIDs: [String]? { withLock { _latestLibraryIDs } }
    func latest(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem] {
        withLock { _latestLibraryIDs = libraryIDs }
        return try await latest(limit: limit)
    }
    func latest(limit: Int) async throws -> [MediaItem] {
        await latestGate?()
        if let latestError { throw latestError }
        return Array(latestItems.prefix(limit))
    }
    func item(id: String) async throws -> MediaItem {
        withLock { _itemCallCounts[id, default: 0] += 1 }
        if let gate = itemGate?[id] {
            await gate()
        }
        if let error = itemErrors[id] { throw error }
        guard let item = allItems.first(where: { $0.id == id }) else { throw AppError.notFound }
        return item
    }
    func playbackItem(id: String) async throws -> MediaItem {
        if let playbackItemHandler { return try await playbackItemHandler(id) }
        return try await item(id: id)
    }
    var childrenGate: [String: @Sendable (Int) async -> Void]?

    func episodes(inSeason seasonID: String, ofSeries seriesID: String) async throws -> [MediaItem] {
        if let seasonEpisodeHandler { return try await seasonEpisodeHandler(seasonID, seriesID) }
        return try await children(of: seasonID)
    }

    func children(of itemID: String) async throws -> [MediaItem] {
        let callNumber = withLock {
            _childrenCallCount[itemID, default: 0] += 1
            return _childrenCallCount[itemID, default: 0]
        }
        let sequencedResponse = childrenResponsesByParent?[itemID].flatMap { responses in
            responses.isEmpty ? nil : responses[min(callNumber - 1, responses.count - 1)]
        }
        if let gate = childrenGate?[itemID] {
            await gate(callNumber)
        }
        if childrenFailuresByParent?[itemID]?.contains(callNumber) == true {
            throw AppError.serverUnreachable
        }
        if let sequencedResponse {
            return sequencedResponse
        }
        if let childrenByParent {
            return childrenByParent[itemID] ?? []
        }
        return allItems
    }

    func trailers(for itemID: String) async throws -> [MediaItem] {
        withLock { _trailerCallCount[itemID, default: 0] += 1 }
        if let trailersHandler { return try await trailersHandler(itemID) }
        guard let trailersByItem else { return [] }
        return trailersByItem[itemID] ?? []
    }

    func extras(for itemID: String) async throws -> [MediaExtra] {
        withLock { _extrasCallCount[itemID, default: 0] += 1 }
        if let error = extrasErrorsByItem?[itemID] {
            throw error
        }
        guard let extrasByItem else { return [] }
        return extrasByItem[itemID] ?? []
    }

    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        withLock {
            _requestedPages.append(page)
            _requestedKinds.append(kind)
            activePageRequests += 1
            maximumPageRequests = max(maximumPageRequests, activePageRequests)
        }
        defer { withLock { activePageRequests -= 1 } }
        if alwaysFail { throw AppError.serverUnreachable }
        await containerGates[containerID]?()
        if let error = containerErrors[containerID] { throw error }
        onItemsRequest?(page)
        do {
            if let hook = pageHooks[page.startIndex] {
                try await hook()
            }
        } catch is CancellationError {
            withLock { _cancelledPageStartIndices.append(page.startIndex) }
            throw CancellationError()
        }
        let shouldFail: Bool = withLock {
            if let failAt = failAtStartIndex, failAt == page.startIndex {
                failAtStartIndex = nil
                return true
            }
            return false
        }
        if shouldFail { throw AppError.serverUnreachable }
        let start = min(page.startIndex, allItems.count)
        let end = min(start + page.limit, allItems.count)
        return MediaPage(
            items: Array(allItems[start..<end]),
            startIndex: page.startIndex,
            totalCount: allItems.count
        )
    }

    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }

    var localityOverride: SourceLocality?
    var connectionLocality: SourceLocality {
        localityOverride ?? SourceLocalityClassifier.classify(url: session.server.baseURL)
    }

    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

func makeItems(_ count: Int) -> [MediaItem] {
    (0..<count).map { MediaItem(id: "i\($0)", title: "Item \($0)", kind: .movie) }
}
