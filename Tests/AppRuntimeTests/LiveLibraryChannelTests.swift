import CoreModels
import CoreNetworking
import CoreSecureStore
import FeatureLiveTVCore
import Foundation
import XCTest
@testable import TestSupportPerformance

private actor ChannelReads: HTTPClient {
    private let client = URLSessionHTTPClient()
    private let budget: Int
    private var requests = 0
    private var bytes = 0

    init(kinds: [ProviderKind]) {
        budget = kinds.reduce(0) { $0 + ($1 == .silo ? 12_000 : $1 == .jellyfin ? 1_000 : 600) }
    }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let response = try await sendRaw(endpoint, baseURL: baseURL)
        try response.1.validateSuccessStatus()
        return response
    }

    func sendRaw(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        requests += 1
        guard requests <= budget, endpoint.method == .get, endpoint.body == nil else {
            XCTFail("Channel measurement exceeded its read-only request budget")
            throw AppError.invalidResponse
        }
        let response = try await client.sendRaw(endpoint, baseURL: baseURL)
        bytes += response.0.count
        return response
    }

    func totals() -> (requests: Int, bytes: Int) { (requests, bytes) }
}

extension LiveHomeContentTests {
    @MainActor func testPerformanceJellyfinChannels() async throws { try await measureChannels(.jellyfin) }
    @MainActor func testPerformanceEmbyChannels() async throws { try await measureChannels(.emby) }
    @MainActor func testPerformancePlexChannels() async throws { try await measureChannels(.plex) }
    @MainActor func testPerformanceSiloChannels() async throws { try await measureChannels(.silo) }
    @MainActor func testPerformanceMixedChannels() async throws { try await measureChannels(.emby, .plex) }

    @MainActor
    private func measureChannels(_ kinds: ProviderKind...) async throws {
        try PerformanceProbe.requireEnabled()
        let reads = ChannelReads(kinds: kinds)
        var contexts: [LibraryChannelProviderContext] = []
        for kind in kinds {
            let media = try await provider(kind, http: reads)
            let source = try XCTUnwrap(media as? any LibraryChannelCatalogProviding)
            try await source.prepareLibraryChannels()
            let libraries = try await source.libraries()
            contexts.append(LibraryChannelProviderContext(
                accountID: kind == .silo ? "live-silo" : media.session.server.id,
                authorizationID: "live", provider: source, allowedLibraryIDs: Set(libraries.map(\.id))
            ))
        }
        let label = kinds.count == 1 ? kinds[0].rawValue : "mixed"
        XCTAssertEqual(Set(contexts.map(\.accountID)).count, kinds.count)
        func generate() async throws -> (LibraryChannelService, [String: Int]) {
            let service = LibraryChannelService(
                profileID: "measurement", store: LibraryChannelDefinitionStore(secureStore: InMemorySecureStore()),
                snapshotStore: LibraryChannelSnapshotStore(databaseURL: nil)
            )
            service.setContexts(contexts)
            try await service.load()
            let before = await reads.totals()
            let start = DispatchTime.now().uptimeNanoseconds
            var scanned = 0
            var grouping: UInt64?
            var scheduling: UInt64?
            var saving: UInt64?
            let result = try await service.refreshAutomaticChannels { progress in
                scanned = progress.scannedItemCount
                switch progress.stage {
                case .checkingServers, .readingLibrary: break
                case .buildingChannels where progress.channelCount == 0: grouping = DispatchTime.now().uptimeNanoseconds
                case .buildingChannels: scheduling = DispatchTime.now().uptimeNanoseconds
                case .savingGuides: saving = DispatchTime.now().uptimeNanoseconds
                }
            }
            let end = DispatchTime.now().uptimeNanoseconds
            let after = await reads.totals()
            XCTAssertTrue(result.unavailableSources.isEmpty, "Failed sources: \(result.unavailableSources.map(\.reason))")
            XCTAssertGreaterThan(result.eligibleItemCount, 0)
            XCTAssertEqual(service.channels.count, result.channelCount)
            XCTAssertGreaterThan(result.channelCount, 0)
            let groupStart = try XCTUnwrap(grouping)
            let scheduleStart = try XCTUnwrap(scheduling)
            let saveStart = try XCTUnwrap(saving)
            return (service, [
                "requests": after.requests - before.requests, "responseBytes": after.bytes - before.bytes,
                "scanned": scanned, "eligible": result.eligibleItemCount, "skipped": result.skippedItemCount,
                "channels": result.channelCount, "scanUs": Int((groupStart - start) / 1_000),
                "groupUs": Int((scheduleStart - groupStart) / 1_000),
                "scheduleUs": Int((saveStart - scheduleStart) / 1_000), "saveUs": Int((end - saveStart) / 1_000)
            ])
        }
        let scenario = "channels-live-\(label)"
        if kinds == [.silo] {
            // Native Silo needs a detail request per file, so six concurrent scans
            // would flood the server.
            let (service, generation) = try await generate()
            print("Silo single live generation: \(generation)")
            try audit(service, label, eligible: try XCTUnwrap(generation["eligible"]))
            let expected = service.definitions.map(\.id)
            let beforeReload = await reads.totals()
            try await PerformanceProbe.measure(self, scenario: scenario) {
                try await service.load()
                XCTAssertEqual(service.definitions.map(\.id), expected)
                try self.checkGuide(service)
                return ["channels": expected.count]
            }
            let afterReload = await reads.totals()
            XCTAssertEqual(afterReload.requests, beforeReload.requests)
        } else {
            var last: (LibraryChannelService, [String: Int])?
            try await PerformanceProbe.measure(self, scenario: scenario) {
                last = nil
                let (service, counters) = try await generate()
                last = (service, counters)
                return counters
            }
            let (service, counters) = try XCTUnwrap(last)
            try checkGuide(service)
            let expected = service.definitions.map(\.id)
            let beforeReload = await reads.totals()
            try await service.load()
            XCTAssertEqual(service.definitions.map(\.id), expected)
            try checkGuide(service)
            let afterReload = await reads.totals()
            XCTAssertEqual(afterReload.requests, beforeReload.requests)
            try audit(service, label, eligible: try XCTUnwrap(counters["eligible"]))
            let beforeRefresh = await reads.totals()
            let start = ContinuousClock.now
            let refreshed = try await service.refreshAutomaticChannels()
            let elapsed = start.duration(to: .now)
            let afterRefresh = await reads.totals()
            XCTAssertTrue(refreshed.unavailableSources.isEmpty)
            XCTAssertEqual(refreshed.eligibleItemCount, counters["eligible"])
            XCTAssertEqual(service.definitions.map(\.id), expected)
            XCTAssertEqual(Set(service.libraryChoices.map(\.reference.accountID)), Set(contexts.map(\.accountID)))
            try checkGuide(service)
            print("Channel refresh \(label): \(elapsed), requests=\(afterRefresh.requests - beforeRefresh.requests)")
        }
    }

