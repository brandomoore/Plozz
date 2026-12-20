import CoreModels
import CoreNetworking
@testable import FeatureHomeCore
import Foundation
import MetadataKit
import ProviderJellyfin
import ProviderPlex
import ProviderSilo
import XCTest
@testable import AppRuntime
@testable import TestSupportPerformance

private actor LiveQueryPages {
    private(set) var requests = 0
    private(set) var populated = Set<HomeContentSource.ID>()

    func load(
        _ session: HomeContentPageLoader.Session, source: HomeContentSource, start: Int, limit: Int
    ) async throws -> HomeRowPage {
        requests += 1
        guard requests <= 600 else { throw AppError.invalidResponse }
        do {
            let page = try await session.load(source, start: start, limit: limit)
            if !page.items.isEmpty { populated.insert(source.id) }
            return page
        } catch {
            XCTFail("Live page request failed at offset \(start), limit \(limit): \(type(of: error))")
            throw error
        }
    }
}

private actor LiveRecommendationHTTP: HTTPClient {
    private let client = URLSessionHTTPClient()
    private(set) var count = 0

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        if endpoint.path.hasSuffix("/Movies/Recommendations") { count += 1 }
        return try await client.send(endpoint, baseURL: baseURL)
    }
}

private actor LiveRowReads: HTTPClient {
    private let client = URLSessionHTTPClient()
    private(set) var requests = 0

    @MainActor
    func checking<T>(_ stage: String, _ read: () async throws -> T) async rethrows -> T {
        do {
            return try await read()
        } catch let error as AppError {
            let count = await requests
            XCTFail("\(stage) failed at client request count \(count)")
            throw error
        }
    }

    func sendRaw(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        requests += 1
        guard requests <= 600, endpoint.method == .get, endpoint.body == nil else {
            XCTFail("Live row sample exceeded its read-only request budget")
            throw AppError.invalidResponse
        }
        let ordinal = requests
        let result = try await client.sendRaw(endpoint, baseURL: baseURL)
        if !(200..<300).contains(result.1.statusCode) {
            print("Live row read \(ordinal) returned HTTP \(result.1.statusCode)")
        }
        return result
    }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let result = try await sendRaw(endpoint, baseURL: baseURL)
        try result.1.validateSuccessStatus()
        return result
    }
}

/// Experiment only: change Plex list transport, not production provider defaults.
private actor LiveInventoryHTTP: HTTPClient {
    private struct RequestTiming: Encodable {
        let category: String
        let start: Int?
        let limit: Int?
        let began: Double
        let duration: Double
        let bytes: Int
        let succeeded: Bool
    }

    let deferred: Bool
    private let client = URLSessionHTTPClient()
    private(set) var requests = 0
    private(set) var bytes = 0
    private let origin = ProcessInfo.processInfo.systemUptime
    private var timings: [RequestTiming] = []

    init(deferred: Bool) { self.deferred = deferred }

    func timingData() throws -> Data { try JSONEncoder().encode(timings) }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        var endpoint = endpoint
        let isPlex = endpoint.headers["X-Plex-Token"] != nil
        let isInventory = endpoint.path.hasPrefix("/library/sections/") && endpoint.path.hasSuffix("/all")
        if deferred && isPlex && isInventory {
            endpoint.queryItems.removeAll {
                ["includeElements", "includeOptionalElements"].contains($0.name) && $0.value == "Stream"
            }
        }
        requests += 1
        guard requests <= 600 else { throw AppError.invalidResponse }
        let category = !isPlex ? "other-provider" : isInventory
            ? "plex-library-\(endpoint.queryItems.first { $0.name == "type" }?.value ?? "unspecified")"
            : endpoint.path.hasPrefix("/library/collections/") ? "plex-collection"
            : endpoint.path.hasPrefix("/playlists/") ? "plex-playlist" : "plex-other"
        let start = endpoint.queryItems.first { $0.name == "X-Plex-Container-Start" }?.value.flatMap(Int.init)
        let limit = endpoint.queryItems.first { $0.name == "X-Plex-Container-Size" }?.value.flatMap(Int.init)
        let began = ProcessInfo.processInfo.systemUptime
        do {
            let result = try await client.send(endpoint, baseURL: baseURL)
            bytes += result.0.count
            timings.append(.init(category: category, start: start, limit: limit,
                                 began: began - origin, duration: ProcessInfo.processInfo.systemUptime - began,
                                 bytes: result.0.count, succeeded: true))
            return result
        } catch {
            timings.append(.init(category: category, start: start, limit: limit,
                                 began: began - origin, duration: ProcessInfo.processInfo.systemUptime - began,
                                 bytes: 0, succeeded: false))
            throw error
        }
    }
}

private actor LiveInventoryProjection {
    private var inventory: [MediaItem]
    private var groups: [HomeContentSource: [MediaItem]]
    private let sources: [HomeContentSource]
    private let serverInfo: [String: SourceServerInfo]
    private let plex: (any LibraryItemBatchProviding)?
    private let plexAccountID: String?
    private let playableInventoryIDs: Set<String>
    private var hydrated = Set<String>()

    init(snapshot: HomeContentPager.Snapshot, sources: [HomeContentSource],
         accounts: [ResolvedAccount], deferred: Bool) {
        inventory = snapshot.items
        groups = snapshot.groups
        self.sources = sources
        serverInfo = accounts.sourceServerInfo()
        let account = deferred ? accounts.first { $0.provider.kind == .plex } : nil
        plex = account?.provider as? any LibraryItemBatchProviding
        plexAccountID = account?.account.id
        playableInventoryIDs = Set(snapshot.groups.flatMap { source, items -> [String] in
            guard case .library = source.feed, source.accountID == account?.account.id else { return [] }
            return items.filter { $0.kind == .movie || $0.kind == .episode }.map(\.id)
        })
    }

    func orderedIDs(_ query: HomeContentQuery) -> [String] {
        query.applying(to: inventory).map(\.stablePresentationID)
    }

    func page(_ query: HomeContentQuery, start: Int = 0, limit: Int = 20) async throws -> [MediaItem] {
        let ordered = query.applying(to: inventory)
        guard let plex, let plexAccountID else {
            return Array(ordered.dropFirst(start).prefix(limit))
        }
        let window = ordered.dropFirst(start).prefix(limit)
        let ids = Set(window.flatMap { item in
            item.sources.filter { $0.accountID == plexAccountID }.map(\.itemID)
                + (item.sourceAccountID == plexAccountID ? [item.id] : [])
        }).intersection(playableInventoryIDs).subtracting(hydrated).sorted()
        if !ids.isEmpty {
            let limiter = ConcurrencyLimiter(limit: 3)
            let details = try await withThrowingTaskGroup(of: [MediaItem].self) { tasks in
                for start in stride(from: 0, to: ids.count, by: 50) {
                    let chunk = Array(ids.dropFirst(start).prefix(50))
                    tasks.addTask {
                        try await limiter.runUnlessCancelled { try await plex.libraryItems(ids: chunk) }
                    }
                }
                var result: [MediaItem] = []
                for try await batch in tasks { result += batch }
                return result
            }
            guard Set(details.map(\.id)) == Set(ids), details.count == ids.count else {
                throw AppError.invalidResponse
            }
            let byID = Dictionary(uniqueKeysWithValues: details.map { ($0.id, $0) })
            for source in sources {
                guard case .library = source.feed, source.accountID == plexAccountID else { continue }
                groups[source] = (groups[source] ?? []).map { original in
                    guard original.sourceAccountID == plexAccountID, let detail = byID[original.id] else {
                        return original
                    }
                    var item = original
                    item.mediaInfo = detail.mediaInfo
                    item.versions = detail.versions
                    return item
                }
            }
            hydrated.formUnion(ids)
            let interleaved = HomeContentPager.interleave(sources.map { groups[$0] ?? [] })
            inventory = MediaItemMerger.merge(interleaved, serverInfo: { serverInfo[$0] })
        }
        try Task.checkCancellation()
        return Array(query.applying(to: inventory).dropFirst(start).prefix(limit))
    }
}

/// Read-only production-provider checks using a private, ephemeral credential broker.
final class LiveHomeContentTests: XCTestCase {
    @MainActor func testLiveJellyfinViewAll() async throws { try await verifyViewAll(.jellyfin) }
    @MainActor func testLiveEmbyViewAll() async throws { try await verifyViewAll(.emby) }
    @MainActor func testLivePlexViewAll() async throws { try await verifyViewAll(.plex) }
    @MainActor func testLiveSiloViewAll() async throws { try await verifyViewAll(.silo) }

