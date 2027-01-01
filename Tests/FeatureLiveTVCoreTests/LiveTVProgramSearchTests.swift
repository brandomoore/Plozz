#if DEBUG
import Foundation
import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVProgramSearchTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_767_225_600)

    func testFirstProgrammeSearchScopeForLargeLineup() {
        let kinds: [LiveTVSource] = [.jellyfin, .plex, .emby, .iptv, .plozz]
        let channels = (0..<10_000).map { channel("channel-\($0)", source: kinds[$0 % kinds.count]) }
        let model = LiveTVModel(now: now, channels: channels)
        model.query = "Hockey"
        // No eligibility read before this point: a repeated projection must not stand in for first-search work.
        let clock = ContinuousClock()
        let start = clock.now
        let cold = model.programmeSearchChannelIDs
        let coldTime = start.duration(to: clock.now)
        let repeatedStart = clock.now
        let repeated = model.programmeSearchChannelIDs
        let repeatedTime = repeatedStart.duration(to: clock.now)
        func milliseconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
        }
        print("PROGRAMME_SEARCH_SCOPE channels=10000 cold_ms=\(milliseconds(coldTime)) repeated_ms=\(milliseconds(repeatedTime))")
        XCTAssertEqual(cold, Set(channels.map(\.id)), "Programme search must not use the channel-name query as its scope.")
        XCTAssertEqual(repeated, cold)
        model.source = .plex
        XCTAssertEqual(model.programmeSearchChannelIDs, Set(channels.filter { $0.source == .plex }.map(\.id)))
    }

    func testProgrammeSearchScopeReflectsFilterChangesWithoutRememberingAnEarlierAnswer() throws {
        let channels = ["first", "second"].map { id in
            LiveTVChannel(
                id: id, number: 1, name: id, category: "Régional", symbol: "tv", accent: 0, source: .jellyfin,
                tagline: "", playlistSourceID: "server", language: "French", country: "Canada")
        }
        let model = LiveTVModel(now: now, channels: channels)
        model.category = "REGIONAL"
        model.language = "FRENCH"
        model.country = "CANADA"
        model.playlistSourceID = "server"
        XCTAssertEqual(model.programmeSearchChannelIDs, ["first", "second"])
        model.language = "English"
        XCTAssertTrue(model.programmeSearchChannelIDs.isEmpty)
        model.language = nil
        model.country = "USA"
        XCTAssertTrue(model.programmeSearchChannelIDs.isEmpty)
        model.country = nil
        model.playlistSourceID = "another-server"
        XCTAssertTrue(model.programmeSearchChannelIDs.isEmpty)
        model.playlistSourceID = nil
        model.favoritesOnly = true
        XCTAssertTrue(model.programmeSearchChannelIDs.isEmpty)
        model.toggleFavorite("first")
        XCTAssertEqual(model.programmeSearchChannelIDs, ["first"])
        model.guideOnly = true
        XCTAssertTrue(model.programmeSearchChannelIDs.isEmpty)
        try model.replacePrograms([program("slot", channelID: "first", title: "Hockey")])
        XCTAssertEqual(model.programmeSearchChannelIDs, ["first"])
        model.setScanHiddenChannelIDs(["first"])
        XCTAssertTrue(model.programmeSearchChannelIDs.isEmpty)
        model.setScanHiddenChannelIDs([])
        XCTAssertEqual(model.programmeSearchChannelIDs, ["first"])
    }

    func testGeneratedSearchLoadsRequestedRangeRatherThanPublishedWindow() async throws {
        let imports = LiveTVImportModel(loader: ProgramSearchNoNetworkLoader())
        let model = LiveTVModel(now: now, channels: [])
        let channels = [channel("library", source: .plozz), channel("hidden", source: .plozz)]
        try imports.setGeneratedCatalog(
            channels: channels,
            programs: [program("cached", channelID: "library", title: "Stale Needle")], into: model
        )
        model.setScanHiddenChannelIDs(["hidden"])
        let requestedRange = DateInterval(start: now.addingTimeInterval(2 * 86_400), duration: 3_600)
        let expected = program("future", channelID: "library", title: "Future Needle", offset: 2 * 86_400)
        var calls = 0
        imports.generatedProgramLoader = { ids, range, _, _ in
            calls += 1
            XCTAssertEqual(ids, ["library"])
            XCTAssertEqual(range, requestedRange)
            return [expected]
        }
        let found = try await imports.searchPrograms(
            query: "Needle", range: requestedRange, allowedChannelIDs: Set(channels.map(\.id)), catalog: model
        )
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(found, [expected])
        XCTAssertEqual(model.currentProgram(for: "library")?.title, "Stale Needle",
                       "Searching must not replace the visible guide window.")
    }

    func testGeneratedLoaderFailureIsNotReportedAsAnEmptySuccessfulSearch() async throws {
        let imports = LiveTVImportModel(loader: ProgramSearchNoNetworkLoader())
        let model = LiveTVModel(now: now, channels: [])
        try imports.setGeneratedCatalog(channels: [channel("library", source: .plozz)], programs: [], into: model)
        imports.generatedProgramLoader = { _, _, _, _ in throw LiveTVCacheError.unavailable }
        do {
            _ = try await imports.searchPrograms(
                query: "Needle", range: .init(start: now, duration: 3_600), catalog: model
            )
            XCTFail("Schedule errors must surface to the search UI.")
        } catch {
            XCTAssertEqual(error as? LiveTVCacheError, .unavailable)
        }
    }

    func testExplicitSearchIDsCannotReintroduceManuallyOrScanHiddenChannels() async throws {
        let channels = [channel("manual", source: .plex), channel("scan", source: .plozz), channel("shown", source: .emby)]
        let model = LiveTVModel(now: now, channels: channels)
        try model.replacePrograms(channels.map { program($0.id, channelID: $0.id, title: "Needle") })
        XCTAssertTrue(model.hideChannel(channels[0]))
        model.setScanHiddenChannelIDs(["scan"])
        let imports = LiveTVImportModel(loader: ProgramSearchNoNetworkLoader())
        let results = try await imports.searchPrograms(
            query: "Needle", range: .init(start: now, duration: 3_600),
            allowedChannelIDs: Set(channels.map(\.id)), catalog: model
        )
        XCTAssertEqual(results.map(\.channelID), ["shown"])
    }

    func testPublishedCachedServerAndLibraryProgrammesAreSearchableWithoutIPTVOrNetworking() async throws {
        let kinds: [LiveTVSource] = [.jellyfin, .plex, .emby, .plozz, .iptv]
        let channels = kinds.map { channel($0.rawValue, source: $0) }
        let model = LiveTVModel(now: now, channels: channels)
        try model.replacePrograms(channels.map { program($0.id, channelID: $0.id, title: "Morning Report") })
        let loader = ProgramSearchNoNetworkLoader()
        let imports = LiveTVImportModel(loader: loader)
        let found = try await imports.searchPrograms(
            query: "mor rep", range: .init(start: now, duration: 3_600),
            allowedChannelIDs: model.programmeSearchChannelIDs, catalog: model
        )
        XCTAssertEqual(Set(found.map(\.channelID)), ["jellyfin", "plex", "emby", "plozz"])
        let requests = await loader.requests
        XCTAssertEqual(requests, 0)
    }

    func testNativeAllowedIDsAreAppliedBeforeTheResultLimit() async throws {
        let model = LiveTVModel(now: now, channels: [
            channel("denied", source: .plex), channel("allowed", source: .plozz)
        ])
        let early = (0..<600).map {
            program("early-\($0)", channelID: "denied", title: "Needle", offset: Double($0))
        }
        try model.replacePrograms(early + [program("wanted", channelID: "allowed", title: "Needle", offset: 1_000)])
        let imports = LiveTVImportModel(loader: ProgramSearchNoNetworkLoader())
        let found = try await imports.searchPrograms(
            query: "Needle", range: .init(start: now, duration: 7_200), limit: 1,
            allowedChannelIDs: ["allowed"], catalog: model
        )
        XCTAssertEqual(found.map(\.id), ["wanted"])
    }

    func testGeneratedSchedulePublicationAdvancesSearchRevisionAndReplacesTitles() async throws {
        let imports = LiveTVImportModel(loader: ProgramSearchNoNetworkLoader())
        let model = LiveTVModel(now: now, channels: [])
        let channel = channel("library", source: .plozz)
        let initial = program("slot", channelID: channel.id, title: "Old title")
        try imports.setGeneratedCatalog(channels: [channel], programs: [initial], into: model)
        let revision = imports.catalogRevision
        let modelRevision = model.catalogRevision
        let first = try await imports.searchPrograms(
            query: "Old", range: .init(start: now, duration: 3_600), catalog: model
        )
        XCTAssertEqual(first.map(\.id), ["slot"], "Published/native duplicates must be coalesced.")
        try imports.setGeneratedCatalog(
            channels: [channel], programs: [program("slot", channelID: channel.id, title: "Replacement")], into: model
        )
        XCTAssertGreaterThan(imports.catalogRevision, revision)
        XCTAssertGreaterThan(model.catalogRevision, modelRevision)
        let obsolete = try await imports.searchPrograms(
            query: "Old", range: .init(start: now, duration: 3_600), catalog: model
        )
        let current = try await imports.searchPrograms(
            query: "Replacement", range: .init(start: now, duration: 3_600), catalog: model
        )
        XCTAssertTrue(obsolete.isEmpty)
        XCTAssertEqual(current.map(\.title), ["Replacement"])
    }

    func testUnchangedProgrammePublicationDoesNotAdvanceModelRevision() throws {
        let model = LiveTVModel(now: now, channels: [channel("native", source: .emby)])
        let programs = [program("slot", channelID: "native", title: "Title")]
        try model.replacePrograms(programs)
        let revision = model.catalogRevision
        try model.replacePrograms(programs)
        XCTAssertEqual(model.catalogRevision, revision)
    }

    func testBoundedMergeKeepsEarliestDistinctResultsInStableOrder() {
        let programs = (0..<1_000).map {
            program("slot-\($0)", channelID: "native", title: "Title", offset: Double($0 % 37))
        }
        var result = LiveTVProgramSearchResults(limit: 17)
        for program in programs.reversed() { result.insert(program); result.insert(program) }
        let expected = programs.sorted { ($0.start, $0.id) < ($1.start, $1.id) }.prefix(17)
        XCTAssertEqual(result.sorted, Array(expected))
        var empty = LiveTVProgramSearchResults(limit: 0)
        empty.insert(programs[0])
        XCTAssertTrue(empty.sorted.isEmpty)
    }

    func testSearchMatcherUsesBoundedCaseInsensitiveWordPrefixes() {
        XCTAssertTrue(LiveTVProgramSearchMatcher("morn réport").matches("MORNING regional report"))
        XCTAssertFalse(LiveTVProgramSearchMatcher("missing").matches("Morning report"))
        XCTAssertFalse(LiveTVProgramSearchMatcher(" ... ").matches("Anything"))
        XCTAssertEqual(LiveTVProgramSearchMatcher(String(repeating: "word ", count: 1_000)).tokens.count, 12)
    }

    func testSectionsPutChannelsAiringTheSearchFirstOncePerChannel() {
        let programs = [
            program("later", channelID: "tsn", title: "NHL Hockey", offset: 7_200),
            program("now-tsn", channelID: "tsn", title: "NHL Hockey", offset: -600),
            program("now-tsn-2", channelID: "tsn", title: "Hockey Tonight", offset: -300),
            program("now-sn", channelID: "sn", title: "Hockey Night in Canada", offset: -60),
            program("ended", channelID: "cbc", title: "Hockey Classics", offset: -3_600),
            detailed("talk", channelID: "sn1", title: "Sports Talk", offset: -60, description: "Hockey trade rumours")
        ]
        let sections = LiveTVProgramSearchSections(programs: programs, query: "find channels with hockey", now: now)
        XCTAssertEqual(sections.onNow.map(\.id), ["now-tsn", "now-sn"])
        XCTAssertEqual(sections.named.map(\.id), ["later", "now-tsn-2", "ended"])
        XCTAssertEqual(sections.mentioned.map(\.id), ["talk"], "A mention in the details never claims the channel is showing it.")
    }

    func testSectionsReadDictatedProgrammeNames() {
        let programs = [
            program("rookie", channelID: "ctv", title: "The Rookie", offset: -60),
            program("rookie-later", channelID: "ctv", title: "The Rookie", offset: 3_600)
        ]
        let sections = LiveTVProgramSearchSections(programs: programs, query: "Show me The Rookie.", now: now)
        XCTAssertEqual(sections.onNow.map(\.id), ["rookie"])
        XCTAssertEqual(sections.named.map(\.id), ["rookie-later"])
        XCTAssertTrue(LiveTVProgramSearchSections(programs: [], query: "the rookie", now: now).isEmpty)
    }

    private func detailed(
        _ id: String, channelID: String, title: String, offset: TimeInterval, description: String
    ) -> LiveTVProgram {
        .init(
            id: id, channelID: channelID, title: title, subtitle: "",
            start: now.addingTimeInterval(offset), end: now.addingTimeInterval(offset + 3_600),
            details: LiveTVProgramDetails(description: description)
        )
    }

    private func channel(_ id: String, source: LiveTVSource) -> LiveTVChannel {
        .init(id: id, number: 1, name: id, category: "Test", symbol: "tv", accent: 0, source: source, tagline: "Test")
    }

    private func program(
        _ id: String, channelID: String, title: String, offset: TimeInterval = 0
    ) -> LiveTVProgram {
        .init(
            id: id, channelID: channelID, title: title, subtitle: "",
            start: now.addingTimeInterval(offset), end: now.addingTimeInterval(offset + 3_600)
        )
    }
}

actor ProgramSearchNoNetworkLoader: LiveTVSourceLoading {
    private(set) var requests = 0
    func loadPlaylist(from url: URL) async throws -> LiveTVPlaylistImport {
        requests += 1
        throw LiveTVSourceImportError.downloadFailed
    }
    func loadGuide(from url: URL, channels: [LiveTVChannel], now: Date) async throws -> LiveTVGuideImport {
        requests += 1
        throw LiveTVSourceImportError.downloadFailed
    }
}
#endif