    @MainActor
    private func audit(_ service: LibraryChannelService, _ label: String, eligible: Int) throws {
        let state = try service.portableState()
        var all = Set<String>()
        var themed = Set<String>()
        var names = Set<String>()
        var memberships: [Set<String>] = []
        var categories: [String: Int] = [:]
        var maxOverlap = 0
        for channel in state.definitions {
            let key = try XCTUnwrap(channel.automaticKey)
            let revision = try XCTUnwrap(channel.revisions.last)
            let items = try XCTUnwrap(state.snapshots.first { $0.id == revision.snapshotID }).items
            let members = Set(items.map(\.id))
            XCTAssertFalse(members.isEmpty)
            XCTAssertEqual(members.count, items.count)
            XCTAssertTrue(names.insert(revision.recipe.name.lowercased()).inserted)
            let category = String(try XCTUnwrap(key.split(separator: "/").dropFirst().first))
            categories[category, default: 0] += 1
            if key == "v1/movies" || key == "v1/tv" {
                XCTAssertTrue(items.allSatisfy { $0.kind == (key == "v1/movies" ? .movie : .episode) })
                all.formUnion(members)
            } else {
                themed.formUnion(members)
            }
            if category == "decade" {
                let year = try XCTUnwrap(key.split(separator: "/").last.flatMap { Int($0) })
                XCTAssertTrue(revision.recipe.name == "\(year)–\(year + 9)")
            }
            if key == "v1/kids" || key == "v1/family" {
                var allowed: Set<String> = ["g", "tv-g", "tv-y"]
                if key == "v1/family" { allowed.formUnion(["pg", "tv-y7", "tv-y7-fv", "tv-pg"]) }
                XCTAssertTrue(items.allSatisfy {
                    allowed.contains($0.rating?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "")
                })
            }
            for previous in memberships {
                let shared = previous.intersection(members).count
                let union = members.count + previous.count - shared
                XCTAssertLessThan(shared, union)
                if union > 0 { maxOverlap = max(maxOverlap, shared * 100 / union) }
            }
            memberships.append(members)
        }
        XCTAssertEqual(all.count, eligible)
        XCTAssertTrue(themed.isSubset(of: all))
        print("Channel audit \(label): eligible=\(all.count) themed=\(themed.count) maxOverlap=\(maxOverlap)% categories=\(categories)")
    }

    @MainActor
    private func checkGuide(_ service: LibraryChannelService) throws {
        let now = Date()
        let ids = Set(service.channels.map(\.id))
        XCTAssertEqual(ids.count, service.definitions.count)
        let programmes = try service.programmes(channelIDs: ids, from: now, to: now.addingTimeInterval(21_600))
        XCTAssertEqual(Set(programmes.map(\.channelID)), ids)
    }
}
