import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import SeerService
@testable import TestSupportPerformance

@MainActor
final class SeerLiveTitlePerformanceTests: XCTestCase {
    private struct Fixture: Decodable {
        let baseURL: URL
        let cookie: String
        let userID: Int
    }

    private enum Failure: Error { case invalidFixture, incompleteWork }
    private actor CountingTransport: HTTPClient {
        let underlying: any HTTPClient
        let revalidate: Bool
        private(set) var bytes = 0
        private(set) var notModified = 0
        private(set) var reads = 0
        init(_ underlying: any HTTPClient, revalidate: Bool) {
            self.underlying = underlying
            self.revalidate = revalidate
        }
        func resetCounts() { bytes = 0; notModified = 0; reads = 0 }
        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            let (data, response) = try await sendRaw(endpoint, baseURL: baseURL)
            try response.validateSuccessStatus()
            return (data, response)
        }
        func sendRaw(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            var request = endpoint
            if !revalidate { request.headers.removeValue(forKey: "If-None-Match") }
            let (data, response) = try await underlying.sendRaw(request, baseURL: baseURL)
            reads += 1
            bytes += data.count
            if response.statusCode == 304 { notModified += 1 }
            return (data, response)
        }
    }

    func testPerformanceLiveTitleDetails() async throws {
        try PerformanceProbe.requireEnabled()
        let env = ProcessInfo.processInfo.environment
        guard let address = env["PLOZZ_SEERR_BROKER"] else { throw XCTSkip("Requires an authorized live Seerr broker.") }
        guard let broker = URL(string: address), broker.scheme == "http", broker.host == "127.0.0.1",
              broker.port != nil, broker.user == nil, broker.password == nil, broker.query == nil,
              broker.fragment == nil, broker.pathComponents.count == 2
        else { throw Failure.invalidFixture }
        let http = SeerAuthentication.makeHTTPClient()
        var exchange = Endpoint(path: broker.path, redirectPolicy: .doNotFollow)
        exchange.redactsURLForLogging = true
        let (data, _) = try await http.send(exchange, baseURL: broker.deletingLastPathComponent())
        let fixture = try JSONDecoder().decode(Fixture.self, from: data)
        guard fixture.userID > 0, !fixture.cookie.isEmpty, SeerServerIdentity(baseURL: fixture.baseURL) != nil
        else { throw Failure.invalidFixture }
        let credential = SeerSessionCredential(cookie: fixture.cookie, userID: fixture.userID, name: "Fixture",
                                              permissions: 0, expiresAt: Date().addingTimeInterval(3600))
        let config = SeerConfig(baseURL: fixture.baseURL, session: credential)
        let client = SeerClient(config: config, http: http)
        let me = try await client.authenticatedUser()
        guard me.id == fixture.userID, let permissions = me.permissions, permissions & 2 == 0 else { throw Failure.invalidFixture }
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http)
        let profile = Profile(id: "measurement", name: "Fixture")
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile], current: { profile })
        try service.saveAccount(.init(baseURL: fixture.baseURL, credential: .session(credential),
                                      user: SeerUser(id: me.id, name: "Fixture")),
                                expectedProfileID: profile.id, expectedRevision: service.connectionRevision)

        // Separate first-touch keys per strategy; identical, prewarmed keys for direct paired comparisons.
        let schedules = [("serial", 1), ("rolling2", 2), ("rolling4", 4), ("batch4", 4), ("rolling6", 6), ("rolling8", 8)]
        var movies: [Int] = [], series: [Int] = []
        let needed = 30 + 6 * schedules.count * 4
        for page in 20...31 where movies.count < needed || series.count < needed {
            let moviePage = try await client.discoverMovies(page: page, language: "en")
            let tvPage = try await client.discoverTv(page: page, language: "en")
            for entry in moviePage.results where entry.mediaType == "movie" && !movies.contains(entry.id) { movies.append(entry.id) }
            for entry in tvPage.results where entry.mediaType == "tv" && !series.contains(entry.id) { series.append(entry.id) }
        }
        guard movies.count >= needed, series.count >= needed else { throw Failure.incompleteWork }
        func roster(_ indices: [Int]) -> [SeerTitleKey] {
            indices.map { movies[$0] }.sorted().map { SeerTitleKey(mediaType: "movie", tmdbID: $0) }
                + indices.map { series[$0] }.sorted().map { SeerTitleKey(mediaType: "tv", tmdbID: $0) }
        }
        func load(_ keys: [SeerTitleKey], using reader: SeerClient, limit: Int, fixedBatch: Bool = false) async throws -> [MediaItem] {
            let strideSize = fixedBatch ? limit : keys.count
            var items: [MediaItem] = []
            for offset in stride(from: 0, to: keys.count, by: strideSize) {
                let chunk = Array(keys[offset..<min(keys.count, offset + strideSize)])
                items += try await service.requestedTitleDetails(chunk, language: "en", userID: me.id, client: reader,
                                                                 revision: service.connectionRevision, limit: limit)
            }
            guard items.count == keys.count, zip(items, keys).allSatisfy({ item, key in
                item.requestTMDbID == key.tmdbID && item.kind == (key.mediaType == "movie" ? .movie : .series)
            }) else { throw Failure.incompleteWork }
            return items
        }
        let repeatKeys = roster(Array(0..<6))
        let reference = try await load(repeatKeys, using: client, limit: 2)
        let largeKeys = roster(Array(0..<30))
        let control = CountingTransport(http, revalidate: false)
        let validators = CountingTransport(http, revalidate: true)
        let full = SeerClient(config: config, http: control)
        let conditional = SeerClient(config: config, http: validators)
        var round = 0
        try await PerformanceProbe.measure(self, scenario: "seerr-title-details-live") {
            let start = ContinuousClock.now
            let personal = try await service.personallyRequestedTitles(identity: service.requestIdentity, language: "en")
            var counts = ["personalMicroseconds": self.elapsed(since: start), "personalItems": personal.count,
                          "firstTouchTitles": 8, "repeatTitles": repeatKeys.count]
            for position in schedules.indices {
                let (name, limit) = schedules[(round + position) % schedules.count]
                let base = 30 + round * 4 * schedules.count + position
                let firstKeys = roster((0..<4).map { base + $0 * schedules.count })
                let firstStart = ContinuousClock.now
                _ = try await load(firstKeys, using: full, limit: limit, fixedBatch: name == "batch4")
                counts[name + "FirstMicroseconds"] = self.elapsed(since: firstStart)
                let repeatStart = ContinuousClock.now
                let repeated = try await load(repeatKeys, using: full, limit: limit, fixedBatch: name == "batch4")
                counts[name + "RepeatMicroseconds"] = self.elapsed(since: repeatStart)
                guard repeated.map(\.id) == reference.map(\.id) else { throw Failure.incompleteWork }
                try await Task.sleep(for: .milliseconds(250))
            }
            let largeReference = try await load(largeKeys, using: full, limit: 4)
            let comparisons = [(4, false), (4, true), (6, false), (6, true)]
            for position in comparisons.indices {
                let (limit, useValidator) = comparisons[(round + position) % comparisons.count]
                let transport = useValidator ? validators : control
                await transport.resetCounts()
                let start = ContinuousClock.now
                let items = try await load(largeKeys, using: useValidator ? conditional : full, limit: limit)
                let prefix = (useValidator ? "conditional" : "full") + String(limit)
                counts[prefix + "Microseconds"] = self.elapsed(since: start)
                counts[prefix + "Bytes"] = await transport.bytes
                counts[prefix + "NotModified"] = await transport.notModified
                guard await transport.reads == largeKeys.count,
                      items == largeReference else { throw Failure.incompleteWork }
            }
            round += 1
            return counts
        }
    }

    private func elapsed(since start: ContinuousClock.Instant) -> Int {
        let parts = start.duration(to: .now).components
        return Int(parts.seconds) * 1_000_000 + Int(parts.attoseconds / 1_000_000_000_000)
    }
}
