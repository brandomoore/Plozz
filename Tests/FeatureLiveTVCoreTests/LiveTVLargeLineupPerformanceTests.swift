import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore
@testable import TestSupportPerformance

@MainActor
final class LiveTVLargeLineupPerformanceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testPerformanceLargeLineup() async throws {
        try PerformanceProbe.requireEnabled()
        let small = lineup(count: 30)
        let large = lineup(count: 41_000)
        try await PerformanceProbe.measure(self, scenario: "live-tv-large-lineup") {
            try await self.journey(small, guideChannels: 12, suffix: "30").merging(
                self.journey(large, guideChannels: 3_000, suffix: "41000")
            ) { _, latest in latest }
        }
    }

    private func journey(
        _ lineup: [ServerLiveTVChannel], guideChannels: Int, suffix: String
    ) async throws -> [String: Int] {
        let source = LiveTVServerSource(id: "server", name: "Server", accountID: "account")
        let provider = LargeLineupProvider(channels: lineup, now: now)
        let context = LiveTVAuthorizedServerProvider(
            accountID: source.accountID, authorizationID: "profile", kind: .iptv, provider: provider
        )
        let imports = LiveTVImportModel(
            configuration: .init(servers: [source]), serverProviderResolver: { _ in context }
        )
        let model = LiveTVModel(now: now, channels: [])
        var result: [String: Int] = [:]

        var opened = 0
        result["openStallMicroseconds"] = await longestMainActorStall {
            opened = await microseconds { await imports.restoreCachedServerCatalogs(into: model) }
        }
        result["openMicroseconds"] = opened
        XCTAssertEqual(model.visibleChannels.count, lineup.count)
        XCTAssertEqual(imports.serverSources.first?.phase, .loaded)

        var matches = 0
        var keystrokes: [Int] = []
        for query in ["s", "sp", "spo", "spor", "sport", "sports"] {
            keystrokes.append(await microseconds { model.query = query })
            matches += model.visibleChannels.count
        }
        model.query = ""
        result["searchMicroseconds"] = keystrokes.reduce(0, +)
        result["searchSlowestKeyMicroseconds"] = keystrokes.max()
        result["searchMatches"] = matches

        let category = try XCTUnwrap(model.categories.first { $0.hasPrefix("Sports") })
        model.category = category
        var scope = Set<String>()
        result["programmeScopeMicroseconds"] = await microseconds { scope = model.programmeSearchChannelIDs }
        XCTAssertEqual(scope, Set(model.visibleChannels.map(\.id)))
        model.category = nil

        let ids = model.visibleChannels.map(\.id)
        let end = now.addingTimeInterval(21_600)
        await imports.reloadServerGuides(channelIDs: Array(ids.prefix(guideChannels)), from: now, to: end, into: model)
        let batches = stride(from: guideChannels, to: min(ids.count, guideChannels + 120), by: 12).map {
            Array(ids[$0..<min($0 + 12, ids.count)])
        }
        func guideBatches(force: Bool) async -> Int {
            var elapsed = 0
            for batch in batches {
                elapsed += await microseconds {
                    await imports.reloadServerGuides(channelIDs: batch, from: now, to: end, into: model, force: force)
                }
            }
            return elapsed / batches.count
        }
        result["guideBatchMicroseconds"] = await guideBatches(force: false)
        result["guideRepeatMicroseconds"] = await guideBatches(force: true)
        result["programmes"] = imports.programCount
        XCTAssertEqual(imports.programCount, min(ids.count, guideChannels + 120) * LargeLineupProvider.programmesPerChannel)
        for id in [ids[0], ids[guideChannels]] { XCTAssertNotNil(model.currentProgram(for: id)) }

        let tagged = model.channels.enumerated().map { index, channel in
            LiveTVChannel(
                id: channel.id, number: channel.number, name: channel.name, category: channel.category,
                symbol: channel.symbol, accent: channel.accent, source: .iptv, tagline: "",
                language: ["English", "français", "Deutsch", "español"][index % 4],
                country: ["US", "France", "Deutschland", "España", "GB"][index % 5], groups: channel.groups
            )
        }
        let organized = LiveTVModel(now: now, channels: tagged)
        result["hideChannelMicroseconds"] = await microseconds { _ = organized.hideChannel(tagged[0]) }
        XCTAssertEqual(organized.visibleChannels.count, tagged.count - 1)
        return Dictionary(uniqueKeysWithValues: result.map { ("\($0.key)\(suffix)", $0.value) })
    }

    private func microseconds(_ work: () async -> Void) async -> Int {
        let start = ContinuousClock.now
        await work()
        return Int(start.duration(to: .now) / .microseconds(1))
    }

    private func longestMainActorStall(_ work: () async -> Void) async -> Int {
        let (started, startSignal) = AsyncStream<Void>.makeStream()
        let (finished, finishSignal) = AsyncStream<Int>.makeStream()
        let stop = DispatchSemaphore(value: 0)
        let pings = Thread {
            var longest = Duration.zero
            repeat {
                let start = ContinuousClock.now
                DispatchQueue.main.sync {}
                longest = max(longest, start.duration(to: .now))
                startSignal.finish()
            } while stop.wait(timeout: .now()) == .timedOut
            finishSignal.yield(Int(longest / .microseconds(1)))
            finishSignal.finish()
        }
        pings.qualityOfService = .userInteractive
        pings.start()
        for await _ in started {}
        await work()
        stop.signal()
        return await finished.reduce(0, +)
    }

    private func lineup(count: Int) -> [ServerLiveTVChannel] {
        let themes = ["Sports", "News", "Movies", "Kids", "Música", "Documentary", "Кино", "Régional"]
        return (0..<count).map { index in
            let theme = themes[index % themes.count]
            return ServerLiveTVChannel(
                id: "channel-\(index)", name: "US| \(theme) Channel \(index) HD", number: String(index + 1),
                groups: ["\(theme) \(index % 320 / 8)"]
            )
        }
    }
}

private actor LargeLineupProvider: ServerLiveTVProviding {
    static let programmesPerChannel = 6
    nonisolated let usesPerChannelLiveTVGuide = true
    private let channels: [ServerLiveTVChannel]
    private let now: Date

    init(channels: [ServerLiveTVChannel], now: Date) {
        self.channels = channels
        self.now = now
    }

    func cachedLiveTVCatalog() async throws -> ServerLiveTVCatalogSnapshot? {
        .init(channels: channels, supportsGuide: true)
    }

    func liveTVAvailability() async throws -> ServerLiveTVAvailability {
        .init(status: .available, channelCount: channels.count, supportsGuide: true)
    }

    func liveTVChannels() async throws -> [ServerLiveTVChannel] { channels }

    func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] {
        channelIDs.flatMap { id in
            (0..<Self.programmesPerChannel).map { slot in
                ServerLiveTVProgramme(
                    id: "\(id)-\(slot)", channelID: id, title: "Programme \(slot)",
                    startDate: now.addingTimeInterval(TimeInterval(slot) * 3_600),
                    endDate: now.addingTimeInterval(TimeInterval(slot + 1) * 3_600)
                )
            }
        }
    }

    func liveTVGuide(
        channelIDs: [String], from: Date, to: Date, onPreview: ServerLiveTVGuidePreview?
    ) async throws -> [ServerLiveTVProgramme] {
        let rows = try await liveTVGuide(channelIDs: channelIDs, from: from, to: to)
        try await onPreview?(rows)
        return rows
    }

    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease {
        throw ServerLiveTVError.unsupportedPlaybackMode
    }
}