    @MainActor
    func testLiveMixedViewAllKeepsBothProviderInventories() async throws {
        let http = LiveRowReads()
        var accounts: [ResolvedAccount] = []
        var libraries: [AggregatedLibrary] = []
        var groups: [[MediaItem]] = []
        var hidden: Set<String> = []
        for kind in [ProviderKind.jellyfin, .plex] {
            let provider = try await provider(kind, http: http, brokerKey: "PLOZZ_LIVE_VIEW_ALL_BROKER")
            let accountID = "live-\(kind.rawValue)"
            accounts.append(.init(account: .init(id: accountID, from: provider.session), provider: provider))
            let inventory = try await provider.libraries()
            let (tv, _) = try await sampleTVShelf(inventory, provider: provider)
            libraries += inventory.map { .init(accountID: accountID, accountName: "Viewer", serverName: "Server",
                                               providerKind: kind, library: $0) }
            hidden.formUnion(inventory.filter { $0.id != tv.id }.map { "\(accountID):\($0.id)" })
            let items: [MediaItem]
            if let native = provider as? any HomeLatestSnapshotProviding {
                items = try await native.latestSnapshot(inLibraries: [tv.id])
            } else {
                var paged: [MediaItem] = []
                var offset: Int? = 0
                while let start = offset {
                    guard start < 20_000 else { throw AppError.invalidResponse }
                    let page = try await provider.homeRowPage(.latest(libraryIDs: [tv.id]), startIndex: start, limit: 60)
                    guard page.nextOffset.map({ $0 > start }) ?? true else { throw AppError.invalidResponse }
                    paged += page.items.filter { $0.libraryID == tv.id }
                    offset = page.nextOffset
                }
                items = paged
            }
            XCTAssertFalse(items.isEmpty)
            groups.append(items.map { $0.taggingSource(accountID) })
        }
        let info = accounts.sourceServerInfo()
        let native = MediaItemMerger.merge(HomeAggregator.interleave(groups), serverInfo: { info[$0] })
        XCTAssertTrue(native.contains(where: \.hasMultipleSources), "The mixed-server fixture must exercise actual shared titles")
        let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.recentlyAdded) })
        var visibility = HomeLibraryVisibility(rowCustomization: .init(defaults: .custom, order: [choice.id], shown: [choice.id]))
        visibility.disabledKeys = hidden
        visibility.hideWatchedRecentlyAdded = false
        let model = HomeRowBrowseFactory.make(
            .init(choice: choice, source: .home(.init(kind: .recentlyAdded, items: Array(native.prefix(20))))),
            accounts: accounts, visibility: visibility, libraries: libraries, isCurrent: { true }
        )
        await model.load()
        XCTAssertNil(model.error)
        model.query.sort = .init(field: .name, direction: .ascending)
        await model.load()
        let sorted = await http.requests
        for direction in [SortDirection.ascending, .descending] {
            model.query.sort = .init(field: .name, direction: direction)
            await model.load()
            XCTAssertNil(model.error)
            XCTAssertFalse(model.hasMore)
            XCTAssertTrue(model.items.map(\.stablePresentationID) == model.query.applying(to: native).map(\.stablePresentationID))
        }
        model.query = .init()
        await model.load()
        XCTAssertTrue(model.items.map(\.stablePresentationID) == native.map(\.stablePresentationID))
        let last = await http.requests
        XCTAssertEqual(last, sorted)
        print("Live View All: mixed Jellyfin/Plex cards=\(native.count) shared=\(native.filter(\.hasMultipleSources).count) warmGETs=\(last-sorted)")
    }

    @MainActor
    private func verifyViewAll(_ kind: ProviderKind) async throws {
        let http = LiveRowReads()
        let provider = try await provider(kind, http: http, brokerKey: "PLOZZ_LIVE_VIEW_ALL_BROKER")
        let accountID = "live-\(kind.rawValue)"
        let account = ResolvedAccount(account: .init(id: accountID, from: provider.session), provider: provider)
        let libraries = try await provider.libraries()
        let (tv, preview) = try await sampleTVShelf(libraries, provider: provider)
        let library = AggregatedLibrary(accountID: accountID, accountName: "Viewer", serverName: "Server",
                                        providerKind: kind, library: tv)
        let shelf = LibrarySection(id: "recentlyAdded", title: "Latest", items: preview.items.map { $0.taggingSource(accountID) })
        let libraryRow = HomePresentationRow(choice: HomeRowChoice(section: shelf, library: library),
                                             source: .library(.init(section: shelf, isLoading: false, failure: nil)))
        let native: [MediaItem]
        if kind.usesMediaBrowserAPI {
            let page = try await provider.libraryRecentlyAddedPage(in: tv.id, kind: .series, startIndex: 0, limit: 6_000)
            XCTAssertNil(page.nextOffset, "The reference shelf must fit in the bounded native request")
            native = page.items
        } else {
            native = try await readReference { start in
                try await provider.libraryRecentlyAddedPage(in: tv.id, kind: .series, startIndex: start, limit: 60)
            }
        }
        try await check(libraryRow, native: native, grouped: kind.usesMediaBrowserAPI, label: "library")

        let layout = try await provider.serverHomeLayout()
        let sections = try XCTUnwrap(layout).sections.filter { $0.kind == .recentlyAdded }
        let section = try XCTUnwrap(sections.first { $0.libraryID == tv.id } ?? sections.first)
        let result = await provider.serverHomeContent(sections: [section], limit: 20, excludingLibraryIDs: [])
        let content = try XCTUnwrap(result[section.id]).get()
        let definition = HomeServerRowDefinition(accountID: accountID, serverName: "Server", providerKind: kind, section: section)
        let serverRow = HomeServerRow(definition: definition, items: content.items.map { $0.taggingSource(accountID) },
                                      browseID: content.browseID)
        let feed = HomeRowFeed.server(section, excludedLibraryIDs: [], anchorIDs: content.items.map(\.id), browseID: content.browseID)
        let web = kind.usesMediaBrowserAPI && section.id.hasPrefix("web:") && section.libraryID != nil
        let reference: [MediaItem]
        if web, section.libraryID == tv.id {
            reference = native
        } else {
            reference = try await readReference { try await provider.homeRowPage(feed, startIndex: $0, limit: 60) }
        }
        try await check(.init(choice: .init(serverRow: definition), source: .library(serverRow.row)),
                        native: reference, grouped: web, label: "server")

        func readReference(_ page: (Int) async throws -> HomeRowPage) async throws -> [MediaItem] {
            var items: [MediaItem] = []
            var offset = 0
            for _ in 0..<100 {
                let result = try await page(offset)
                items += result.items
                guard let next = result.nextOffset else { return items }
                guard next > offset else { throw AppError.invalidResponse }
                offset = next
            }
            throw AppError.invalidResponse
        }

        func check(_ row: HomePresentationRow, native: [MediaItem], grouped: Bool, label: String) async throws {
            var visibility = HomeLibraryVisibility(rowCustomization: .init(
                defaults: .custom, order: [row.id], shown: [row.id], serverRows: row.choice.serverRow.map { [$0] } ?? []
            ))
            visibility.hideWatchedRecentlyAdded = false
            let model = HomeRowBrowseFactory.make(row, accounts: [account], visibility: visibility, isCurrent: { true })
            let rail = model.items.map(\.id)
            XCTAssertFalse(rail.isEmpty, "A live preview is required")
            let start = await http.requests
            await model.load()
            XCTAssertNil(model.error)
            let opening = model.items.map(\.id)
            let present = Set(opening)
            XCTAssertTrue(opening.starts(with: rail.filter(present.contains)), "Opening reordered the visible rail")
            XCTAssertLessThanOrEqual(opening.count, PageRequest.defaultLimit)
            let opened = await http.requests
            model.query.sort = .init(field: .name, direction: .ascending)
            await model.load()
            let sorted = await http.requests
            if grouped { XCTAssertEqual(sorted - opened, 2, "Expected count hint and one terminal Latest response") }
            let ids = Set(native.map(\.id))
            XCTAssertFalse(ids.isEmpty)
            for direction in [SortDirection.ascending, .descending] {
                model.query.sort = .init(field: .name, direction: direction)
                await model.load()
                XCTAssertNil(model.error)
                XCTAssertFalse(model.hasMore)
                XCTAssertTrue(model.items.map(\.id) == model.query.applying(to: native).map(\.id),
                              "Sorted grid must match the complete native shelf")
                XCTAssertTrue(model.items.allSatisfy { $0.sourceAccountID == accountID })
            }
            model.query = .init()
            await model.load()
            let previewIDs = Set(rail)
            let expected = rail.filter(ids.contains) + native.map(\.id).filter { !previewIDs.contains($0) }
            XCTAssertTrue(model.items.map(\.id) == expected, "Source order must restore the rail followed by native order")
            let end = await http.requests
            XCTAssertEqual(end, sorted, "Changing direction or restoring source order must not fetch again")
            print("Live View All: provider=\(kind.rawValue) path=\(label) preview=\(rail.count) cards=\(ids.count) openingGETs=\(opened-start) sortGETs=\(sorted-opened) warmGETs=\(end-sorted)")
        }
    }

    private func sampleTVShelf(
        _ libraries: [MediaLibrary], provider: any MediaProvider
    ) async throws -> (MediaLibrary, HomeRowPage) {
        for library in libraries.filter({ $0.kind == .series }).prefix(4) {
            let preview = try await provider.libraryRecentlyAddedPage(in: library.id, kind: .series, startIndex: 0, limit: 20)
            if preview.items.count == 20 { return (library, preview) }
        }
        XCTFail("No populated 20-card TV shelf among the first four authorized TV libraries")
        throw AppError.notFound
    }

    @MainActor
    func testPerformanceJellyfinShowcaseSeries() async throws {
        try PerformanceProbe.requireEnabled()
        let discovery = try await provider(.jellyfin)
        let libraries = try await discovery.libraries()
        let shows = try XCTUnwrap(libraries.first { $0.kind == .series })
        let page = try await discovery.items(in: shows.id, kind: .series, page: .init(limit: 1))
        let accountID = discovery.session.server.id
        let show = try XCTUnwrap(page.items.first { $0.kind == .series }).taggingSource(accountID)
        let batch = [show]
        var oldFirst = false
        try await PerformanceProbe.measure(self, scenario: "showcase-series-live-jellyfin") {
            func run(fixed: Bool) async throws -> (calls: Int, bytes: Int, micros: Int, presented: MediaItem) {
                let http = ShowcaseReads()
                let provider = JellyfinProvider(session: discovery.session, accountID: accountID,
                                                http: http, interactiveHTTP: http, addressProbe: http)
                let account = ResolvedAccount(account: .init(id: accountID, from: provider.session), provider: provider)
                let enricher = HeroMetadataEnricher(accounts: [account], targetSelector: { $0 })
                let started = ContinuousClock.now
                let output: [MediaItem]
                if fixed {
                    output = await HeroMetadataEnricher.withShowcasePresentations(batch) { await enricher.enrich(batch) }
                } else {
                    // This is the pinning behavior used by Showcase before #472, in the same binary.
                    output = await HeroMetadataEnricher.withPinnedSeries({ batch }) { await enricher.enrich(batch) }
                }
                let micros = Self.nanoseconds(started.duration(to: .now)) / 1_000
                guard output.count == 1, let presented = output.first, presented.kind == .series,
                      presented.id == show.id else { throw AppError.invalidResponse }
                let counts = try await http.result()
                return (counts.calls, counts.bytes, micros, presented)
            }
            oldFirst.toggle()
            let first = try await run(fixed: !oldFirst)
            let second = try await run(fixed: oldFirst)
            let (old, new) = oldFirst ? (first, second) : (second, first)
            XCTAssertTrue(old.presented == new.presented, "Both paths must preserve the same presentation.")
            XCTAssertGreaterThan(old.calls, new.calls)
            XCTAssertGreaterThan(new.calls, 0)
            return ["priorCalls": old.calls, "fixedCalls": new.calls,
                    "priorBytes": old.bytes, "fixedBytes": new.bytes,
                    "priorMicroseconds": old.micros, "fixedMicroseconds": new.micros]
        }
    }

    private actor ShowcaseReads: HTTPClient {
        private let session: URLSession
        private let client: URLSessionHTTPClient
        private var calls = 0, bytes = 0, failures = 0

        init() {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            session = URLSession(configuration: config)
            client = URLSessionHTTPClient(session: session)
        }

        deinit { session.invalidateAndCancel() }

        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            calls += 1
            do {
                guard calls <= 24, endpoint.method == .get, endpoint.body == nil else { throw AppError.invalidResponse }
                let result = try await client.send(endpoint, baseURL: baseURL)
                bytes += result.0.count
                return result
            } catch {
                failures += 1
                throw error
            }
        }

        func result() throws -> (calls: Int, bytes: Int) {
            guard failures == 0, bytes > 0 else { throw AppError.invalidResponse }
            return (calls, bytes)
        }
    }

    @MainActor
    func testPerformancePlexEagerInventory() async throws {
        try await measureInventoryTradeoff([.plex], scenario: "home-live-plex-eager-inventory", deferred: false)
    }

    @MainActor
    func testPerformancePlexDeferredInventory() async throws {
        try await measureInventoryTradeoff([.plex], scenario: "home-live-plex-deferred-inventory", deferred: true)
    }

    @MainActor
    func testPerformanceCombinedEagerInventory() async throws {
        try await measureInventoryTradeoff(
            [.plex, .jellyfin, .emby], scenario: "home-live-combined-eager-inventory", deferred: false
        )
    }

    @MainActor
    func testPerformanceCombinedDeferredInventory() async throws {
        try await measureInventoryTradeoff(
            [.plex, .jellyfin, .emby], scenario: "home-live-combined-deferred-inventory", deferred: true
        )
    }

    @MainActor
    private func measureInventoryTradeoff(
        _ kinds: [ProviderKind], scenario: String, deferred: Bool
    ) async throws {
        var verifyParity = true
        try await PerformanceProbe.measure(self, scenario: scenario) {
            let http = LiveInventoryHTTP(deferred: deferred)
            let (accounts, sources) = try await self.querySources(kinds, http: http)
            func pager(_ accounts: [ResolvedAccount]) -> HomeContentPager {
                let session = HomeContentPageLoader.Session(accounts: accounts, visibility: .default) { _ in
                    XCTFail("Inventory experiment must use actual server sources")
                    return []
                }
                return HomeContentPager(sources: sources, serverInfo: accounts.sourceServerInfo()) {
                    try await session.load($0, start: $1, limit: $2)
                }
            }
            let initial = HomeContentQuery(sort: .init(field: .name, direction: .descending))
            let start = ContinuousClock.now
            let snapshot = try await pager(accounts).loadAll()
            let projection = LiveInventoryProjection(
                snapshot: snapshot, sources: sources, accounts: accounts, deferred: deferred
            )
            let preview = try await projection.page(initial)
            let cold = Self.nanoseconds(start.duration(to: .now))
            XCTAssertEqual(preview.count, 20)
            XCTAssertTrue(snapshot.failures.isEmpty)
            XCTAssertFalse(snapshot.hasMore)
            let firstRequests = await http.requests
            let firstBytes = await http.bytes
            if verifyParity {
                let timing = XCTAttachment(data: try await http.timingData(), uniformTypeIdentifier: "public.json")
                timing.name = "\(scenario)-request-timing"
                timing.lifetime = .keepAlways
                self.add(timing)
            }

            var reference: [MediaItem]?
            if verifyParity {
                let (fullAccounts, fullSources) = try await self.querySources(kinds)
                XCTAssertEqual(sources.map(\.id), fullSources.map(\.id))
                reference = try await pager(fullAccounts).loadAll().items
                try Self.requireParity(preview, Array(initial.applying(to: reference ?? []).prefix(20)),
                                       stage: "First display")
            }
            let scrollStart = ContinuousClock.now
            var pages: [[MediaItem]] = []
            for offset in stride(from: 20, to: 200, by: 20) {
                pages.append(try await projection.page(initial, start: offset))
            }
            let scrolling = Self.nanoseconds(scrollStart.duration(to: .now))
            if let reference {
                try Self.requireParity(
                    pages.flatMap { $0 }, Array(initial.applying(to: reference).dropFirst(20).prefix(180)),
                    stage: "Scrolling"
                )
            }
            var sorts = 0
            var maximumSort = 0
            for field in HomeContentQuery.sortFields {
                for direction in [SortDirection.ascending, .descending] {
                    let query = HomeContentQuery(sort: .init(field: field, direction: direction))
                    let began = ContinuousClock.now
                    let page = try await projection.page(query)
                    let elapsed = Self.nanoseconds(began.duration(to: .now))
                    sorts += elapsed
                    maximumSort = max(maximumSort, elapsed)
                    if let reference {
                        let expected = query.applying(to: reference)
                        let ids = await projection.orderedIDs(query)
                        XCTAssertTrue(ids == expected.map(\.stablePresentationID))
                        try Self.requireParity(page, Array(expected.prefix(20)), stage: "Sorted cards")
                    }
                }
            }
            let replayStart = ContinuousClock.now
            let replay = try await projection.page(initial)
            let replayTime = Self.nanoseconds(replayStart.duration(to: .now))
            XCTAssertTrue(preview == replay)
            verifyParity = false
            return [
                "items": snapshot.items.count, "firstDisplayNanoseconds": cold,
                "next180CardsNanoseconds": scrolling, "eightSortsNanoseconds": sorts,
                "maximumSortNanoseconds": maximumSort, "cachedReplayNanoseconds": replayTime,
                "firstDisplayRequests": firstRequests, "firstDisplayBytes": firstBytes,
                "totalRequests": await http.requests, "totalBytes": await http.bytes,
            ]
        }
    }

    private static func requireParity(_ actual: [MediaItem], _ expected: [MediaItem], stage: String) throws {
        guard actual != expected else { return }
        var fields = Set<String>()
        func differences(_ lhs: Any?, _ rhs: Any?, path: String) {
            if let lhs = lhs as? [String: Any], let rhs = rhs as? [String: Any] {
                for key in Set(lhs.keys).union(rhs.keys) {
                    differences(lhs[key], rhs[key], path: path + "." + key)
                }
            } else if let lhs = lhs as? [Any], let rhs = rhs as? [Any], lhs.count == rhs.count {
                for index in lhs.indices { differences(lhs[index], rhs[index], path: path + ".[]") }
            } else if !NSDictionary(dictionary: ["value": lhs ?? NSNull()])
                .isEqual(to: ["value": rhs ?? NSNull()]) {
                fields.insert(path)
            }
        }
        for (lhs, rhs) in zip(actual, expected) where lhs != rhs {
            let left = try JSONSerialization.jsonObject(with: JSONEncoder().encode(lhs))
            let right = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rhs))
            differences(left, right, path: "item")
        }
        XCTFail("\(stage) metadata mismatch; fields: \(fields.sorted().joined(separator: ", ")); counts equal: \(actual.count == expected.count)")
        throw AppError.invalidResponse
    }

    private func querySources(
        _ kinds: [ProviderKind], http: any HTTPClient = URLSessionHTTPClient(), preferLargeSeriesLibrary: Bool = false
    ) async throws -> ([ResolvedAccount], [HomeContentSource]) {
        var accounts: [ResolvedAccount] = []
        var sources: [HomeContentSource] = []
        for kind in kinds {
            let provider = try await self.provider(kind, http: http)
            let account = ResolvedAccount(account: .init(id: "live-\(kind.rawValue)", from: provider.session),
                                          provider: provider)
            accounts.append(account)
            let libraries = try await provider.libraries()
            let movies = try XCTUnwrap(libraries.first { $0.kind == .movie && !$0.isMusic })
            let seriesLibraries = libraries.filter { $0.kind == .series && !$0.isMusic }
            var shows = try XCTUnwrap(seriesLibraries.first)
            if preferLargeSeriesLibrary, seriesLibraries.count > 1 {
                var largest = -1
                for library in seriesLibraries.prefix(8) {
                    let probe = try await provider.items(in: library.id, kind: .series, page: .init(limit: 1))
                    if probe.totalCount > largest { shows = library; largest = probe.totalCount }
                }
            }
            func source(_ feed: HomeContentSource.Feed, library: MediaLibrary) -> HomeContentSource {
                .init(feed: feed, accountID: account.account.id, serverUserID: provider.session.userID,
                      libraryID: library.id, title: "Internal query source")
            }
            sources += [source(.library(.movie), library: movies), source(.library(.series), library: shows)]
            if kind != .silo {
                let collections = try await provider.collections(in: movies.id, page: .init(limit: 2))
                let playlists = try await provider.videoPlaylists(in: movies.id, page: .init(limit: 2))
                XCTAssertEqual(collections.items.count, 2)
                XCTAssertEqual(playlists.items.count, 2)
                sources += collections.items.map { source(.collection($0.id), library: movies) }
                sources += playlists.items.map { source(.playlist($0.id), library: movies) }
            }
        }
        return (accounts, sources)
    }

    @MainActor
    func testPerformanceJellyfinSavedQueries() async throws {
        try await measureSavedQueries([.jellyfin], scenario: "home-live-jellyfin-queries")
    }

    @MainActor
    func testPerformanceEmbySavedQueries() async throws {
        try await measureSavedQueries([.emby], scenario: "home-live-emby-queries")
    }

    @MainActor
    func testPerformancePlexSavedQueries() async throws {
        try await measureSavedQueries([.plex], scenario: "home-live-plex-queries")
    }

    @MainActor
    func testPerformanceSiloSavedQueries() async throws {
        try await measureSavedQueries([.silo], scenario: "home-live-silo-queries")
    }

    @MainActor
    func testPerformanceCombinedSavedQueries() async throws {
        try await measureSavedQueries([.plex, .jellyfin, .emby], scenario: "home-live-combined-queries")
    }

    @MainActor
    func testPerformancePlexRowFilters() async throws { try await measureRowFilters(.plex) }

    @MainActor
    func testPerformanceJellyfinRowFilters() async throws { try await measureRowFilters(.jellyfin) }

    @MainActor
    func testPerformanceEmbyRowFilters() async throws { try await measureRowFilters(.emby) }

    @MainActor
    private func measureRowFilters(_ kind: ProviderKind) async throws {
        var verifiedPlexShelves = Set<HomeContentSource.ID>()
        try await PerformanceProbe.measure(self, scenario: "home-live-\(kind.rawValue)-row-filters") {
            let http = LiveRowReads()
            let (accounts, sources) = try await http.checking("\(kind) source discovery") {
                try await self.querySources([kind], http: http, preferLargeSeriesLibrary: true)
            }
            let account = try XCTUnwrap(accounts.first)
            var rows = sources.enumerated().map { ("source\($0.offset)", $0.element) }
            for source in sources {
                guard case let .library(media) = source.feed else { continue }
                let shelves: [LibraryHomeRowKind] = media == .series && kind.usesMediaBrowserAPI
                    ? [.recentlyAdded, .nextUp] : [.recentlyAdded]
                for shelf in shelves {
                    rows.append(("\(media.rawValue)-\(shelf.rawValue)", .init(
                        feed: .recommendation(sectionID: shelf.rawValue, kind: media),
                        accountID: source.accountID, serverUserID: source.serverUserID,
                        libraryID: source.libraryID, title: "Internal shelf"
                    )))
                }
            }
            rows.append(("globalRecent", .init(home: .recentlyAdded)))
            var counters = ["rows": rows.count, "queries": 0, "warmRequests": 0]
            for (name, source) in rows {
                func freshPager(expand: Bool) -> HomeContentPager {
                    let loader = HomeContentPageLoader.Session(accounts: accounts, visibility: .default, expandsRecentlyAdded: expand) { _ in
                        XCTFail("This live row must not substitute a Home snapshot")
                        return []
                    }
                    return HomeContentPager(sources: [source]) { try await loader.load($0, start: $1, limit: $2) }
                }
                let pager = freshPager(expand: true)
                let before = await http.requests
                let began = ContinuousClock.now
                let dateOrder = CoreModels.SortDescriptor(field: .dateAdded, direction: .descending)
                let cold = try await http.checking("\(kind) \(name) cold Date Added") {
                    try await pager.load(limit: 20, query: .init(sort: dateOrder))
                }
                counters[name + "ColdUs"] = Self.nanoseconds(began.duration(to: .now)) / 1_000
                let afterCold = await http.requests
                counters[name + "Requests"] = afterCold - before
                XCTAssertTrue(cold.failures.isEmpty && !cold.hasMore, "\(name): incomplete cold preview")
                let inventory = try await pager.loadAll().items
                let expectedCold = inventory.sorted { MediaItemSortOrder.isOrderedBefore($0, $1, sort: dateOrder) }
                XCTAssertTrue(cold.items.map(\.id) == expectedCold.map(\.id), "\(name): cold Date Added order")
                counters[name + "Items"] = inventory.count
                counters[name + "Dated"] = inventory.filter { $0.librarySortValues?.dateAdded != nil }.count
                if name != "series-nextUp" { XCTAssertFalse(inventory.isEmpty, "\(name): no live data") }
                // A wider request can regroup lone episodes into series on MediaBrowser servers.
                // Compare membership against one terminal native response, not our own paged inventory.
                if kind != .plex, case let .recommendation(id, media) = source.feed,
                   id == LibraryHomeRowKind.recentlyAdded.rawValue, let library = source.libraryID {
                    let reference = try await http.checking("\(kind) \(name) terminal native reference") {
                        try await account.provider.libraryRecentlyAddedPage(in: library, kind: media, startIndex: 0, limit: 6_000)
                    }
                    XCTAssertNil(reference.nextOffset, "\(name): native reference exceeded its bounded window")
                    XCTAssertTrue(inventory.map(\.id) == reference.items.map(\.id),
                                  "\(name): paged inventory (\(inventory.count)) differs from native shelf (\(reference.items.count))")
                } else if kind == .plex, source.recentLibrary != nil, verifiedPlexShelves.insert(source.id).inserted {
                    let reference = try await freshPager(expand: false).loadAll()
                    XCTAssertTrue(reference.items == inventory, "\(name): full metadata or order differs from native paging")
                }
                let priorWarm = await http.requests
                let sorts: [CoreModels.SortDescriptor?] = [nil] + HomeContentQuery.sortFields.flatMap { field in
                    [SortDirection.ascending, .descending].map { .init(field: field, direction: $0) }
                }
                for sort in sorts {
                    let ordered = sort.map { order in inventory.sorted { MediaItemSortOrder.isOrderedBefore($0, $1, sort: order) } } ?? inventory
                    for media in [WatchlistMediaFilter.all, .movies, .shows] {
                        for watch in [LibraryFilter.all, .unwatched, .inProgress] {
                            let expected = ordered.filter { item in
                                let isShow = [.series, .season, .episode].contains(item.kind)
                                let started = !item.isPlayed && ((item.resumePosition ?? 0) > 0 || (item.playedPercentage ?? 0) > 0)
                                return (media == .all || (media == .movies ? item.kind == .movie : isShow))
                                    && (watch == .all || (watch == .unwatched ? !(item.librarySortValues?.watched ?? item.isPlayed) : started))
                            }
                            let query = HomeContentQuery(sort: sort, media: media, filters: .init(filter: watch))
                            let start = ContinuousClock.now
                            let actual = try await pager.load(limit: 20, query: query)
                            let us = Self.nanoseconds(start.duration(to: .now)) / 1_000
                            let key = "\(media.rawValue)-\(watch.rawValue)MaxUs"
                            counters[key] = max(counters[key] ?? 0, us)
                            counters["queries", default: 0] += 1
                            XCTAssertTrue(actual.failures.isEmpty && actual.items.map(\.id) == expected.map(\.id),
                                          "\(name): \(media) \(watch) \(String(describing: sort))")
                        }
                    }
                }
                let afterWarm = await http.requests
                counters["warmRequests", default: 0] += afterWarm - priorWarm
                // Default global Recently Added reads the existing Home snapshot, not this server pager.
                if source.home == nil {
                    let bounded = freshPager(expand: false)
                    let start = ContinuousClock.now
                    let preview = try await http.checking("\(kind) \(name) default preview") {
                        try await bounded.load(limit: 20, query: .init())
                    }
                    counters[name + "DefaultUs"] = Self.nanoseconds(start.duration(to: .now)) / 1_000
                    counters[name + "DefaultRequests"] = await http.requests - afterWarm
                    XCTAssertTrue(preview.failures.isEmpty && preview.items.count <= 20, "\(name): default preview")
                    XCTAssertEqual(preview.items.isEmpty, inventory.isEmpty, "\(name): default preview population")
                    // A narrower native TV shelf may represent a series by a newly added episode.
                    if name != "series-recentlyAdded" {
                        XCTAssertTrue(preview.items.map(\.id) == inventory.prefix(20).map(\.id), "\(name): default order")
                    }
                }
            }
            XCTAssertEqual(counters["warmRequests"], 0)
            return counters
        }
    }

    @MainActor
    private func measureSavedQueries(_ kinds: [ProviderKind], scenario: String) async throws {
        var verifiedBatchParity = false
        try await PerformanceProbe.measure(self, scenario: scenario) {
            let (accounts, sources) = try await self.querySources(kinds)
            let session = HomeContentPageLoader.Session(accounts: accounts, visibility: .default) { _ in
                XCTFail("These live sources must not substitute synthetic Home snapshots")
                return []
            }
            let pages = LiveQueryPages()
            let pager = HomeContentPager(sources: sources, serverInfo: accounts.sourceServerInfo()) {
                try await pages.load(session, source: $0, start: $1, limit: $2)
            }
            let initialQuery = HomeContentQuery(sort: .init(field: .name, direction: .descending))
            let started = ContinuousClock.now
            let preview = try await pager.load(limit: 20, query: initialQuery)
            let cold = Self.nanoseconds(started.duration(to: .now))
            XCTAssertTrue(preview.failures.isEmpty)
            XCTAssertFalse(preview.hasMore, "Explicit sorting must complete membership")
            XCTAssertGreaterThan(preview.items.count, 20)
            let inventory = try await pager.loadAll().items
            if !verifiedBatchParity {
                let referencePages = LiveQueryPages()
                let reference = HomeContentPager(sources: sources, serverInfo: accounts.sourceServerInfo()) {
                    let page = try await referencePages.load(
                        session, source: $0, start: $1, limit: min($2, PageRequest.defaultLimit)
                    )
                    return .init(items: page.items, nextOffset: page.nextOffset)
                }
                let original: HomeContentPager.Snapshot
                do { original = try await reference.loadAll() }
                catch {
                    XCTFail("The 60-item reference inventory failed: \(type(of: error))")
                    throw error
                }
                XCTAssertTrue(inventory == original.items,
                              "Bulk requests must preserve every item and its complete presentation/playback metadata")
                if ProcessInfo.processInfo.environment["PLOZZ_LIVE_PAGE_ATTRIBUTION"] == "1" {
                    try await self.attachPageAttribution(session: session, sources: sources, scenario: scenario)
                }
                verifiedBatchParity = true
            }
            let dated = inventory.compactMap { $0.librarySortValues?.dateAdded }
            let released = inventory.compactMap(\.productionYear)
            let runtimes = inventory.compactMap(\.runtime)
            XCTAssertGreaterThan(Set(dated).count, 1, "Date Added must exercise real differing timestamps")
            XCTAssertGreaterThan(Set(released).count, 1, "Release ordering must exercise real differing years")
            XCTAssertGreaterThan(Set(runtimes).count, 1, "Runtime ordering must exercise real differing durations")
            let fetched = await pages.requests
            let populated = await pages.populated
            XCTAssertEqual(populated, Set(sources.map(\.id)), "Every selected live source must contribute actual data")
            XCTAssertEqual(Set(inventory.map(\.stablePresentationID)).count, inventory.count)
            let model = HomeRowBrowseModel(title: "Live query", contentPager: pager, query: initialQuery)
            await model.load()
            XCTAssertNil(model.error)
            XCTAssertTrue(model.items == preview.items, "Editor and opened grid must use the same ordering")

            var warm = 0
            var maximumGap = 0
            var ticks = 0
            let heartbeat = Task { @MainActor in
                var previous = ContinuousClock.now
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(2)) } catch { break }
                    let now = ContinuousClock.now
                    maximumGap = max(maximumGap, Self.nanoseconds(previous.duration(to: now)))
                    previous = now
                    ticks += 1
                }
            }
            defer { heartbeat.cancel() }
            for field in HomeContentQuery.sortFields {
                for direction in [SortDirection.ascending, .descending] {
                    let sort = SortDescriptor(field: field, direction: direction)
                    // The original comparator is an independent path from the cached-key index sort.
                    let expected = await Task.detached {
                        inventory.sorted { MediaItemSortOrder.isOrderedBefore($0, $1, sort: sort) }
                            .map(\.stablePresentationID)
                    }.value
                    model.query = .init(sort: sort)
                    let began = ContinuousClock.now
                    await model.load()
                    warm += Self.nanoseconds(began.duration(to: .now))
                    XCTAssertNil(model.error)
                    XCTAssertTrue(model.items.map(\.stablePresentationID) == expected,
                                  "Live order differs for \(field) \(direction)")
                }
            }
            for media in [WatchlistMediaFilter.movies, .shows] {
                for filter in [LibraryFilter.unwatched, .inProgress] {
                    model.query = .init(media: media, filters: .init(filter: filter))
                    await model.load()
                    let expected = inventory.filter { item in
                        let matchesMedia = media == .movies ? item.kind == .movie
                            : [.series, .season, .episode].contains(item.kind)
                        let matchesWatch = filter == .unwatched
                            ? !(item.librarySortValues?.watched ?? item.isPlayed)
                            : !item.isPlayed && ((item.resumePosition ?? 0) > 0 || (item.playedPercentage ?? 0) > 0)
                        return matchesMedia && matchesWatch
                    }
                    XCTAssertNil(model.error)
                    XCTAssertTrue(model.items.map(\.stablePresentationID) == expected.map(\.stablePresentationID),
                                  "Live filter differs for \(media) \(filter)")
                }
            }
            model.query = .init(sort: .init(field: .runtime, direction: .descending))
            let abandoned = Task { await model.load() }
            await Task.yield()
            abandoned.cancel()
            model.query = initialQuery
            await model.load()
            await abandoned.value
            XCTAssertNil(model.error)
            XCTAssertEqual(model.appliedQuery, initialQuery)
            XCTAssertTrue(model.items == preview.items, "Cancelled query must not replace the current result")
            let finalRequests = await pages.requests
            XCTAssertEqual(finalRequests, fetched, "Warm sorting and filtering must not refetch real-server pages")
            XCTAssertGreaterThan(ticks, 0)
            return ["items": inventory.count, "sources": sources.count, "pages": fetched,
                    "datedItems": dated.count, "releaseYearItems": released.count, "runtimeItems": runtimes.count,
                    "coldNanoseconds": cold, "warmEightQueriesNanoseconds": warm,
                    "maximumMainActorGapNanoseconds": maximumGap]
        }
    }

    @MainActor
    private func attachPageAttribution(
        session: HomeContentPageLoader.Session, sources: [HomeContentSource], scenario: String
    ) async throws {
        struct Sample: Encodable {
            let source: Int
            let iteration: Int
            let items: Int
            let wallMilliseconds: Double
            let requestMilliseconds: Int
            let decodeMilliseconds: Int
            let requestCount: Int
            let decodeCount: Int
            let responseBytes: Int
        }
        var samples: [Sample] = []
        for (index, source) in sources.enumerated() {
            var reference: [MediaItem]?
            for iteration in 0..<3 {
                PerformanceDiagnostics.shared.start()
                defer { PerformanceDiagnostics.shared.stop() }
                let began = ContinuousClock.now
                let page = try await session.load(source, start: 0, limit: 200)
                let wall = Double(Self.nanoseconds(began.duration(to: .now))) / 1_000_000
                let snapshot = try XCTUnwrap(PerformanceDiagnostics.shared.snapshot())
                XCTAssertEqual(snapshot.dropped, 0)
                XCTAssertTrue(snapshot.active.isEmpty)
                let completed = snapshot.recent + snapshot.slow
                let requests = completed.filter { $0.operation == .serverRequest }
                let decodes = completed.filter { $0.operation == .serverDecode }
                XCTAssertFalse(requests.isEmpty)
                if let reference { XCTAssertTrue(page.items == reference, "Profiling must retain page metadata") }
                else { reference = page.items }
                samples.append(.init(
                    source: index, iteration: iteration, items: page.items.count, wallMilliseconds: wall,
                    requestMilliseconds: requests.reduce(0) { $0 + $1.elapsedMilliseconds },
                    decodeMilliseconds: decodes.reduce(0) { $0 + $1.elapsedMilliseconds },
                    requestCount: requests.count, decodeCount: decodes.count,
                    responseBytes: requests.reduce(0) { $0 + ($1.metrics.bytes ?? 0) }
                ))
            }
        }
        let attachment = XCTAttachment(data: try JSONEncoder().encode(samples), uniformTypeIdentifier: "public.json")
        attachment.name = "\(scenario)-page-attribution"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private static func nanoseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds) * 1_000_000_000 + Int(duration.components.attoseconds / 1_000_000_000)
    }

    func testJellyfinCustomRowSourcesAndPaging() async throws { try await verify(.jellyfin) }
    func testEmbyCustomRowSourcesAndPaging() async throws { try await verify(.emby) }
    func testPlexCustomRowSourcesAndPaging() async throws { try await verify(.plex) }

    func testSiloLibraryAndServerRowComposition() async throws {
        let provider = try await provider(.silo)
        let account = ResolvedAccount(account: .init(id: "live-silo", from: provider.session), provider: provider)
        let libraries = try await provider.libraries()
        let library = try XCTUnwrap(libraries.first { $0.kind == .movie && !$0.isMusic })
        let layout = try await provider.serverHomeLayout()
        let sections = try XCTUnwrap(layout).sections
        XCTAssertFalse(sections.isEmpty, "Native server rows must actually be present")
        var sources: [HomeContentSource] = [.init(
            feed: .library(.movie), accountID: account.account.id, serverUserID: provider.session.userID,
            libraryID: library.id, title: "Internal library"
        )]
        sources += sections.prefix(2).map {
            .init(feed: .server($0), accountID: account.account.id, serverUserID: provider.session.userID,
                  libraryID: $0.libraryID, title: "Internal server row")
        }
        let session = HomeContentPageLoader.Session(accounts: [account], visibility: .default) { _ in
            XCTFail("Silo library and server rows must not fetch global snapshots")
            return []
        }
        for source in sources {
            let page = try await session.load(source, start: 0, limit: 5)
            XCTAssertLessThanOrEqual(page.items.count, 5)
        }
        let pager = HomeContentPager(sources: sources, serverInfo: [account].sourceServerInfo()) {
            try await session.load($0, start: $1, limit: $2)
        }
        for limit in [1, 5, 20, 60] {
            let page = try await pager.loadNext(limit: limit)
            XCTAssertTrue(page.failures.isEmpty, "Native Silo sources must not silently disappear")
            XCTAssertFalse(page.items.isEmpty)
            XCTAssertEqual(Set(page.items.map(\.stablePresentationID)).count, page.items.count)
            print("LiveHomeContent provider=silo sources=\(sources.count) combinedLimit=\(limit) items=\(page.items.count)")
            if !page.hasMore { break }
        }
    }

    func testJellyfinScopedRecommendationReuse() async throws {
        let http = LiveRecommendationHTTP()
        let provider = try await provider(.jellyfin, http: http)
        let libraries = try await provider.libraries()
        let library = try XCTUnwrap(libraries.first { $0.kind == .movie && !$0.isMusic })
        let account = ResolvedAccount(account: .init(id: "live-jellyfin", from: provider.session), provider: provider)
        for sample in 0..<5 {
            let scope = HomeRecommendationScope()
            let before = await http.count
            let began = ContinuousClock.now
            let cold = try await HomeRecommendationScope.$current.withValue(scope) {
                try await provider.homeHubs(libraryID: library.id, kind: .movie, limit: 20, includeUnpromoted: true)
            }
            let coldTime = began.duration(to: .now)
            let shelf = try XCTUnwrap(cold.first { !$0.items.isEmpty })
            let source = HomeContentSource(
                feed: .recommendation(sectionID: shelf.id, kind: .movie), accountID: account.account.id,
                serverUserID: provider.session.userID, libraryID: library.id, title: "Internal recommendation"
            )
            let reusedAt = ContinuousClock.now
            for _ in 0..<3 {
                let loader = HomeContentPageLoader.Session(
                    accounts: [account], visibility: .default, recommendationScope: scope
                ) { _ in [] }
                let page = try await loader.load(source, start: 0, limit: 5)
                XCTAssertEqual(page.items.map(\.id), Array(shelf.items.prefix(5)).map(\.id))
            }
            let reusedTime = reusedAt.duration(to: .now)
            let afterReuse = await http.count
            XCTAssertEqual(afterReuse - before, 1, "Separate consumers must reuse the exact discovery response")
            scope.refresh()
            let refreshed = try await HomeRecommendationScope.$current.withValue(scope) {
                try await provider.homeHubs(libraryID: library.id, kind: .movie, limit: 20, includeUnpromoted: true)
            }
            XCTAssertFalse(refreshed.isEmpty)
            let afterRefresh = await http.count
            XCTAssertEqual(afterRefresh - before, 2, "Refresh must make a new authenticated request")
            func milliseconds(_ value: Duration) -> Double {
                Double(value.components.seconds) * 1_000 + Double(value.components.attoseconds) / 1e15
            }
            print("LiveHomeRecommendation sample=\(sample) coldMilliseconds=\(milliseconds(coldTime)) "
                  + "threeReusedConsumersMilliseconds=\(milliseconds(reusedTime)) requests=\(afterRefresh - before)")
            scope.invalidate()
        }
    }

    func testCombinedPlexJellyfinAndEmbyLibraries() async throws {
        var accounts: [ResolvedAccount] = []
        var sources: [HomeContentSource] = []
        for kind: ProviderKind in [.plex, .jellyfin, .emby] {
            let provider = try await provider(kind)
            let account = ResolvedAccount(account: .init(id: "live-\(kind.rawValue)", from: provider.session), provider: provider)
            let libraries = try await provider.libraries()
            let library = try XCTUnwrap(libraries.first { $0.kind == .movie && !$0.isMusic })
            accounts.append(account)
            sources.append(.init(
                feed: .library(.movie), accountID: account.account.id, serverUserID: provider.session.userID,
                libraryID: library.id, title: "Internal library"
            ))
        }
        let session = HomeContentPageLoader.Session(accounts: accounts, visibility: .default) { _ in
            XCTFail("Library sources must not fetch snapshots")
            return []
        }
        let pager = HomeContentPager(sources: sources, serverInfo: accounts.sourceServerInfo()) {
            try await session.load($0, start: $1, limit: $2)
        }
        let allowed = Set(accounts.map(\.account.id))
        var shared = 0
        for limit in [20, 60] {
            let page = try await pager.loadNext(limit: limit)
            XCTAssertTrue(page.failures.isEmpty, "Combined servers must not silently lose a source")
            XCTAssertFalse(page.items.isEmpty)
            XCTAssertEqual(Set(page.items.map(\.stablePresentationID)).count, page.items.count)
            XCTAssertTrue(page.items.allSatisfy { item in
                item.sources.allSatisfy { allowed.contains($0.accountID) }
            })
            shared = page.items.filter { Set($0.sources.map(\.accountID)).count > 1 }.count
        }
        print("LiveHomeContent combinedProviders=3 sharedTitles=\(shared)")
    }

    private struct Configuration: Decodable {
        let baseURL: URL
        let username: String
        let userID: String
        let serverID: String
        let deviceID: String
        let token: String
        let siloTokens: SiloTokenPair?
        let siloProfile: SiloProfile?
    }

    private struct LiveHomeCredentialStore: RotatingCredentialStoring {
        let context: ProviderResolutionContext

        func credential(accountID: String, revision: CredentialRevision) throws -> String {
            guard accountID == context.accountID, revision == context.credentialRevision else {
                throw AppError.unauthorized
            }
            return context.session.accessToken
        }

        func rotateCredential(
            accountID: String, revision: CredentialRevision, expected: String, replacement: String
        ) throws {
            throw ConfigurationError.unexpectedCredentialRotation
        }
    }

    private enum ConfigurationError: Error { case invalid, unexpectedCredentialRotation }

    func provider(_ kind: ProviderKind, http: any HTTPClient = URLSessionHTTPClient(),
                          brokerKey: String = "PLOZZ_LIVE_HOME_BROKER") async throws -> any MediaProvider {
        let data = try await liveBrokerData(brokerKey, path: kind.rawValue)
        let config = try JSONDecoder().decode(Configuration.self, from: data)
        guard !config.token.isEmpty, ["http", "https"].contains(config.baseURL.scheme),
              config.baseURL.host != nil, config.baseURL.user == nil,
              config.baseURL.password == nil, config.baseURL.query == nil else {
            throw ConfigurationError.invalid
        }
        if kind == .silo {
            let tokens = try XCTUnwrap(config.siloTokens)
            let profile = try XCTUnwrap(config.siloProfile)
            XCTAssertFalse(profile.has_pin)
            let session = try await SiloAuthentication(baseURL: config.baseURL, http: http).makeSession(
                tokens: tokens, profile: profile, profileToken: nil, deviceID: config.deviceID
            )
            let context = ProviderResolutionContext(
                session: session, accountID: "live-silo", credentialRevision: CredentialRevision()
            )
            return try SiloProvider(
                context: context, credentials: LiveHomeCredentialStore(context: context), http: http
            )
        }
        let session = UserSession(
            server: .init(id: config.serverID, name: "Internal Home verification", baseURL: config.baseURL, provider: kind),
            userID: config.userID, userName: config.username, deviceID: config.deviceID, accessToken: config.token
        )
        if kind == .plex {
            try await PlexProvider.verifyAddress(config.baseURL, serverID: config.serverID)
            return PlexProvider(session: session, http: http)
        }
        return JellyfinProvider(session: session, http: http, playbackRequests: .init())
    }

    @MainActor
    func testLiveDiscoverTrendingAcrossVideoServers() async throws {
        let key = "PLOZZ_LIVE_DISCOVER_BROKER"
        let data = try await liveBrokerData(key, path: "catalog")
        let token = try JSONDecoder().decode(String.self, from: data)
        let page = try await TMDbDiscoveryProvider(access: .directToken(token)).browse(.trending)
        let catalog = page.items
        XCTAssertGreaterThan(catalog.count, 4)
        guard catalog.count > 4 else { return }
        var accounts: [ResolvedAccount] = []
        for kind in [ProviderKind.plex, .emby, .jellyfin, .silo] {
            let provider = try await provider(kind, brokerKey: key)
            let account = ResolvedAccount(account: .init(id: "live-\(kind.rawValue)", from: provider.session),
                                          provider: provider)
            let libraries = try await provider.libraries()
            let library = try XCTUnwrap(libraries.first { $0.kind == .movie && !$0.isMusic })
            let sample = try await provider.items(in: library.id, kind: .movie, page: .init(limit: 16))
            let known = try XCTUnwrap(sample.items.first { $0.providerID(.tmdb) != nil })
            let external = MediaItem(id: "external:positive", title: known.title, kind: .movie,
                                     productionYear: known.productionYear, providerIDs: known.providerIDs,
                                     locallyValidatedPlayableSource: false)
            let index = IdentityIndex()
            await index.ingest([known], accountID: account.account.id, libraryID: library.id)
            let snapshot = await index.snapshot()
            let visible = await DiscoverRuntime.resolveLibrarySources(
                [external], accounts: [account], identitySources: { snapshot.sourceRefs(for: $0) },
                visibility: .default, isCurrent: { true }
            )
            XCTAssertTrue(visible.first?.hasPlayableLibraryTarget() == true, "\(kind): indexed positive")
            let hidden = await DiscoverRuntime.resolveLibrarySources(
                [external], accounts: [account], identitySources: { snapshot.sourceRefs(for: $0) },
                visibility: .init(disabledKeys: Set(libraries.map { "\(account.account.id):\($0.id)" })),
                isCurrent: { true }
            )
            XCTAssertFalse(hidden.contains { $0.hasPlayableLibraryTarget() }, "\(kind): hidden roots")
            let cold = await DiscoverRuntime.resolveLibrarySources(
                [external], accounts: [account], identitySources: { _ in [] }, visibility: .default, isCurrent: { true }
            )
            XCTAssertEqual(cold.first?.hasPlayableLibraryTarget(), kind != .silo, "\(kind): cold index")
            accounts.append(account)
        }
        let mixed = accounts
        for selection in accounts.map({ [$0] }) + [mixed] {
            let kinds = selection.map(\.provider.kind.rawValue).joined(separator: "+")
            let allowed = Set(selection.map(\.account.id))
            var reference: [MediaItem]?
            for split in [false, true, true, false, false, true] {
                let start = ContinuousClock.now
                func resolve(_ items: [MediaItem]) async -> [MediaItem] {
                    await DiscoverRuntime.resolveLibrarySources(
                        items, accounts: selection, identitySources: { _ in [] },
                        visibility: .default, isCurrent: { true }
                    )
                }
                let first = await resolve(split ? Array(catalog.prefix(4)) : catalog)
                let firstMS = Self.nanoseconds(start.duration(to: .now)) / 1_000_000
                let rest = split ? await resolve(Array(catalog.dropFirst(4))) : []
                let result = first + rest
                let pageMS = Self.nanoseconds(start.duration(to: .now)) / 1_000_000
                XCTAssertEqual(result.map { $0.providerID(.tmdb) }, catalog.map { $0.providerID(.tmdb) })
                func identities(_ rows: [MediaItem]) -> [Set<MediaSourceRef>] { rows.map { Set($0.sources) } }
                if let reference {
                    XCTAssertTrue(identities(result) == identities(reference), "\(kinds): scoped source set changed")
                    XCTAssertTrue(result.map(\.id) == reference.map(\.id), "\(kinds): navigation target changed")
                } else { reference = result }
                let owned = result.filter(DiscoverFilters(availableNow: true).includes)
                XCTAssertTrue(owned.allSatisfy { $0.hasPlayableLibraryTarget() && !$0.sources.isEmpty })
                XCTAssertTrue(result.flatMap(\.sources).allSatisfy { allowed.contains($0.accountID) })
                print("DiscoverLive providers=\(kinds) split=\(split) count=\(result.count) owned=\(owned.count) firstMS=\(firstMS) pageMS=\(pageMS)")
            }
        }
    }

    private func verify(_ kind: ProviderKind) async throws {
        let provider = try await provider(kind)
        let account = ResolvedAccount(account: .init(id: "live-\(kind.rawValue)", from: provider.session), provider: provider)
        var stage = "libraries"
        do {
            let libraries = try await provider.libraries()
            let library = try XCTUnwrap(libraries.first { $0.kind == .movie && !$0.isMusic })
            func source(_ feed: HomeContentSource.Feed) -> HomeContentSource {
                .init(feed: feed, accountID: account.account.id, serverUserID: provider.session.userID,
                      libraryID: library.id, title: "Internal source")
            }
            var sources = [source(.library(.movie))]
            stage = "recommendation discovery"
            let shelves = try await provider.homeHubs(
                libraryID: library.id, kind: .movie, limit: 20, includeUnpromoted: true
            )
            sources += shelves.prefix(2).map { source(.recommendation(sectionID: $0.id, kind: .movie)) }
            stage = "collection discovery"
            let collections = try await provider.collections(in: library.id, page: .init(limit: 3))
            XCTAssertGreaterThanOrEqual(collections.items.count, 2,
                                        "\(kind): live acceptance requires two discoverable populated collections")
            let collectionSources = collections.items.prefix(2).map { source(.collection($0.id)) }
            sources += collectionSources
            stage = "playlist discovery"
            let playlists = try await provider.videoPlaylists(in: library.id, page: .init(limit: 3))
            XCTAssertGreaterThanOrEqual(playlists.items.count, 2,
                                        "\(kind): live acceptance requires two discoverable populated video playlists")
            let playlistSources = playlists.items.prefix(2).map { source(.playlist($0.id)) }
            sources += playlistSources
            stage = "history snapshot"
            let history = try await provider.continueWatching(limit: 20).map {
                $0.taggingSource(account.account.id)
            }
            sources.append(.init(home: .continueWatching))
            let snapshot: HomeContentPageLoader.HomeSnapshot = { _ in history }

            var fetchedPages = 0
            var containerItems: [HomeContentSource: [MediaItem]] = [:]
            for source in sources {
                stage = "individual \(feedName(source))"
                let began = ContinuousClock.now
                let session = HomeContentPageLoader.Session(accounts: [account], visibility: .default, homeSnapshot: snapshot)
                var start = 0
                var seen = Set<String>()
                var loaded: [MediaItem] = []
                for limit in [1, 5, 20] {
                    let page = try await session.load(source, start: start, limit: limit)
                    loaded += page.items
                    fetchedPages += 1
                    XCTAssertLessThanOrEqual(page.items.count, limit, "\(kind): \(stage)")
                    XCTAssertTrue(page.items.allSatisfy { !$0.id.isEmpty }, "\(kind): \(stage)")
                    XCTAssertTrue(page.items.allSatisfy { seen.insert($0.stablePresentationID).inserted },
                                  "\(kind): \(stage) repeated items across pages")
                    guard let next = page.nextOffset else { break }
                    XCTAssertGreaterThan(next, start, "\(kind): \(stage)")
                    start = next
                }
                switch source.feed {
                case .collection, .playlist:
                    XCTAssertFalse(loaded.isEmpty, "\(kind): \(stage) requires populated live content")
                    containerItems[source] = loaded
                default: break
                }
                print("LiveHomeContent provider=\(kind.rawValue) source=\(feedName(source))"
                      + " elapsedMs=\(elapsedMilliseconds(since: began))")
            }

            for (name, selected) in [
                ("collections", collectionSources),
                ("playlists", playlistSources),
                ("collections-and-playlists", collectionSources + playlistSources)
            ] {
                stage = name
                guard !selected.isEmpty else { continue }
                let session = HomeContentPageLoader.Session(accounts: [account], visibility: .default, homeSnapshot: snapshot)
                let pager = HomeContentPager(sources: selected, serverInfo: [account].sourceServerInfo()) {
                    try await session.load($0, start: $1, limit: $2)
                }
                var result: [MediaItem] = []
                for limit in [1, 5, 20, 60] {
                    let page = try await pager.loadNext(limit: limit)
                    XCTAssertTrue(page.failures.isEmpty, "\(kind): \(stage) source failure")
                    XCTAssertEqual(Set(page.items.map(\.stablePresentationID)).count, page.items.count)
                    result = page.items
                    if !page.hasMore { break }
                }
                let nativeIDs = Set(result.flatMap { [$0.id] + $0.sources.map(\.itemID) })
                for selectedSource in selected {
                    let expected = containerItems[selectedSource] ?? []
                    XCTAssertTrue(expected.allSatisfy { nativeIDs.contains($0.id) },
                                  "\(kind): \(stage) dropped a container member")
                }
                print("LiveHomeContent provider=\(kind.rawValue) composition=\(name)"
                      + " sources=\(selected.count) items=\(result.count)")
            }

            stage = "combined preview and browse"
            let session = HomeContentPageLoader.Session(accounts: [account], visibility: .default, homeSnapshot: snapshot)
            let pager = HomeContentPager(sources: sources, serverInfo: [account].sourceServerInfo()) {
                try await session.load($0, start: $1, limit: $2)
            }
            var previous: [MediaItem] = []
            var count = 0
            for limit in [20, 60, 60] {
                let began = ContinuousClock.now
                let page = try await pager.loadNext(limit: limit)
                XCTAssertTrue(page.failures.isEmpty, "\(kind): combined row had \(page.failures.count) failed sources")
                let ids = page.items.map(\.stablePresentationID)
                XCTAssertEqual(Set(ids).count, ids.count, "\(kind): duplicate cards")
                // Richer copies may become the display primary. Native source
                // references must survive in their original relative order.
                let retainedPositions = previous.compactMap { old in
                    page.items.firstIndex { item in
                        item.stablePresentationID == old.stablePresentationID
                            || item.sources.contains { $0.accountID == old.sourceAccountID && $0.itemID == old.id }
                    }
                }
                XCTAssertEqual(retainedPositions.count, previous.count, "\(kind): lost earlier content")
                XCTAssertEqual(retainedPositions, retainedPositions.sorted(), "\(kind): prior content changed order")
                XCTAssertFalse(page.items.isEmpty, "\(kind): the nonempty movie library must contribute cards")
                previous = page.items
                count = page.items.count
                print("LiveHomeContent provider=\(kind.rawValue) combinedLimit=\(limit)"
                      + " items=\(count) elapsedMs=\(elapsedMilliseconds(since: began))")
                if !page.hasMore { break }
            }
            print("LiveHomeContent provider=\(kind.rawValue) sources=\(sources.count)"
                  + " recommendations=\(min(2, shelves.count)) collections=\(collectionSources.count)"
                  + " playlists=\(playlistSources.count) history=\(history.count)"
                  + " individualPages=\(fetchedPages) combinedItems=\(count)")
        } catch {
            XCTFail("LiveHomeContent provider=\(kind.rawValue) stage=\(stage)"
                    + " error=\(HandoffDiagnostics.errorCode((error as? AppError) ?? .unknown("")))")
        }
    }

    private func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int64 {
        let duration = start.duration(to: .now).components
        return duration.seconds * 1_000 + duration.attoseconds / 1_000_000_000_000_000
    }

    private func feedName(_ source: HomeContentSource) -> String {
        switch source.feed {
        case .collection: "collection"
        case .playlist: "playlist"
        case .library: "library"
        case .recommendation: "recommendation"
        case .server: "server"
        case .home: "snapshot"
        case .mdbList, .publicMDBList: "mdblist"
        }
    }
}
