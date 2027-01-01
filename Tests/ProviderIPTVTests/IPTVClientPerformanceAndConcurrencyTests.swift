import CoreModels
import CoreNetworking
import Foundation
import os
@testable import ProviderIPTV
@testable import TestSupportPerformance
import XCTest

final class IPTVClientPerformanceAndConcurrencyTests: XCTestCase {
    private static let providerAddress = URL(string: "https://provider.test/prefix")!
    private static let fixtureHeaders = ["X-Fixture": "ok"]

    override func tearDown() {
        IPTVFixture.state.reset()
        super.tearDown()
    }

    // MARK: - Helpers

    private final class ProbeCounter: Sendable {
        private let counts = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])

        #if DEBUG
        func record(_ event: IPTVLineupProbe.Event) {
            counts.withLock { $0[event.rawValue, default: 0] += 1 }
        }

        func count(_ event: IPTVLineupProbe.Event) -> Int {
            counts.withLock { $0[event.rawValue, default: 0] }
        }
        #endif
    }

    private final class RequestCounter: Sendable {
        private let value = OSAllocatedUnfairLock(initialState: 0)
        func increment() -> Int {
            value.withLock {
                $0 += 1
                return $0
            }
        }
        var current: Int { value.withLock { $0 } }
    }

    private final class FirstSignal: Sendable {
        private let fired = OSAllocatedUnfairLock(initialState: false)
        private let semaphore: DispatchSemaphore

        init(_ semaphore: DispatchSemaphore) {
            self.semaphore = semaphore
        }

        func signalOnce() {
            let shouldSignal = fired.withLock { flag in
                guard !flag else { return false }
                flag = true
                return true
            }
            if shouldSignal { semaphore.signal() }
        }
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000.0 + Double(components.attoseconds) / 1e15
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func waitForSemaphore(
        _ semaphore: DispatchSemaphore,
        timeout: TimeInterval = 5,
        description: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async -> Bool {
        let arrived = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: semaphore.wait(timeout: .now() + timeout) == .success)
            }
        }
        XCTAssertTrue(arrived, description, file: file, line: line)
        return arrived
    }

    private static func xtreamLiveJSON(count: Int, startingID: Int = 1) -> Data {
        var json = "["
        json.reserveCapacity(count * 96)
        for offset in 0..<count {
            if offset > 0 { json.append(",") }
            let id = startingID + offset
            json.append(#"{"stream_id":\#(id),"name":"Channel \#(id)","epg_channel_id":"ch-\#(id)","category_id":"1"}"#)
        }
        json.append("]")
        return Data(json.utf8)
    }

    private static func xtreamMoviesJSON(count: Int, startingID: Int = 1) -> Data {
        var json = "["
        json.reserveCapacity(count * 96)
        for offset in 0..<count {
            if offset > 0 { json.append(",") }
            let id = startingID + offset
            json.append(#"{"stream_id":\#(id),"name":"Movie \#(String(format: "%03d", id))","category_id":"1","container_extension":"mp4"}"#)
        }
        json.append("]")
        return Data(json.utf8)
    }

    private static func m3uPlaylistData(channelCount: Int) -> Data {
        var text = "#EXTM3U\n"
        text.reserveCapacity(channelCount * 80)
        for index in 0..<channelCount {
            text.append("#EXTINF:-1 group-title=\"General\" tvg-id=\"ch-\(index)\",Channel \(index)\nlive/\(index).ts\n")
        }
        return Data(text.utf8)
    }

    private static func xmltvPayload(approximateBytes: Int) -> Data {
        let header = #"<?xml version="1.0"?><tv><channel id="ch-1"><display-name>Channel 1</display-name></channel>"#
        let footer = "</tv>"
        let item = #"<programme start="20260101000000 +0000" stop="20260101010000 +0000" channel="ch-1"><title>Program Listing Fixture</title><desc>Synthetic XMLTV benchmark payload entry repeated for streaming throughput measurement.</desc></programme>"#
        let itemBytes = Data(item.utf8)
        let headerBytes = Data(header.utf8)
        let footerBytes = Data(footer.utf8)
        let targetBodyBytes = max(0, approximateBytes - headerBytes.count - footerBytes.count)
        let repetitions = max(1, targetBodyBytes / itemBytes.count)
        var data = Data()
        data.reserveCapacity(headerBytes.count + repetitions * itemBytes.count + footerBytes.count)
        data.append(headerBytes)
        for _ in 0..<repetitions {
            data.append(itemBytes)
        }
        data.append(footerBytes)
        return data
    }

    private static func installXtreamFixture(liveCount: Int, movieCount: Int = 0) {
        let liveData = xtreamLiveJSON(count: liveCount)
        let movieData = xtreamMoviesJSON(count: movieCount)
        IPTVFixture.state.handler = { request in
            let action = request.url
                .flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?
                .first { $0.name == "action" }?
                .value
            switch action {
            case nil:
                return (200, [:], Data(#"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["m3u8","ts"]}}"#.utf8))
            case "get_live_categories", "get_vod_categories", "get_series_categories":
                return (200, [:], Data(#"[{"category_id":"1","category_name":"General"}]"#.utf8))
            case "get_live_streams":
                return (200, [:], liveData)
            case "get_vod_streams":
                return (200, [:], movieData)
            case "get_series":
                return (200, [:], Data("[]".utf8))
            default:
                return (404, [:], Data())
            }
        }
    }

    private func makeXtreamClient(
        address: URL = IPTVClientPerformanceAndConcurrencyTests.providerAddress,
        configuration: URLSessionConfiguration? = IPTVFixture.configuration(),
        storageLifecycle: ApplicationStorageLifecycle = ApplicationStorageLifecycle()
    ) throws -> IPTVClient {
        let directory = try temporaryDirectory()
        let credential = try IPTVCredential(
            mode: .xtream,
            address: address,
            username: "fixture-user",
            password: "fixture-password",
            headers: Self.fixtureHeaders
        )
        let client = try IPTVClient(
            credential: credential,
            directory: directory,
            configuration: configuration,
            storageLifecycle: storageLifecycle
        )
        addTeardownBlock { await client.cancel() }
        return client
    }

    // MARK: - 1. Concurrency Tests (TDD Failing-First)

    func testDeliveryDoesNotBlockWhileActorHoldsLineupRead() async throws {
        Self.installXtreamFixture(liveCount: 25)
        let client = try makeXtreamClient()
        try await client.ensureCatalog("live")
        let warm = try await client.delivery("live:10")
        XCTAssertTrue(warm.url.path.hasSuffix("/live/fixture-user/fixture-password/10.ts"))

        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }

        await client.setBeforeLiveLineupReadForTesting {
            entered.signal()
            _ = release.wait(timeout: .now() + 2.0)
        }
        let lineupTask = Task.detached(priority: .userInitiated) {
            try await client.cachedLiveTVCatalog()
        }
        let didEnter = await waitForSemaphore(entered, description: "Lineup read entered gate")
        XCTAssertTrue(didEnter)

        let started = ContinuousClock.now
        let deliveryTask = Task.detached(priority: .userInitiated) {
            try await client.delivery("live:10")
        }
        let delivery = try await deliveryTask.value
        let elapsedMS = Self.milliseconds(started.duration(to: .now))

        release.signal()
        _ = try await lineupTask.value
        await client.setBeforeLiveLineupReadForTesting(nil)

        XCTAssertEqual(delivery.url.host, "provider.test")
        XCTAssertTrue(delivery.url.path.hasSuffix("/live/fixture-user/fixture-password/10.ts"))
        XCTAssertEqual(delivery.headers["X-Fixture"], "ok")
        XCTAssertNotNil(delivery.originPortal)
        if (try? await PerformanceProbe.requireEnabled()) != nil {
            XCTAssertLessThan(
                elapsedMS, 500.0,
                "delivery(_:) blocked on the actor while cachedLiveTVCatalog() held the lineup read (elapsed: \(String(format: "%.1f", elapsedMS)) ms)"
            )
        }
    }

    #if DEBUG
    func testConcurrentColdSavedGuideReadsCoalesceToSingleLineupScan() async throws {
        let channelCount = 1_500
        Self.installXtreamFixture(liveCount: channelCount)
        let client = try makeXtreamClient()
        try await client.ensureCatalog("live")
        await client.simulateIdleSuspensionForTesting()

        let counter = ProbeCounter()
        let callerCount = 4
        let lineups: [[IPTVProvider.IPTVGuideChannel]] = try await IPTVLineupProbe.$record.withValue({ counter.record($0) }) {
            try await withThrowingTaskGroup(of: [IPTVProvider.IPTVGuideChannel]?.self) { group in
                for _ in 0..<callerCount {
                    group.addTask {
                        try await client.savedGuideInputsOffActor()?.lineup.ordered
                    }
                }
                var collected: [[IPTVProvider.IPTVGuideChannel]] = []
                for try await ordered in group {
                    if let ordered { collected.append(ordered) }
                }
                return collected
            }
        }

        XCTAssertEqual(lineups.count, callerCount)
        let expected = try XCTUnwrap(lineups.first)
        XCTAssertEqual(expected.count, channelCount)
        for lineup in lineups.dropFirst() {
            XCTAssertEqual(lineup, expected)
        }
        XCTAssertEqual(
            counter.count(.fullClientMaps), 1,
            "Concurrent cold savedGuideInputsOffActor() calls should coalesce to a single full lineup scan"
        )
        XCTAssertEqual(
            counter.count(.providerIDMaps), 1,
            "Concurrent cold savedGuideInputsOffActor() calls should coalesce to a single provider ID map build"
        )
    }
    #endif

    func testVODPageAndSearchDoNotBlockWhileActorHoldsLineupRead() async throws {
        let liveCount = 20
        let movieCount = 50
        Self.installXtreamFixture(liveCount: liveCount, movieCount: movieCount)
        let client = try makeXtreamClient()
        try await client.ensureCatalog("live")
        try await client.ensureCatalog("movies")

        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }

        await client.setBeforeLiveLineupReadForTesting {
            entered.signal()
            _ = release.wait(timeout: .now() + 2.0)
        }
        let lineupTask = Task.detached(priority: .userInitiated) {
            try await client.cachedLiveTVCatalog()
        }
        let didEnter = await waitForSemaphore(entered, description: "Lineup read entered gate")
        XCTAssertTrue(didEnter)

        let started = ContinuousClock.now
        async let pageResult = client.page(
            library: "movies",
            kind: .movie,
            page: PageRequest(startIndex: 0, limit: 20, sort: .init(field: .name, direction: .ascending))
        )
        async let searchResult = client.search("Movie", libraries: ["movies"], limit: 10)
        async let liveCountResult = client.liveChannelCount()
        async let hasMoviesResult = client.hasItems(in: "movies", kind: .movie)

        let (page, search, actualLiveCount, hasMovies) = try await (
            pageResult, searchResult, liveCountResult, hasMoviesResult
        )
        let elapsedMS = Self.milliseconds(started.duration(to: .now))

        release.signal()
        _ = try await lineupTask.value
        await client.setBeforeLiveLineupReadForTesting(nil)

        XCTAssertEqual(page.totalCount, movieCount)
        XCTAssertEqual(page.items.count, 20)
        XCTAssertEqual(search.count, 10)
        XCTAssertTrue(search.allSatisfy { $0.title.contains("Movie") })
        XCTAssertEqual(actualLiveCount, liveCount)
        XCTAssertTrue(hasMovies)
        if (try? await PerformanceProbe.requireEnabled()) != nil {
            XCTAssertLessThan(
                elapsedMS, 500.0,
                "Catalog read operations blocked on the actor while cachedLiveTVCatalog() held the lineup read (elapsed: \(String(format: "%.1f", elapsedMS)) ms)"
            )
        }
    }

    func testDeliveryDoesNotBlockDuringActiveXMLTVGuideDownload() async throws {
        let liveData = Self.xtreamLiveJSON(count: 20)
        let authData = Data(#"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["m3u8","ts"]}}"#.utf8)
        let categoriesData = Data(#"[{"category_id":"1","category_name":"General"}]"#.utf8)
        let xmltv = Self.xmltvPayload(approximateBytes: 4 * 1_024 * 1_024)
        let chunkStarted = DispatchSemaphore(value: 0)
        let firstSignal = FirstSignal(chunkStarted)
        let streamingGuide = OSAllocatedUnfairLock(initialState: false)
        let server = try IPTVTestHTTPServer(
            beforeBodyChunk: {
                guard streamingGuide.withLock({ $0 }) else { return }
                firstSignal.signalOnce()
                try await Task.sleep(for: .milliseconds(8))
            },
            respond: { request in
                if request.contains("/guide.xml") {
                    streamingGuide.withLock { $0 = true }
                    return .init(data: xmltv, headers: ["Content-Type": "application/xml"], chunkSize: 65_536)
                }
                if request.contains("action=get_live_streams") {
                    return .init(data: liveData, headers: ["Content-Type": "application/json"])
                }
                if request.contains("action=get_live_categories") {
                    return .init(data: categoriesData, headers: ["Content-Type": "application/json"])
                }
                if request.contains("action=") {
                    return .init(data: Data("[]".utf8), headers: ["Content-Type": "application/json"])
                }
                return .init(data: authData, headers: ["Content-Type": "application/json"])
            }
        )
        addTeardownBlock { await server.stop() }
        let baseURL = try await server.start()
        let guideURL = baseURL.appendingPathComponent("guide.xml")
        let client = try makeXtreamClient(address: baseURL, configuration: nil)
        try await client.ensureCatalog("live")
        _ = try await client.delivery("live:10")

        let guideFinished = OSAllocatedUnfairLock(initialState: false)
        let guideTask = Task.detached(priority: .userInitiated) {
            let document = try await client.guideDocument(from: guideURL, retainsRawResponse: false)
            guideFinished.withLock { $0 = true }
            return document
        }

        let startedDownloading = await waitForSemaphore(chunkStarted, description: "XMLTV download started streaming")
        XCTAssertTrue(startedDownloading)

        var latenciesMS: [Double] = []
        latenciesMS.reserveCapacity(10)
        var completedWhileStreaming = 0
        for _ in 0..<10 {
            let start = ContinuousClock.now
            let delivery = try await client.delivery("live:10")
            latenciesMS.append(Self.milliseconds(start.duration(to: .now)))
            XCTAssertTrue(delivery.url.path.hasSuffix("/live/fixture-user/fixture-password/10.ts"))
            XCTAssertEqual(delivery.headers["X-Fixture"], "ok")
            if !guideFinished.withLock({ $0 }) { completedWhileStreaming += 1 }
        }

        let document = try await guideTask.value
        XCTAssertEqual(document.data.count, xmltv.count)
        XCTAssertGreaterThan(completedWhileStreaming, 0, "Expected delivery calls to complete while XMLTV was still streaming")

        let sorted = latenciesMS.sorted()
        let p95Index = min(sorted.count - 1, max(0, Int(ceil(0.95 * Double(sorted.count))) - 1))
        let p95 = sorted[p95Index]
        if (try? await PerformanceProbe.requireEnabled()) != nil {
            XCTAssertLessThan(p95, 100.0, "delivery(_:) p95 during active XMLTV download was \(String(format: "%.2f", p95)) ms")
        }
    }

    // MARK: - 2. Reproducible Performance Benchmarks

    func testBenchmarkXMLTVAndCatalogStreamingThroughput() async throws {
        try await PerformanceProbe.requireEnabled()
        // a) 20 MB plain XMLTV download
        let xmltv = Self.xmltvPayload(approximateBytes: 20 * 1_024 * 1_024)
        let xmltvServer = try IPTVTestHTTPServer { _ in
            .init(data: xmltv, headers: ["Content-Type": "application/xml"], chunkSize: 65_536)
        }
        addTeardownBlock { await xmltvServer.stop() }
        let xmltvURL = try await xmltvServer.start().appendingPathComponent("guide-20mb.xml")
        let xmltvCredential = try IPTVCredential(mode: .playlist, address: xmltvURL)
        let xmltvClient = try IPTVClient(credential: xmltvCredential, directory: try temporaryDirectory())
        addTeardownBlock { await xmltvClient.cancel() }

        let xmltvStart = ContinuousClock.now
        let document = try await xmltvClient.guideDocument(from: xmltvURL, retainsRawResponse: false)
        let xmltvMS = Self.milliseconds(xmltvStart.duration(to: .now))
        XCTAssertEqual(document.data.count, xmltv.count)
        let xmltvMBps = (Double(xmltv.count) / 1_048_576.0) / max(0.000_001, xmltvMS / 1_000.0)
        print(String(format: "IPTV_BENCH metric=xmltv_20mb_ms value=%.2f mbps=%.2f", xmltvMS, xmltvMBps))
        await xmltvServer.stop()

        // b) 10,000-channel M3U playlist import
        let m3uCount = 10_000
        let m3uData = Self.m3uPlaylistData(channelCount: m3uCount)
        let m3uServer = try IPTVTestHTTPServer { _ in
            .init(data: m3uData, headers: ["Content-Type": "audio/x-mpegurl"], chunkSize: 65_536)
        }
        addTeardownBlock { await m3uServer.stop() }
        let m3uURL = try await m3uServer.start().appendingPathComponent("playlist-10k.m3u")
        let m3uCredential = try IPTVCredential(mode: .playlist, address: m3uURL)
        let m3uClient = try IPTVClient(credential: m3uCredential, directory: try temporaryDirectory())
        addTeardownBlock { await m3uClient.cancel() }

        let m3uStart = ContinuousClock.now
        let m3uChannels = try await m3uClient.liveChannels()
        let m3uMS = Self.milliseconds(m3uStart.duration(to: .now))
        XCTAssertEqual(m3uChannels.count, m3uCount)
        let m3uRate = Double(m3uCount) / max(0.000_001, m3uMS / 1_000.0)
        print(String(format: "IPTV_BENCH metric=m3u_10k_import_ms value=%.2f items_per_s=%.1f", m3uMS, m3uRate))
        await m3uServer.stop()

        // c) 5,000-channel Xtream JSON catalog import
        let xtreamCount = 5_000
        let xtreamLive = Self.xtreamLiveJSON(count: xtreamCount)
        let authData = Data(#"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["m3u8","ts"]}}"#.utf8)
        let categoriesData = Data(#"[{"category_id":"1","category_name":"General"}]"#.utf8)
        let xtreamServer = try IPTVTestHTTPServer { request in
            if request.contains("action=get_live_streams") {
                return .init(data: xtreamLive, headers: ["Content-Type": "application/json"], chunkSize: 65_536)
            }
            if request.contains("action=get_live_categories") {
                return .init(data: categoriesData, headers: ["Content-Type": "application/json"])
            }
            if request.contains("action=") {
                return .init(data: Data("[]".utf8), headers: ["Content-Type": "application/json"])
            }
            return .init(data: authData, headers: ["Content-Type": "application/json"])
        }
        addTeardownBlock { await xtreamServer.stop() }
        let xtreamBase = try await xtreamServer.start()
        let xtreamClient = try makeXtreamClient(address: xtreamBase, configuration: nil)

        let xtreamStart = ContinuousClock.now
        let xtreamChannels = try await xtreamClient.liveChannels()
        let xtreamMS = Self.milliseconds(xtreamStart.duration(to: .now))
        XCTAssertEqual(xtreamChannels.count, xtreamCount)
        let xtreamRate = Double(xtreamCount) / max(0.000_001, xtreamMS / 1_000.0)
        print(String(format: "IPTV_BENCH metric=xtream_5k_import_ms value=%.2f items_per_s=%.1f", xtreamMS, xtreamRate))
        await xtreamServer.stop()
    }

    func testBenchmarkHotDeliveryAndSavedGuideReads() async throws {
        try await PerformanceProbe.requireEnabled()
        let channelCount = 2_000
        Self.installXtreamFixture(liveCount: channelCount)
        let client = try makeXtreamClient()
        try await client.ensureCatalog("live")
        // Warm auth, lineup snapshot, and saved guide publication.
        _ = try await client.delivery("live:1")
        _ = try await client.savedGuideInputsOffActor()

        // a) 200 sequential hot delivery calls
        let deliveryStart = ContinuousClock.now
        for index in 0..<200 {
            let id = "live:\((index % channelCount) + 1)"
            let delivery = try await client.delivery(id)
            XCTAssertTrue(delivery.url.path.hasSuffix("/\((index % channelCount) + 1).ts"))
        }
        let deliveryMS = Self.milliseconds(deliveryStart.duration(to: .now))
        let deliveryAvgUS = (deliveryMS * 1_000.0) / 200.0
        print(String(format: "IPTV_BENCH metric=hot_delivery_200_ms value=%.2f avg_us=%.1f", deliveryMS, deliveryAvgUS))

        // b) 200 sequential warm savedGuideInputsOffActor() calls
        let warmStart = ContinuousClock.now
        for _ in 0..<200 {
            let inputs = try await client.savedGuideInputsOffActor()
            XCTAssertEqual(inputs?.lineup.ordered.count, channelCount)
        }
        let warmMS = Self.milliseconds(warmStart.duration(to: .now))
        let warmAvgUS = (warmMS * 1_000.0) / 200.0
        print(String(format: "IPTV_BENCH metric=warm_guide_read_200_ms value=%.2f avg_us=%.1f", warmMS, warmAvgUS))

        // c) Cold savedGuideInputsOffActor() with 4 concurrent callers after idle suspension
        #if DEBUG
        await client.simulateIdleSuspensionForTesting()
        let counter = ProbeCounter()
        let coldStart = ContinuousClock.now
        let counts: [Int] = try await IPTVLineupProbe.$record.withValue({ counter.record($0) }) {
            try await withThrowingTaskGroup(of: Int?.self) { group in
                for _ in 0..<4 {
                    group.addTask {
                        try await client.savedGuideInputsOffActor()?.lineup.ordered.count
                    }
                }
                var collected: [Int] = []
                for try await count in group {
                    if let count { collected.append(count) }
                }
                return collected
            }
        }
        let coldMS = Self.milliseconds(coldStart.duration(to: .now))
        XCTAssertEqual(counts, Array(repeating: channelCount, count: 4))
        print(String(format: "IPTV_BENCH metric=cold_guide_4way_ms value=%.2f scans=%d", coldMS, counter.count(.fullClientMaps)))
        #endif
    }

    // MARK: - 3. Edge-Case Correctness Tests

    func testGuideDownload304NotModifiedAndConditionalFallbackOverChunkedHTTP() async throws {
        let payload = Self.xmltvPayload(approximateBytes: 4_096)
        let etag = "\"chunked-v1\""
        let requestCounter = RequestCounter()
        let server = try IPTVTestHTTPServer { request in
            let index = requestCounter.increment()
            let hasIfNoneMatch = request.lowercased().contains("if-none-match:")
            switch index {
            case 1:
                return .init(
                    data: payload,
                    headers: ["ETag": etag, "Cache-Control": "max-age=3600", "Content-Type": "application/xml"],
                    chunkSize: 512,
                    omitContentLength: true
                )
            case 2:
                if hasIfNoneMatch {
                    return .init(
                        status: 304,
                        headers: ["ETag": etag, "Cache-Control": "max-age=3600"],
                        omitContentLength: true
                    )
                }
                return .init(status: 500)
            case 3:
                if hasIfNoneMatch {
                    return .init(status: 412)
                }
                return .init(status: 500)
            default:
                if hasIfNoneMatch {
                    return .init(status: 500)
                }
                return .init(
                    data: payload,
                    headers: ["ETag": etag, "Cache-Control": "max-age=3600", "Content-Type": "application/xml"],
                    chunkSize: 512,
                    omitContentLength: true
                )
            }
        }
        addTeardownBlock { await server.stop() }
        let guideURL = try await server.start().appendingPathComponent("chunked.xml")
        let credential = try IPTVCredential(mode: .playlist, address: guideURL)
        let client = try IPTVClient(credential: credential, directory: try temporaryDirectory())
        addTeardownBlock { await client.cancel() }

        let first = try await client.guideDocument(from: guideURL, retainsRawResponse: false)
        XCTAssertEqual(first.data, payload)
        let metadata = try XCTUnwrap(first.cacheMetadata)
        XCTAssertEqual(metadata.etag, etag)

        let second = try await client.guideResponse(from: guideURL, previous: metadata, retainsRawResponse: false)
        guard case .notModified(let revalidated) = second else {
            return XCTFail("Expected 304 Not Modified response")
        }
        XCTAssertEqual(revalidated.etag, etag)

        let third = try await client.guideResponse(from: guideURL, previous: metadata, retainsRawResponse: false)
        guard case .document(let fallback) = third else {
            return XCTFail("Expected ordinary fallback document after HTTP 412")
        }
        XCTAssertEqual(fallback.data, payload)
        XCTAssertEqual(requestCounter.current, 4, "Initial 200, 304 revalidation, 412 conditional attempt, ordinary fallback 200")
    }

    func testGuideDownloadRejectsOversizedPlainAndGzipPayloads() async throws {
        let server = try IPTVTestHTTPServer { request in
            if request.contains("/plain-oversized.xml") {
                return .init(
                    data: Data(),
                    headers: [
                        "Content-Type": "application/xml",
                        "Content-Length": String(XMLTVResourceLimits.expandedBytes + 1),
                    ],
                    omitContentLength: true
                )
            }
            if request.contains("/gzip-oversized.xml.gz") {
                return .init(
                    data: Data([0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00]),
                    headers: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(XMLTVResourceLimits.compressedBytes + 1),
                    ],
                    chunkSize: 16,
                    omitContentLength: true,
                    holdOpenAfterBody: .seconds(2)
                )
            }
            return .init(status: 404)
        }
        addTeardownBlock { await server.stop() }
        let baseURL = try await server.start()
        let plainURL = baseURL.appendingPathComponent("plain-oversized.xml")
        let gzipURL = baseURL.appendingPathComponent("gzip-oversized.xml.gz")

        let plainClient = try IPTVClient(
            credential: IPTVCredential(mode: .playlist, address: plainURL),
            directory: try temporaryDirectory()
        )
        addTeardownBlock { await plainClient.cancel() }
        do {
            _ = try await plainClient.guideDocument(from: plainURL, retainsRawResponse: false)
            XCTFail("Expected guideTooLarge for oversized plain Content-Length")
        } catch {
            XCTAssertEqual(error as? LiveTVSourceImportError, .guideTooLarge)
        }

        let gzipClient = try IPTVClient(
            credential: IPTVCredential(mode: .playlist, address: gzipURL),
            directory: try temporaryDirectory()
        )
        addTeardownBlock { await gzipClient.cancel() }
        do {
            _ = try await gzipClient.guideDocument(from: gzipURL, retainsRawResponse: false)
            XCTFail("Expected guideTooLarge for oversized gzip payload")
        } catch {
            XCTAssertEqual(error as? LiveTVSourceImportError, .guideTooLarge)
        }
    }

    func testGuideDownloadCancellationStopsImmediately() async throws {
        let payload = Self.xmltvPayload(approximateBytes: 256 * 1_024)
        let chunkCount = RequestCounter()
        let firstChunkSent = DispatchSemaphore(value: 0)
        let firstSignal = FirstSignal(firstChunkSent)
        let server = try IPTVTestHTTPServer(
            beforeBodyChunk: {
                let current = chunkCount.increment()
                if current == 1 {
                    firstSignal.signalOnce()
                } else {
                    try await Task.sleep(for: .seconds(10))
                }
            },
            respond: { _ in
                .init(data: payload, headers: ["Content-Type": "application/xml"], chunkSize: 1_024)
            }
        )
        addTeardownBlock { await server.stop() }
        let guideURL = try await server.start().appendingPathComponent("stalled.xml")
        let client = try IPTVClient(
            credential: IPTVCredential(mode: .playlist, address: guideURL),
            directory: try temporaryDirectory()
        )
        addTeardownBlock { await client.cancel() }

        let downloadTask = Task.detached(priority: .userInitiated) {
            try await client.guideDocument(from: guideURL, retainsRawResponse: false)
        }
        let didStart = await waitForSemaphore(firstChunkSent, description: "Stalled XMLTV stream sent first chunk")
        XCTAssertTrue(didStart)

        let cancelStarted = ContinuousClock.now
        downloadTask.cancel()
        do {
            _ = try await downloadTask.value
            XCTFail("Expected cancelled guide download to throw")
        } catch {
            let isCancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
            XCTAssertTrue(isCancelled, "Expected cancellation error, got \(error)")
        }
        let elapsedMS = Self.milliseconds(cancelStarted.duration(to: .now))
        if (try? await PerformanceProbe.requireEnabled()) != nil {
            XCTAssertLessThan(elapsedMS, 2_000.0, "Guide download cancellation took \(String(format: "%.1f", elapsedMS)) ms")
        }
    }

    func testOffActorReadsRespectStorageSuspensionAndRevokedGuide() async throws {
        Self.installXtreamFixture(liveCount: 20)
        let lifecycle = ApplicationStorageLifecycle()
        let client = try makeXtreamClient(storageLifecycle: lifecycle)
        try await client.ensureCatalog("live")

        let warmRaw = try await client.savedGuideInputsOffActor()
        let warmInputs = try XCTUnwrap(warmRaw)
        XCTAssertEqual(warmInputs.lineup.ordered.count, 20)
        let warmDelivery = try await client.delivery("live:10")
        XCTAssertTrue(warmDelivery.url.path.hasSuffix("/live/fixture-user/fixture-password/10.ts"))

        // Revoke saved guide answers.
        await client.discardGuideAnswers()
        let revokedInputs = try await client.savedGuideInputsOffActor()
        XCTAssertNil(revokedInputs)
        if case .blocked = try client.publishedSavedGuideInputsLookup() {
            // Expected.
        } else {
            XCTFail("Expected publishedSavedGuideInputsLookup() to return .blocked after discardGuideAnswers()")
        }

        // Re-authenticate to clear revocation.
        try await client.authenticate()
        let restoredAfterAuthRaw = try await client.savedGuideInputsOffActor()
        let restoredAfterAuth = try XCTUnwrap(restoredAfterAuthRaw)
        XCTAssertEqual(restoredAfterAuth.lineup.ordered.count, 20)

        // Suspend storage lifecycle.
        await lifecycle.setApplicationActive(false, revision: 1)
        do {
            _ = try await client.savedGuideInputsOffActor()
            XCTFail("savedGuideInputsOffActor() must throw CancellationError while storage lifecycle is inactive")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        do {
            _ = try await client.delivery("live:10")
            XCTFail("delivery(_:) must throw CancellationError while storage lifecycle is inactive")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        // Resume storage lifecycle.
        await lifecycle.setApplicationActive(true, revision: 2)
        let restoredAfterResumeRaw = try await client.savedGuideInputsOffActor()
        let restoredAfterResume = try XCTUnwrap(restoredAfterResumeRaw)
        XCTAssertEqual(restoredAfterResume.lineup.ordered.count, 20)
        let resumedDelivery = try await client.delivery("live:10")
        XCTAssertTrue(resumedDelivery.url.path.hasSuffix("/live/fixture-user/fixture-password/10.ts"))

        // Cancel client permanently.
        await client.cancel()
        let cancelledInputs = try await client.savedGuideInputsOffActor()
        XCTAssertNil(cancelledInputs)
        if case .blocked = try client.publishedSavedGuideInputsLookup() {
            // Expected.
        } else {
            XCTFail("Expected publishedSavedGuideInputsLookup() to return .blocked after cancel()")
        }
    }
}
