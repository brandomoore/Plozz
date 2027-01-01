import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVGuideOpenInvariantsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let server = LiveTVServerSource(id: "server", name: "IPTV", accountID: "account")

    private func makeImports(_ provider: any ServerLiveTVProviding) -> LiveTVImportModel {
        LiveTVImportModel(
            configuration: .init(servers: [server]),
            serverProviderResolver: { account in
                LiveTVAuthorizedServerProvider(
                    accountID: account, authorizationID: "profile-one", kind: .iptv,
                    provider: provider, viewerScopeID: "viewer")
            })
    }

    func testUnchangedLineupStillPreparesSmartGuideTagIndexOffMainActor() async throws {
        let provider = InvariantsProvider(
            revision: "rev-1",
            channels: [
                ServerLiveTVChannel(id: "c1", name: "CA: One", groups: ["News"]),
                ServerLiveTVChannel(id: "c2", name: "DE: Two", groups: ["Sports"]),
            ],
            supportsGuide: false)
        let imports = makeImports(provider)
        let model = LiveTVModel(now: now, channels: [])

        await imports.restoreCachedServerCatalogs(into: model)
        await imports.reload(into: model, forceServerRefresh: false)

        let reads = await provider.lineupReads
        XCTAssertEqual(reads, 0, "the unchanged revision must skip re-reading the lineup")
        XCTAssertEqual(model.channels.count, 2)

        let deadline = ContinuousClock.now + .seconds(3)
        while model.favoriteFilters.chipCountSnapshot() == nil, ContinuousClock.now < deadline {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(
            model.favoriteFilters.chipCountSnapshot(),
            "an unchanged lineup must still prepare the Smart Guide tag index off the main actor")
    }

    func testPreloadCachedServerGuidesDoesNotWaitForDiscontinuedChannelCheck() async {
        let firstBlock = ServerLiveTVProgramme(
            id: "p1", channelID: "c1", title: "Morning Block",
            startDate: now, endDate: now.addingTimeInterval(3_600))
        let secondBlock = ServerLiveTVProgramme(
            id: "p2", channelID: "c1", title: "Afternoon Block",
            startDate: now.addingTimeInterval(6 * 3_600), endDate: now.addingTimeInterval(7 * 3_600))
        let provider = InvariantsProvider(
            revision: "rev-1",
            channels: [ServerLiveTVChannel(id: "c1", name: "One")],
            programmes: ["c1": [firstBlock, secondBlock]],
            supportsGuide: true)
        await provider.holdClosureChecks()

        let imports = makeImports(provider)
        let model = LiveTVModel(now: now, channels: [])
        let scopedID = LiveTVServerCatalog.channelID(source: server, nativeID: "c1")

        await imports.restoreCachedServerCatalogs(into: model)
        let finishedWhileHeld = await withTaskGroup(of: Bool.self) { group in
            group.addTask { @MainActor in
                await imports.preloadCachedServerGuides(
                    channelIDs: [scopedID], from: self.now, to: self.now.addingTimeInterval(12 * 3_600), into: model)
                return !Task.isCancelled
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return false
            }
            let finished = await group.next() ?? false
            group.cancelAll()
            await provider.releaseClosureChecks()
            return finished
        }

        XCTAssertTrue(
            finishedWhileHeld,
            "preloadCachedServerGuides must finish while discontinued-channel checks are still held")
        let titles = Set(model.programs(for: scopedID, from: now, hours: 12).map(\.title))
        XCTAssertEqual(titles, ["Morning Block", "Afternoon Block"])
    }

    func testForcedRefreshDoesNotClearLoadedGuideWindowsOrRows() async {
        let show = ServerLiveTVProgramme(
            id: "p1", channelID: "c1", title: "Loaded Show",
            startDate: now, endDate: now.addingTimeInterval(3_600))
        let provider = InvariantsProvider(
            revision: "rev-1",
            channels: [ServerLiveTVChannel(id: "c1", name: "One")],
            programmes: ["c1": [show]],
            supportsGuide: true,
            usesPerChannelLiveTVGuide: true)
        let imports = makeImports(provider)
        let model = LiveTVModel(now: now, channels: [])
        let scopedID = LiveTVServerCatalog.channelID(source: server, nativeID: "c1")
        let end = now.addingTimeInterval(3_600)

        await imports.restoreCachedServerCatalogs(into: model)
        await imports.reloadServerGuides(channelIDs: [scopedID], from: now, to: end, into: model)

        XCTAssertEqual(model.programs(for: scopedID, from: now, hours: 1).map(\.title), ["Loaded Show"])
        XCTAssertEqual(imports.serverGuideState(channelID: scopedID, from: now, to: end), .noListings)

        await provider.holdNextDiscovery()
        let reload = Task { await imports.reload(into: model, forceServerRefresh: true) }
        await provider.waitForDiscoveryStarted()

        XCTAssertEqual(
            model.programs(for: scopedID, from: now, hours: 1).map(\.title), ["Loaded Show"],
            "forced refresh must keep loaded rows visible while discovery is held")
        let stateWhileHeld = imports.serverGuideState(channelID: scopedID, from: now, to: end)
        XCTAssertNotEqual(
            stateWhileHeld, .unrequested,
            "forced refresh must not reset loaded guide windows to .unrequested while discovery is held")
        XCTAssertEqual(stateWhileHeld, .noListings)

        await provider.releaseDiscovery()
        _ = await reload.value
    }

    func testSavedGuideStationsReusesOpenedGuideAndAiringCheckRunsOffActor() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let url = URL(string: "https://fixture.test/guide.xml")!
        let base = Date(timeIntervalSince1970: 100)
        let range = DateInterval(start: base, duration: 400)
        let lineup = [
            LiveTVChannel(
                id: "a", number: 0, name: "News", category: "Live TV", symbol: "tv",
                accent: 0, source: .iptv, tagline: "", guideID: "news")
        ]
        let saved = XMLTVDownloadedDocument(
            data: Data("""
            <tv><channel id="news"><display-name>News</display-name></channel>
            <programme channel="news" start="19700101000140 +0000" stop="19700101000820 +0000">
            <title>Bulletin</title><desc>Headlines</desc></programme></tv>
            """.utf8),
            expiresAt: .distantFuture, permitsPersistence: true)
        let index = LiveTVGuideIndex(cache: fixture.cache, clock: { base }, updateInterval: { 3_600 })
        _ = try await index.programs(from: url, catalog: lineup, channels: lineup, range: range) { saved }

        let opened = try await index.cachedPrograms(from: url, channels: lineup, range: range) { lineup }
        XCTAssertEqual(opened?.map(\.title), ["Bulletin"])

        let sourceID = LiveTVGuideIndex.sourceID(url)
        let decodesBefore = await fixture.cache.guideDocumentDecodesForTesting
        let firstStations = try await fixture.cache.savedGuideStations(sourceID: sourceID, sourceURL: url)
        let secondStations = try await fixture.cache.savedGuideStations(sourceID: sourceID, sourceURL: url)
        XCTAssertEqual(firstStations?.guideChannels["news"], ["News"])
        XCTAssertEqual(secondStations?.guideChannels["news"], ["News"])
        let decodesAfterStations = await fixture.cache.guideDocumentDecodesForTesting
        XCTAssertEqual(
            decodesAfterStations, decodesBefore,
            "savedGuideStations must reuse the already-opened guide document instead of decoding it again")

        async let airing = index.cachedAiringChannelIDs(from: url, trustsGuideIDs: false, channels: lineup)
        async let concurrentPrograms = index.cachedPrograms(from: url, channels: lineup, range: range) { lineup }
        let (airingIDs, programs) = try await (airing, concurrentPrograms)
        XCTAssertEqual(airingIDs, ["a"])
        XCTAssertEqual(programs?.map(\.title), ["Bulletin"])
        let decodesAfterAiring = await fixture.cache.guideDocumentDecodesForTesting
        XCTAssertEqual(
            decodesAfterAiring, decodesBefore,
            "cachedAiringChannelIDs and cachedPrograms must reuse the already-opened guide document")
    }

    func testPreloadCachedServerGuidesPopulatesProvisionalRowsBeforeFullLineupArrives() async {
        let currentShow = ServerLiveTVProgramme(
            id: "p-now", channelID: "c1", title: "Live Headline",
            startDate: now, endDate: now.addingTimeInterval(3_600))
        let initialProvider = InvariantsProvider(
            revision: "rev-1",
            channels: [ServerLiveTVChannel(id: "c1", name: "News One")],
            programmes: [:],
            supportsGuide: true)
        let lastSeen = InMemoryLastSeenStore()
        let firstImports = LiveTVImportModel(
            configuration: .init(servers: [server]),
            serverProviderResolver: { account in
                LiveTVAuthorizedServerProvider(
                    accountID: account, authorizationID: "profile-one", kind: .iptv,
                    provider: initialProvider, viewerScopeID: "viewer")
            },
            lastSeen: lastSeen)
        let firstModel = LiveTVModel(now: now, channels: [])
        await firstImports.reload(into: firstModel, forceServerRefresh: false)
        await firstImports.saveLastSeen(from: firstModel)?.value

        let relaunchProvider = InvariantsProvider(
            revision: "rev-1",
            channels: [ServerLiveTVChannel(id: "c1", name: "News One")],
            programmes: ["c1": [currentShow]],
            supportsGuide: true)
        await relaunchProvider.holdNextCachedCatalog()
        let imports = LiveTVImportModel(
            configuration: .init(servers: [server]),
            serverProviderResolver: { account in
                LiveTVAuthorizedServerProvider(
                    accountID: account, authorizationID: "profile-one", kind: .iptv,
                    provider: relaunchProvider, viewerScopeID: "viewer")
            },
            lastSeen: lastSeen)
        let model = LiveTVModel(now: now, channels: [])
        let scopedID = LiveTVServerCatalog.channelID(source: server, nativeID: "c1")

        let reload = Task { await imports.reload(into: model, forceServerRefresh: false) }
        await relaunchProvider.waitForCachedCatalogStarted()

        XCTAssertEqual(model.channels.map(\.id), [scopedID], "Provisional lastSeen row must appear immediately.")
        XCTAssertTrue(imports.provisionalServerGuideSourceIDs.contains(server.id))
        XCTAssertNil(imports.serverSources.first(where: { $0.id == server.id })?.availability)
        XCTAssertTrue(model.programs(for: scopedID, from: now, hours: 1).isEmpty)

        // While full lineup restore is still held (availability == nil),
        // preloadCachedServerGuides must still load local saved listings immediately.
        await imports.preloadCachedServerGuides(
            channelIDs: [scopedID], from: now, to: now.addingTimeInterval(3_600), into: model)

        XCTAssertEqual(
            model.programs(for: scopedID, from: now, hours: 1).map(\.title),
            ["Live Headline"],
            "Provisional rows must load saved local listings without waiting for full lineup restoration.")

        await relaunchProvider.releaseCachedCatalog()
        _ = await reload.value
    }
}

private actor InMemoryLastSeenStore: LiveTVLastSeenStoring {
    private var snapshot: LiveTVLastSeenSnapshot?
    func load() async -> LiveTVLastSeenSnapshot? { snapshot }
    func save(_ snapshot: LiveTVLastSeenSnapshot?) async { self.snapshot = snapshot }
}

private actor InvariantsProvider: ServerLiveTVProviding {
    nonisolated let usesPerChannelLiveTVGuide: Bool
    private let revision: String?
    private let channels: [ServerLiveTVChannel]
    private let programmes: [String: [ServerLiveTVProgramme]]
    private let supportsGuide: Bool
    private(set) var lineupReads = 0

    private var closuresHeld = false
    private var closureWaiters: [CheckedContinuation<Void, Never>] = []

    private var holdDiscovery = false
    private var discoveryStarted = false
    private var discoveryStartWaiters: [CheckedContinuation<Void, Never>] = []
    private var discoveryReleaseWaiters: [CheckedContinuation<Void, Never>] = []

    private var holdCachedCatalog = false
    private var cachedCatalogStarted = false
    private var cachedCatalogStartWaiters: [CheckedContinuation<Void, Never>] = []
    private var cachedCatalogReleaseWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        revision: String?,
        channels: [ServerLiveTVChannel],
        programmes: [String: [ServerLiveTVProgramme]] = [:],
        supportsGuide: Bool,
        usesPerChannelLiveTVGuide: Bool = false
    ) {
        self.revision = revision
        self.channels = channels
        self.programmes = programmes
        self.supportsGuide = supportsGuide
        self.usesPerChannelLiveTVGuide = usesPerChannelLiveTVGuide
    }

    func holdClosureChecks() { closuresHeld = true }

    func releaseClosureChecks() {
        closuresHeld = false
        let waiters = closureWaiters
        closureWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    func holdNextDiscovery() {
        holdDiscovery = true
        discoveryStarted = false
    }

    func waitForDiscoveryStarted() async {
        if discoveryStarted { return }
        await withCheckedContinuation { discoveryStartWaiters.append($0) }
    }

    func releaseDiscovery() {
        holdDiscovery = false
        let waiters = discoveryReleaseWaiters
        discoveryReleaseWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    func holdNextCachedCatalog() {
        holdCachedCatalog = true
        cachedCatalogStarted = false
    }

    func waitForCachedCatalogStarted() async {
        if cachedCatalogStarted { return }
        await withCheckedContinuation { cachedCatalogStartWaiters.append($0) }
    }

    func releaseCachedCatalog() {
        holdCachedCatalog = false
        let waiters = cachedCatalogReleaseWaiters
        cachedCatalogReleaseWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    func liveTVLineupRevision() async throws -> String? { revision }

    func liveTVAvailability() async throws -> ServerLiveTVAvailability {
        ServerLiveTVAvailability(status: .available, channelCount: channels.count, supportsGuide: supportsGuide)
    }

    func discoverLiveTV(forceRefresh: Bool) async throws -> ServerLiveTVDiscovery {
        if holdDiscovery {
            holdDiscovery = false
            discoveryStarted = true
            let startWaiters = discoveryStartWaiters
            discoveryStartWaiters.removeAll()
            for waiter in startWaiters { waiter.resume() }
            await withCheckedContinuation { discoveryReleaseWaiters.append($0) }
        }
        return ServerLiveTVDiscovery(try await liveTVAvailability())
    }

    func liveTVChannels() async throws -> [ServerLiveTVChannel] {
        lineupReads += 1
        return channels
    }

    func cachedLiveTVCatalog() async throws -> ServerLiveTVCatalogSnapshot? {
        if holdCachedCatalog {
            holdCachedCatalog = false
            cachedCatalogStarted = true
            let startWaiters = cachedCatalogStartWaiters
            cachedCatalogStartWaiters.removeAll()
            for waiter in startWaiters { waiter.resume() }
            await withCheckedContinuation { cachedCatalogReleaseWaiters.append($0) }
        }
        return ServerLiveTVCatalogSnapshot(channels: channels, supportsGuide: supportsGuide)
    }

    func cachedLiveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme]? {
        channelIDs.flatMap { programmes[$0] ?? [] }.filter { $0.endDate > from && $0.startDate < to }
    }

    func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] {
        try await cachedLiveTVGuide(channelIDs: channelIDs, from: from, to: to) ?? []
    }

    func cachedLiveTVChannelClosures(at now: Date) async throws -> LiveTVChannelClosures {
        if closuresHeld { await withCheckedContinuation { closureWaiters.append($0) } }
        return LiveTVChannelClosures()
    }

    func cachedDiscontinuedLiveTVChannelIDs(at now: Date) async throws -> Set<String> {
        if closuresHeld { await withCheckedContinuation { closureWaiters.append($0) } }
        return []
    }

    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease {
        throw ServerLiveTVError.unsupportedPlaybackMode
    }
}
