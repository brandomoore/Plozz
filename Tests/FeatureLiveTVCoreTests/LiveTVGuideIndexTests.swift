import CoreModels
import CoreNetworking
import CryptoKit
import Foundation
import SQLite3
import Synchronization
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVGuideIndexTests: XCTestCase {
    func testForegroundWaiterReceivesExistingFlightProgressAndParserStageTotals() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let url = url
        let range = range
        let download = HeldDownload(response(document()))
        let first = Task {
            try await index.programs(from: url, catalog: channels, channels: channels, range: range) {
                ServerLiveTVGuideProgress.report?(.init(stage: .downloading, completed: 50, total: 100))
                return try await download.get()
            }
        }
        await download.waitUntilStarted()
        let events = Mutex<[ServerLiveTVGuideProgress]>([])
        let second = Task {
            try await ServerLiveTVGuideProgress.$report.withValue({ value in events.withLock { $0.append(value) } }) {
                try await index.programs(from: url, catalog: channels, channels: channels, range: range) {
                    XCTFail("Joining a guide must not download again.")
                    return try await download.get()
                }
            }
        }
        await index.waitForWaitersForTesting(2)
        XCTAssertEqual(events.withLock { $0.first }, .init(stage: .downloading, completed: 50, total: 100))
        await download.release()
        _ = try await first.value
        _ = try await second.value
        let progress = events.withLock { $0 }
        XCTAssertTrue(progress.contains(.init(stage: .readingGuide, completed: 2)))
        XCTAssertTrue(progress.contains(.init(stage: .preparingListings, completed: 2, total: 2)))
        XCTAssertEqual(progress.last?.stage, .saving)
        let count = await download.count
        XCTAssertEqual(count, 1)
    }

    /// SIRI_LIVE_TV "Unvisited channel, offline": a saved account guide is searched by every programme's words, for
    /// channels whose listings were never requested, without a download; name matches rank above details-only ones.
    func testSavedGuideIsSearchedByNameAndDetailsForChannelsNeverOpened() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache, clock: { [now] in now }, updateInterval: { 3_600 })
        let lineup = [channel("a"), channel("b", guideID: "sport", name: "Sport")]
        let metadata = try httpMetadata()
        let saved = XMLTVDownloadedDocument(
            data: Data("""
            <tv><channel id="news"><display-name>News</display-name></channel>
            <programme channel="news" start="19700101000140 +0000" stop="19700101000300 +0000">
            <title>Cartoon Hour</title><desc>Featuring Pokémon and friends</desc></programme>
            <programme channel="news" start="19700101000300 +0000" stop="19700101000500 +0000">
            <title>Morning Report</title><desc>Headlines</desc></programme>
            <channel id="sport"><display-name>Sport</display-name></channel>
            <programme channel="sport" start="19700101000300 +0000" stop="19700101000500 +0000">
            <title>Pokémon Journeys</title><sub-title>Grey's Day</sub-title></programme></tv>
            """.utf8),
            expiresAt: metadata.expiresAt, permitsPersistence: metadata.permitsPersistence, cacheMetadata: metadata
        )
        // Only channel "a" has ever had listings requested.
        _ = try await index.programs(from: url, catalog: lineup, channels: [lineup[0]], range: range) { saved }
        let window = DateInterval(start: now, duration: 7 * 86_400)
        func search(_ query: String) async throws -> [LiveTVProgram]? {
            try await index.searchPrograms(
                from: url, channels: lineup, query: query, range: window, catalogRevision: nil, pinnedCatalog: { lineup }
            )
        }

        let pokemon = try await search("pokemon")
        XCTAssertEqual(pokemon?.map(\.title), ["Pokémon Journeys", "Cartoon Hour"],
                       "The title match comes first although it starts later; the description match follows.")
        XCTAssertEqual(pokemon?.map(\.channelID), ["b", "a"])
        let bySubtitle = try await search("greys day")
        XCTAssertEqual(bySubtitle?.map(\.title), ["Pokémon Journeys"])
        let byDescription = try await search("headl")
        XCTAssertEqual(byDescription?.map(\.title), ["Morning Report"])
        let missing = try await search("purple")
        XCTAssertEqual(missing, [])

        let listings = try await index.cachedPrograms(
            from: url, channels: [lineup[1]], range: range, catalogRevision: nil, pinnedCatalog: { lineup }
        )
        XCTAssertEqual(listings?.map(\.id), bySubtitle?.map(\.id), "A search result is the same airing the guide lists.")

        let otherLineup = [channel("c", guideID: "sport", name: "Sport")]
        let mismatched = try await index.searchPrograms(
            from: url, channels: otherLineup, query: "pokemon", range: window, catalogRevision: nil,
            pinnedCatalog: { otherLineup }
        )
        XCTAssertNil(mismatched, "A guide saved for another lineup cannot answer for this one.")
        await index.invalidate()
        let invalidated = try await search("pokemon")
        XCTAssertNil(invalidated, "A requested refresh is not answered from the saved copy.")
    }

    /// A lineup read through two saved guides (an account's and an extra one) is searched in both, a search at a time, with
    /// its channels in whatever order a set gives them. Each guide is opened and its stations matched to the lineup once:
    /// searching one guide does not evict the other, and the order of the channels does not make them a different lineup.
    func testSearchingTwoSavedGuidesInTurnMatchesEachGuidesStationsOnce() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache, clock: { [now] in now }, updateInterval: { 3_600 })
        let lineup = [channel("a"), channel("b", guideID: "sport", name: "Sport")]
        let metadata = try httpMetadata()
        func saved(_ title: String) -> XMLTVDownloadedDocument {
            XMLTVDownloadedDocument(
                data: Data("""
                <tv><channel id="news"><display-name>News</display-name></channel>
                <channel id="sport"><display-name>Sport</display-name></channel>
                <programme channel="sport" start="19700101000300 +0000" stop="19700101000500 +0000">
                <title>\(title)</title></programme></tv>
                """.utf8),
                expiresAt: metadata.expiresAt, permitsPersistence: metadata.permitsPersistence, cacheMetadata: metadata
            )
        }
        let extra = URL(string: "https://fixture.test/extra.xml")!
        _ = try await index.programs(from: url, catalog: lineup, channels: lineup, range: range) { saved("Match Day") }
        _ = try await index.programs(from: extra, catalog: lineup, channels: lineup, range: range) { saved("Match Night") }
        let window = DateInterval(start: now, duration: 7 * 86_400)
        func search(_ guide: URL, _ channels: [LiveTVChannel]) async throws -> [String]? {
            try await index.searchPrograms(
                from: guide, channels: channels, query: "match", range: window, catalogRevision: nil,
                pinnedCatalog: { lineup }
            )?.map(\.title)
        }
        let firstDay = try await search(url, lineup)
        let firstNight = try await search(extra, lineup)
        XCTAssertEqual(firstDay, ["Match Day"])
        XCTAssertEqual(firstNight, ["Match Night"])
        let decodes = await fixture.cache.guideDocumentDecodesForTesting
        let matches = await fixture.cache.searchStationMatchesForTesting
        for _ in 0..<2 {
            let day = try await search(url, lineup.reversed())
            let night = try await search(extra, lineup.reversed())
            XCTAssertEqual(day, ["Match Day"])
            XCTAssertEqual(night, ["Match Night"])
        }
        let laterDecodes = await fixture.cache.guideDocumentDecodesForTesting
        let laterMatches = await fixture.cache.searchStationMatchesForTesting
        XCTAssertEqual(laterDecodes, decodes, "Each guide stays open while the other is searched.")
        XCTAssertEqual(laterMatches, matches, "The same channels in another order are matched to the stations once.")
    }

    /// The lineup matched to a saved guide's stations for one search is kept beside the catalogue: after a relaunch the first
    /// search reads it rather than matching thousands of channels again, and finds the same airings.
    func testAReopenedCacheSearchesWithTheStationsMatchedBefore() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let lineup = [channel("a"), channel("b", guideID: "sport", name: "Sport")]
        let metadata = try httpMetadata()
        let saved = XMLTVDownloadedDocument(
            data: Data("""
            <tv><channel id="news"><display-name>News</display-name></channel>
            <channel id="sport"><display-name>Sport</display-name></channel>
            <programme channel="sport" start="19700101000300 +0000" stop="19700101000500 +0000">
            <title>Match Day</title></programme></tv>
            """.utf8),
            expiresAt: metadata.expiresAt, permitsPersistence: metadata.permitsPersistence, cacheMetadata: metadata
        )
        let index = LiveTVGuideIndex(cache: fixture.cache, clock: { [now] in now }, updateInterval: { 3_600 })
        _ = try await index.programs(from: url, catalog: lineup, channels: lineup, range: range) { saved }
        let window = DateInterval(start: now, duration: 7 * 86_400)
        let first = try await index.searchPrograms(
            from: url, channels: lineup, query: "match", range: window, catalogRevision: nil, pinnedCatalog: { lineup })
        XCTAssertEqual(first?.map(\.title), ["Match Day"])
        let matched = await fixture.cache.searchStationMatchesForTesting
        XCTAssertEqual(matched, 1)

        let reopened = fixture.reopen()
        let relaunched = LiveTVGuideIndex(cache: reopened, clock: { [now] in now }, updateInterval: { 3_600 })
        let again = try await relaunched.searchPrograms(
            from: url, channels: lineup.reversed(), query: "match", range: window, catalogRevision: nil,
            pinnedCatalog: { lineup })
        XCTAssertEqual(again?.map(\.id), first?.map(\.id))
        let rematched = await reopened.searchStationMatchesForTesting
        XCTAssertEqual(rematched, 0, "The stations matched before the relaunch are read, not matched again.")

        let otherLineup = lineup + [channel("c", guideID: "sport", name: "Sport 2")]
        _ = try await relaunched.searchPrograms(
            from: url, channels: otherLineup, query: "match", range: window, catalogRevision: nil,
            pinnedCatalog: { lineup })
        let changed = await reopened.searchStationMatchesForTesting
        XCTAssertEqual(changed, 1, "Another lineup is matched afresh.")
    }

    /// "now its even SLOWER search is terrible": the provider's lineup changes between launches, and matching all of it again
    /// took about 3 s. With trusted guide IDs each row is matched on its own, so a changed lineup matches only its new rows.
    func testATrustedSearchMatchesOnlyTheRowsTheLineupGained() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let lineup = [channel("a", guideID: "news", name: "News"), channel("b", guideID: "sport", name: "Sport")]
        let metadata = try httpMetadata()
        let saved = XMLTVDownloadedDocument(
            data: Data("""
            <tv><channel id="news"><display-name>News</display-name></channel>
            <channel id="sport"><display-name>Sport</display-name></channel>
            <programme channel="sport" start="19700101000300 +0000" stop="19700101000500 +0000">
            <title>Match Day</title></programme></tv>
            """.utf8),
            expiresAt: metadata.expiresAt, permitsPersistence: metadata.permitsPersistence, cacheMetadata: metadata
        )
        let index = LiveTVGuideIndex(cache: fixture.cache, clock: { [now] in now }, updateInterval: { 3_600 })
        _ = try await index.programs(from: url, catalog: lineup, channels: lineup, range: range) { saved }
        let window = DateInterval(start: now, duration: 7 * 86_400)
        let first = try await index.searchPrograms(
            from: url, channels: lineup, query: "match", range: window, trustsGuideIDs: true, catalogRevision: nil,
            pinnedCatalog: { lineup })
        XCTAssertEqual(first?.map(\.channelID), ["b"])
        let firstRows = await fixture.cache.searchStationRowsMatchedForTesting
        XCTAssertEqual(firstRows, 2)

        let reopened = fixture.reopen()
        let relaunched = LiveTVGuideIndex(cache: reopened, clock: { [now] in now }, updateInterval: { 3_600 })
        let gained = lineup + [channel("c", guideID: "sport", name: "Sport")]
        let again = try await relaunched.searchPrograms(
            from: url, channels: gained, query: "match", range: window, trustsGuideIDs: true, catalogRevision: nil,
            pinnedCatalog: { lineup })
        XCTAssertEqual(Set(again?.map(\.channelID) ?? []), ["b", "c"])
        let rows = await reopened.searchStationRowsMatchedForTesting
        XCTAssertEqual(rows, 1, "Only the row the lineup gained is matched after the relaunch.")
    }

    /// "nothing matches anything in searching programs": an account guide saved before programme words were indexed has
    /// no `program_text_*` table, and an unchanged guide (304, same digest) is never imported again to gain one. Search
    /// still finds its programmes, from what is saved, without a download.
    func testSavedGuideFromBeforeWordIndexingIsStillSearched() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache, clock: { [now] in now }, updateInterval: { 3_600 })
        let lineup = [channel("a"), channel("b", guideID: "sport", name: "Sport")]
        let metadata = try httpMetadata()
        let saved = XMLTVDownloadedDocument(
            data: Data("""
            <tv><channel id="news"><display-name>News</display-name></channel>
            <programme channel="news" start="19700101000140 +0000" stop="19700101000300 +0000">
            <title>Cartoon Hour</title><desc>Featuring Pokémon and friends</desc></programme>
            <channel id="sport"><display-name>Sport</display-name></channel>
            <programme channel="sport" start="19700101000300 +0000" stop="19700101000500 +0000">
            <title>Hockey Night</title></programme></tv>
            """.utf8),
            expiresAt: metadata.expiresAt, permitsPersistence: metadata.permitsPersistence, cacheMetadata: metadata
        )
        _ = try await index.programs(from: url, catalog: lineup, channels: [lineup[0]], range: range) { saved }
        try fixture.dropProgramTextTables()
        let window = DateInterval(start: now, duration: 7 * 86_400)
        func search(_ query: String) async throws -> [LiveTVProgram]? {
            try await index.searchPrograms(
                from: url, channels: lineup, query: query, range: window, catalogRevision: nil, pinnedCatalog: { lineup }
            )
        }
        let hockey = try await search("hockey")
        XCTAssertEqual(hockey?.map(\.title), ["Hockey Night"])
        XCTAssertEqual(hockey?.map(\.channelID), ["b"])
        let byDescription = try await search("pokemon")
        XCTAssertEqual(byDescription?.map(\.title), ["Cartoon Hour"])
        let missing = try await search("purple")
        XCTAssertEqual(missing, [])
    }

    private let url = URL(string: "https://fixture.test/guide.xml")!
    private let now = Date(timeIntervalSince1970: 100)
    private var range: DateInterval { DateInterval(start: now, duration: 400) }

    private func channel(_ id: String, guideID: String = "news", name: String = "News") -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: 0, name: name, category: "Live TV", symbol: "tv",
            accent: 0, source: .iptv, tagline: "", guideID: guideID
        )
    }

    private func document(title: String = "Bulletin", newsName: String = "News") -> Data {
        Data("""
        <tv><channel id="news"><display-name>\(newsName)</display-name></channel>
        <programme channel="news" start="19700101000140 +0000" stop="19700101000820 +0000">
        <title>\(title)</title><desc>Synopsis</desc></programme>
        <channel id="sport"><display-name>Sport</display-name></channel>
        <programme channel="sport" start="19700101000140 +0000" stop="19700101000820 +0000">
        <title>Match</title></programme></tv>
        """.utf8)
    }

    private func response(_ data: Data, expires: Date = .distantFuture, persists: Bool = true) -> XMLTVDownloadedDocument {
        .init(data: data, expiresAt: expires, permitsPersistence: persists)
    }

    private func httpMetadata(
        headers: [String: String] = ["ETag": "\"v1\""], status: Int = 200,
        previous: XMLTVGuideCacheMetadata? = nil, at time: Date? = nil
    ) throws -> XMLTVGuideCacheMetadata {
        try XMLTVGuideCacheMetadata(
            response: XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)),
            previous: previous, now: time ?? now
        )
    }

    private func httpDocument(
        _ metadata: XMLTVGuideCacheMetadata, title: String = "Bulletin", newsName: String = "News"
    ) -> XMLTVDownloadedDocument {
        .init(data: document(title: title, newsName: newsName), expiresAt: metadata.expiresAt,
              permitsPersistence: metadata.permitsPersistence, cacheMetadata: metadata)
    }

    func testRegionArtwork() throws {
        let icon = try XCTUnwrap(URL(string: "https://fixture.test/north.png"))
        let other = try XCTUnwrap(URL(string: "https://fixture.test/south.png"))
        let names = ["FixtureOne.ca": ["Fixture One"], "FixtureOne.us": ["Fixture One"]]
        let rows = ["", "obsolete"].map { id in
            LiveTVChannel(id: "row" + id, number: 1, name: "CA EN: FIXTURE ONE HD", category: "Live TV",
                                   symbol: "tv", accent: 0, source: .iptv, tagline: "", guideID: id.isEmpty ? nil : id)
        }
        let result = try LiveTVGuideMatcher().channelIcons(
            channels: rows, names: names, icons: ["FixtureOne.ca": icon, "FixtureOne.us": other], trustsGuideIDs: false
        )
        XCTAssertEqual(result, ["row": icon, "rowobsolete": icon])
    }

    func testNetworkArtworkRequiresIndependentAffiliatesAndNeverCreatesListings() throws {
        let logo = try XCTUnwrap(URL(string: "https://fixture.test/network.png"))
        let names = ["NBC.us": ["NBC"], "KAAA.us": ["NBC (KAAA)"], "WBBB.us": ["NBC (WBBB)"]]
        let channels = ["US: NBC 7 North", "CA: NBC 7 North", "US: NBC Sports", "US: NBC 7.2", "US: NBC 24/7", "US: NBC 8 Sports"].map {
            LiveTVChannel(id: $0, number: 0, name: $0, category: "Live TV", symbol: "tv",
                                   accent: 0, source: .iptv, tagline: "")
        }
        let matcher = LiveTVGuideMatcher()
        let icons = names.mapValues { _ in logo }
        let result = try matcher.channelIcons(channels: channels, names: names, icons: icons, trustsGuideIDs: false)
        XCTAssertEqual(result, [channels[0].id: logo])
        XCTAssertNil(matcher.matching(channels: channels, guideChannels: names).assignments[channels[0].id])
        let partial = try matcher.channelIcons(
            channels: channels, names: names, icons: icons.filter { $0.key != "WBBB.us" }, trustsGuideIDs: false
        )
        XCTAssertTrue(partial.isEmpty)
    }

    func testCachedChannelIconsMatchCurrentRowsOnlyWithoutDownloading() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache, clock: { Date(timeIntervalSince1970: 100) })
        let empty = try await index.cachedChannelIcons(from: url, trustsGuideIDs: false) {
            XCTFail("No saved guide should require a lineup")
            return []
        }
        XCTAssertTrue(empty.isEmpty)
        let icon = try XCTUnwrap(URL(string: "https://fixture.test/art.png"))
        let xml = String(decoding: document(), as: UTF8.self).replacingOccurrences(
            of: "<channel id=\"news\">", with: "<channel id=\"news\"><icon src=\"\(icon)\"/>"
        )
        let saved = response(Data(xml.utf8))
        let original = [channel("old")]
        _ = try await index.programs(from: url, catalog: original, channels: original, range: range) { saved }
        let lineup = [channel("new"), channel("old", guideID: "sport", name: "Sport")]
        let icons = try await index.cachedChannelIcons(from: url, trustsGuideIDs: false) { lineup }
        XCTAssertEqual(icons, ["new": icon])
        let other = url.appendingPathExtension("other")
        let isolated = try await index.cachedChannelIcons(from: other, trustsGuideIDs: false) { lineup }
        XCTAssertTrue(isolated.isEmpty)
        await index.cancel()
        do {
            _ = try await index.cachedChannelIcons(from: url, trustsGuideIDs: false) { lineup }
            XCTFail("Cancelled account must not supply artwork")
        } catch is CancellationError {}
    }

    /// Matching a whole lineup for row icons takes seconds, and held every saved-listings read behind it.
    func testSavedListingsAreAnsweredWhileRowIconsAreStillBeingMatched() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache, clock: { Date(timeIntervalSince1970: 100) })
        let xml = String(decoding: document(), as: UTF8.self).replacingOccurrences(
            of: "<channel id=\"news\">", with: "<channel id=\"news\"><icon src=\"https://fixture.test/art.png\"/>"
        )
        let saved = response(Data(xml.utf8))
        let lineup = [channel("a")]
        let url = url
        let range = range
        _ = try await index.programs(from: url, catalog: lineup, channels: lineup, range: range) { saved }

        let matching = expectation(description: "icon match running")
        let release = DispatchSemaphore(value: 0)
        let icons = Task {
            try await index.cachedChannelIcons(from: url, trustsGuideIDs: false) {
                matching.fulfill()
                release.wait()
                return lineup
            }
        }
        await fulfillment(of: [matching], timeout: 10)
        let answered = expectation(description: "saved listings answered")
        let listings = Task {
            let rows = try await index.cachedPrograms(from: url, channels: lineup, range: range) { lineup }
            answered.fulfill()
            return rows
        }
        await fulfillment(of: [answered], timeout: 10)
        icons.cancel()
        release.signal()
        let rows = try await listings.value
        XCTAssertEqual(rows?.map(\.title), ["Bulletin"])
        do {
            _ = try await icons.value
            XCTFail("A cancelled icon read publishes nothing")
        } catch is CancellationError {}
    }

    func testSavedListingsAreReadWithoutADownloadAndNeverLapseByAge() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let clock = Mutex(now)
        let index = LiveTVGuideIndex(
            cache: fixture.cache, clock: { clock.withLock { $0 } }, updateInterval: { 3_600 }
        )
        let channels = [channel("a")]
        let nothingSaved = try await index.cachedPrograms(from: url, channels: channels, range: range) { channels }
        XCTAssertNil(nothingSaved)
        let saved = httpDocument(try httpMetadata())
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { saved }

        let stored = try await index.cachedPrograms(from: url, channels: channels, range: range) { channels }
        XCTAssertEqual(stored?.map(\.title), ["Bulletin"])
        let otherLineup = [channel("b", guideID: "sport", name: "Sport")]
        let mismatched = try await index.cachedPrograms(
            from: url, channels: otherLineup, range: range
        ) { otherLineup }
        XCTAssertNil(mismatched, "Listings indexed for another lineup cannot answer for this one")

        clock.withLock { $0 = now.addingTimeInterval(3_601) }
        let overdue = try await index.cachedPrograms(from: url, channels: channels, range: range) { channels }
        XCTAssertEqual(overdue?.map(\.title), ["Bulletin"], "Saved listings are final: reading them never waits on a server check")

        clock.withLock { $0 = now }
        await index.invalidate()
        let invalidated = try await index.cachedPrograms(from: url, channels: channels, range: range) { channels }
        XCTAssertNil(invalidated, "A requested refresh is not answered from the saved copy")
    }

    /// STARTUP-10S: saved listings never expire on read. The chosen interval (and a lifetime the server
    /// stated) only decide when the scheduled update asks the server, never whether a screen can read the saved guide.
    func testChosenUpdateIntervalDecidesOnlyWhenTheScheduledUpdateChecksAgainNeverAForegroundRead() async throws {
        // (chosen interval, response headers, age before the check falls due, age after)
        let cases: [(TimeInterval?, [String: String], TimeInterval, TimeInterval)] = [
            (3_600, ["ETag": "\"v1\""], 3_599, 3_601),
            (86_400, ["ETag": "\"v1\""], 13 * 3_600, 86_401),
            (86_400, ["ETag": "\"v1\"", "Cache-Control": "max-age=3600"], 3_599, 86_401),
            (nil, ["ETag": "\"v1\""], 12 * 3_600 - 1, 12 * 3_600 + 1)
        ]
        for (interval, headers, earlyAge, lateAge) in cases {
            let fixture = try CacheFixture()
            defer { fixture.removeOwnedFiles() }
            let clock = Mutex(now)
            let index = LiveTVGuideIndex(
                cache: fixture.cache, clock: { clock.withLock { $0 } }, updateInterval: { interval }
            )
            let channels = [channel("a")]
            let original = try httpMetadata(headers: headers)
            let saved = httpDocument(original)
            _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { saved }
            for age in [earlyAge, lateAge] {
                clock.withLock { $0 = now.addingTimeInterval(age) }
                let rows = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { _ in
                    XCTFail("A foreground read never asks the server (age \(age), interval \(String(describing: interval)))")
                    throw URLError(.badServerResponse)
                }
                XCTAssertEqual(rows.map(\.title), ["Bulletin"])
            }
            let checked = now.addingTimeInterval(lateAge)
            let unchanged = try httpMetadata(headers: headers, status: 304, previous: original, at: checked)
            let attempts = Mutex(0)
            _ = try await index.updateSaved(from: url, catalog: { channels }) { _ in
                attempts.withLock { $0 += 1 }
                return .notModified(unchanged)
            }
            XCTAssertEqual(attempts.withLock { $0 }, interval == nil ? 0 : 1, "interval \(String(describing: interval))")
        }
    }

    func testAutomaticUpdateOnlyTouchesAGuideThatIsSavedAndDue() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let clock = Mutex(now)
        let interval = Mutex<TimeInterval?>(3_600)
        let index = LiveTVGuideIndex(
            cache: fixture.cache, clock: { clock.withLock { $0 } }, updateInterval: { interval.withLock { $0 } }
        )
        let channels = [channel("a")]
        let url = url
        let neverSaved = try await index.updateSaved(from: url, catalog: { channels }) { _ in
            XCTFail("A guide is never downloaded for the first time in the background")
            throw URLError(.badServerResponse)
        }
        XCTAssertNil(neverSaved)

        let original = try httpMetadata()
        let saved = httpDocument(original)
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { saved }
        let notDue = try await index.updateSaved(from: url, catalog: {
            XCTFail("A guide that is not due is not even compared with the lineup")
            return channels
        }) { _ in
            XCTFail("A guide that is not due is left alone")
            throw URLError(.badServerResponse)
        }
        XCTAssertEqual(notDue, original.checkedAt.addingTimeInterval(3_600))

        interval.withLock { $0 = nil }
        clock.withLock { $0 = now.addingTimeInterval(7_200) }
        let off = try await index.updateSaved(from: url, catalog: { channels }) { _ in
            XCTFail("Automatic updates are off")
            throw URLError(.badServerResponse)
        }
        XCTAssertNil(off)

        interval.withLock { $0 = 3_600 }
        let checked = now.addingTimeInterval(7_200)
        let unchanged = try httpMetadata(status: 304, previous: original, at: checked)
        let attempts = Mutex(0)
        let due = try await index.updateSaved(from: url, catalog: { channels }) { previous in
            XCTAssertEqual(previous, original)
            attempts.withLock { $0 += 1 }
            return .notModified(unchanged)
        }
        XCTAssertEqual(attempts.withLock { $0 }, 1)
        XCTAssertEqual(due, checked.addingTimeInterval(3_600))
    }

    func testManualRefreshBypassesOnlyTheDueGateOfASavedGuide() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let clock = Mutex(now)
        let interval = Mutex<TimeInterval?>(3_600)
        let index = LiveTVGuideIndex(
            cache: fixture.cache, clock: { clock.withLock { $0 } }, updateInterval: { interval.withLock { $0 } }
        )
        let channels = [channel("a")]
        let url = url
        let neverSaved = try await index.refreshSaved(from: url, catalog: { channels }, trigger: .manual) { _ in
            XCTFail("A guide that was never saved is not downloaded by a manual refresh")
            throw URLError(.badServerResponse)
        }
        XCTAssertEqual(neverSaved, SavedGuideRefreshReport(nextDue: nil, transferredGuides: 0))

        let original = try httpMetadata()
        let firstDocument = httpDocument(original)
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { firstDocument }
        // Not due: the scheduled trigger leaves it alone, the manual one asks the server once.
        let scheduled = try await index.refreshSaved(from: url, catalog: { channels }, trigger: .scheduled) { _ in
            XCTFail("A guide that is not due is left alone by the timer")
            throw URLError(.badServerResponse)
        }
        XCTAssertEqual(scheduled.transferredGuides, 0)
        let manualAt = now.addingTimeInterval(60)
        clock.withLock { $0 = manualAt }
        let attempts = Mutex(0)
        let confirmed = try httpMetadata(status: 304, previous: original, at: manualAt)
        let manual = try await index.refreshSaved(from: url, catalog: { channels }, trigger: .manual) { previous in
            XCTAssertEqual(previous, original)
            attempts.withLock { $0 += 1 }
            return .notModified(confirmed)
        }
        XCTAssertEqual(attempts.withLock { $0 }, 1)
        XCTAssertEqual(manual, SavedGuideRefreshReport(nextDue: manualAt.addingTimeInterval(3_600), transferredGuides: 1))

        // Automatic updates off: the timer does nothing, a manual refresh still validates and reports no due date.
        interval.withLock { $0 = nil }
        clock.withLock { $0 = now.addingTimeInterval(7_200) }
        let off = try await index.refreshSaved(from: url, catalog: { channels }, trigger: .scheduled) { _ in
            XCTFail("Automatic updates are off")
            throw URLError(.badServerResponse)
        }
        XCTAssertEqual(off, SavedGuideRefreshReport(nextDue: nil, transferredGuides: 0))
        let offAt = now.addingTimeInterval(7_200)
        let offConfirmed = try httpMetadata(status: 304, previous: confirmed, at: offAt)
        let offManual = try await index.refreshSaved(from: url, catalog: { channels }, trigger: .manual) { previous in
            attempts.withLock { $0 += 1 }
            XCTAssertEqual(previous, confirmed)
            return .notModified(offConfirmed)
        }
        XCTAssertEqual(attempts.withLock { $0 }, 2)
        XCTAssertEqual(offManual, SavedGuideRefreshReport(nextDue: nil, transferredGuides: 1))
        XCTAssertNil(interval.withLock { $0 }, "A manual refresh never changes the interval")
    }

    func testCommittedInputsAreEmptyForUnchangedValidationAndNameThePersistedChangeOnce() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let clock = Mutex(now)
        let index = LiveTVGuideIndex(
            cache: fixture.cache, clock: { clock.withLock { $0 } }, updateInterval: { 3_600 }
        )
        let channels = [channel("a")]
        let url = url
        let original = try httpMetadata()
        let first = httpDocument(original)
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { first }
        // The first foreground import is a committed input nobody has been told about yet: a not-due pass delivers it once.
        let seed = try await index.refreshSaved(from: url, catalog: { channels }, trigger: .scheduled) { _ in
            XCTFail("Not due")
            throw URLError(.badServerResponse)
        }
        XCTAssertEqual(seed.committedInputs.guideChanges.count, 1)

        // 304: nothing changed, and nothing is pending any more.
        clock.withLock { $0 = now.addingTimeInterval(60) }
        let confirmed = try httpMetadata(status: 304, previous: original, at: now.addingTimeInterval(60))
        let notModified = try await index.refreshSaved(from: url, catalog: { channels }, trigger: .manual) { _ in
            .notModified(confirmed)
        }
        XCTAssertEqual(notModified.transferredGuides, 1)
        XCTAssertTrue(notModified.committedInputs.isEmpty)

        // 200 with a byte-identical body: nothing changed.
        clock.withLock { $0 = now.addingTimeInterval(120) }
        let identicalDocument = httpDocument(
            try httpMetadata(headers: ["ETag": "\"v2\""], at: now.addingTimeInterval(120))
        )
        let identical = try await index.refreshSaved(from: url, catalog: { channels }, trigger: .manual) { _ in
            .document(identicalDocument)
        }
        XCTAssertEqual(identical.transferredGuides, 1)
        XCTAssertTrue(identical.committedInputs.isEmpty)

        // 200 with only a programme changed: reported with a new revision and no station change.
        clock.withLock { $0 = now.addingTimeInterval(180) }
        let programmeDocument = httpDocument(
            try httpMetadata(headers: ["ETag": "\"v3\""], at: now.addingTimeInterval(180)), title: "Late Bulletin"
        )
        let programme = try await index.refreshSaved(from: url, catalog: { channels }, trigger: .manual) { _ in
            .document(programmeDocument)
        }
        let programmeChange = try XCTUnwrap(programme.committedInputs.guideChanges.first)
        XCTAssertEqual(programme.committedInputs.guideChanges.count, 1)
        XCTAssertTrue(programmeChange.changedStationIDs.isEmpty)
        XCTAssertEqual(programmeChange.sourceKey, LiveTVGuideIndex.sourceID(url))
        XCTAssertFalse(programmeChange.sourceKey.contains("fixture"))

        // 200 with a renamed station: the station is named, and it is reported once.
        clock.withLock { $0 = now.addingTimeInterval(240) }
        let renamedMetadata = try httpMetadata(headers: ["ETag": "\"v4\""], at: now.addingTimeInterval(240))
        let renamedDocument = httpDocument(renamedMetadata, title: "Late Bulletin", newsName: "News HD")
        let renamed = try await index.refreshSaved(from: url, catalog: { channels }, trigger: .manual) { _ in
            .document(renamedDocument)
        }
        let renamedChange = try XCTUnwrap(renamed.committedInputs.guideChanges.first)
        XCTAssertEqual(renamedChange.changedStationIDs, ["news"])
        XCTAssertNotEqual(renamedChange.contentRevision, programmeChange.contentRevision)

        // A later unchanged validation reports nothing: the receipt is not replayed.
        clock.withLock { $0 = now.addingTimeInterval(300) }
        let again = try httpMetadata(status: 304, previous: renamedMetadata, at: now.addingTimeInterval(300))
        let replay = try await index.refreshSaved(from: url, catalog: { channels }, trigger: .manual) { _ in
            .notModified(again)
        }
        XCTAssertTrue(replay.committedInputs.isEmpty)
    }

    func testFailedRefreshDoesNotReportAndForegroundImportIsReportedByTheNextRefresh() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let clock = Mutex(now)
        let index = LiveTVGuideIndex(
            cache: fixture.cache, clock: { clock.withLock { $0 } }, updateInterval: { 3_600 }
        )
        let channels = [channel("a")]
        let url = url
        let original = try httpMetadata()
        let first = httpDocument(original)
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { first }
        let firstChange = try await index.refreshSaved(from: url, catalog: { channels }, trigger: .scheduled) { _ in
            XCTFail("Not due")
            throw URLError(.badServerResponse)
        }
        // The first foreground import is a committed input nobody has been told about yet.
        XCTAssertEqual(firstChange.committedInputs.guideChanges.count, 1)

        clock.withLock { $0 = now.addingTimeInterval(60) }
        do {
            _ = try await index.refreshSaved(from: url, catalog: { channels }, trigger: .manual) { _ in
                throw URLError(.timedOut)
            }
            XCTFail("A failed refresh must not return a report")
        } catch let error as URLError { XCTAssertEqual(error.code, .timedOut) }

        // A foreground request commits a changed guide; the scheduled gate then reports it without a transfer.
        clock.withLock { $0 = now.addingTimeInterval(120) }
        let changedMetadata = try httpMetadata(headers: ["ETag": "\"v2\""], at: now.addingTimeInterval(120))
        let changed = httpDocument(changedMetadata, newsName: "News HD")
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range, trustsGuideIDs: false, forcing: true) { _ in
            .document(changed)
        }
        let report = try await index.refreshSaved(from: url, catalog: { channels }, trigger: .scheduled) { _ in
            XCTFail("Not due")
            throw URLError(.badServerResponse)
        }
        XCTAssertEqual(report.transferredGuides, 0)
        XCTAssertEqual(report.committedInputs.guideChanges.first?.changedStationIDs, ["news"])
    }

    func testTemporarilyEmptyFeedRetriesOnDemandAcrossRestorationAndRevalidation() async throws {
        for status in [200, 304] {
            for lifetime: TimeInterval in [30, 60] {
                try await verifyEmptyFeedRecovery(status: status, lifetime: lifetime)
            }
        }
    }

    func testAutomaticAndOnDemandRefreshShareOneDownloadAndFreshnessState() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let clock = Mutex(now)
        let index = LiveTVGuideIndex(
            cache: fixture.cache, clock: { clock.withLock { $0 } }, updateInterval: { 3_600 }
        )
        let channels = [channel("a")]
        let url = url
        let range = range
        let original = httpDocument(try httpMetadata())
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { original }

        let checked = now.addingTimeInterval(7_200)
        clock.withLock { $0 = checked }
        let refreshed = httpDocument(
            try httpMetadata(headers: ["ETag": "\"v2\""], at: checked), title: "Updated"
        )
        let download = HeldDownload(refreshed)
        let periodic = Task {
            try await index.updateSaved(from: url, catalog: { channels }) { _ in
                .document(try await download.get())
            }
        }
        await download.waitUntilStarted()
        let onDemand = Task {
            try await index.programs(from: url, catalog: channels, channels: channels, range: range) { _ in
                XCTFail("Opening Live TV must join the periodic refresh, not download again")
                return .document(try await download.get())
            }
        }
        await index.waitForWaitersForTesting(2)
        await download.release()
        let nextUpdate = try await periodic.value
        let rows = try await onDemand.value
        XCTAssertEqual(nextUpdate, checked.addingTimeInterval(3_600))
        XCTAssertEqual(rows.map(\.title), ["Updated"])
        let count = await download.count
        XCTAssertEqual(count, 1)
        let cached = try await index.cachedPrograms(from: url, channels: channels, range: range) { channels }
        XCTAssertEqual(cached?.map(\.title), ["Updated"])
    }

    private func verifyEmptyFeedRecovery(status: Int, lifetime: TimeInterval) async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let clock = Mutex(now)
        let channels = [channel("a")]
        let headers = lifetime == 30 ? ["ETag": "\"v1\"", "Cache-Control": "max-age=30"] : ["ETag": "\"v1\""]
        let original = try httpMetadata(headers: headers)
        let empty = XMLTVDownloadedDocument(
            data: Data("<tv/>".utf8), expiresAt: original.expiresAt, permitsPersistence: true, cacheMetadata: original
        )
        let index = LiveTVGuideIndex(cache: fixture.cache, clock: { clock.withLock { $0 } })
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { empty }
        let restored = LiveTVGuideIndex(cache: fixture.reopen(), clock: { clock.withLock { $0 } })
        clock.withLock { $0 = original.checkedAt.addingTimeInterval(lifetime - 1) }
        _ = try await restored.programs(from: url, catalog: channels, channels: channels, range: range) { _ in
            XCTFail("Empty recovery is bounded, not a download on every navigation")
            throw URLError(.badServerResponse)
        }
        let checked = original.checkedAt.addingTimeInterval(lifetime)
        clock.withLock { $0 = checked }
        let unchanged = try httpMetadata(headers: headers, status: status, previous: original, at: checked)
        let before = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        let attempts = Mutex(0)
        _ = try await restored.programs(from: url, catalog: channels, channels: channels, range: range) { previous in
            XCTAssertEqual(previous, original)
            attempts.withLock { $0 += 1 }
            return status == 304 ? .notModified(unchanged) : .document(.init(
                data: empty.data, expiresAt: unchanged.expiresAt, permitsPersistence: true, cacheMetadata: unchanged
            ))
        }
        XCTAssertEqual(attempts.withLock { $0 }, 1)
        let after = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        XCTAssertEqual(before?.generation, after?.generation)
        clock.withLock { $0 = checked.addingTimeInterval(lifetime) }
        let updated = httpDocument(try httpMetadata(at: checked.addingTimeInterval(lifetime)))
        let rows = try await restored.programs(from: url, catalog: channels, channels: channels, range: range) { previous in
            XCTAssertEqual(previous, unchanged)
            return .document(updated)
        }
        XCTAssertEqual(rows.map(\.title), ["Bulletin"])
    }

    func testPopulatedFeedDoesNotRefetchEarlyForUnmatchedChannelsOrUnpopulatedWindows() async throws {
        let cases = [
            ([channel("missing", guideID: "missing", name: "Unmatched")], range),
            ([channel("a")], DateInterval(start: now.addingTimeInterval(2 * 86_400), duration: 400))
        ]
        for (channels, requestedRange) in cases {
            let fixture = try CacheFixture()
            defer { fixture.removeOwnedFiles() }
            let clock = Mutex(now)
            let index = LiveTVGuideIndex(cache: fixture.cache, clock: { clock.withLock { $0 } })
            let metadata = try httpMetadata()
            let populated = httpDocument(metadata)
            let first = try await index.programs(from: url, catalog: channels, channels: channels, range: requestedRange) {
                populated
            }
            XCTAssertTrue(first.isEmpty)
            clock.withLock { $0 = metadata.checkedAt.addingTimeInterval(60) }
            let second = try await index.programs(from: url, catalog: channels, channels: channels, range: requestedRange) { _ in
                XCTFail("A populated feed is not due simply because this query has no matches")
                throw URLError(.badServerResponse)
            }
            XCTAssertTrue(second.isEmpty)
        }
    }

    func testRestoredIndexRevalidatesAtTwelveHoursWithoutRebuildingOrDownloadingWhileFresh() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let clock = Mutex(now)
        let index = LiveTVGuideIndex(cache: fixture.cache, clock: { clock.withLock { $0 } })
        let channels = [channel("a")]
        let metadata = try httpMetadata()
        let initial = httpDocument(metadata)
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { initial }
        let before = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        let restored = LiveTVGuideIndex(cache: fixture.reopen(), clock: { clock.withLock { $0 } })
        clock.withLock { $0 = metadata.checkedAt.addingTimeInterval(43_199) }
        let fresh = try await restored.programs(from: url, catalog: channels, channels: channels, range: range) { _ in
            XCTFail("Navigation and restored instances must reuse fresh parsed rows")
            throw URLError(.badServerResponse)
        }
        XCTAssertEqual(fresh.map(\.title), ["Bulletin"])
        let checked = metadata.checkedAt.addingTimeInterval(43_200)
        clock.withLock { $0 = checked }
        let stale = try await restored.programs(from: url, catalog: channels, channels: channels, range: range) { _ in
            XCTFail("A foreground read never revalidates a saved guide by age")
            throw URLError(.badServerResponse)
        }
        XCTAssertEqual(stale, fresh)
        let updated = try httpMetadata(headers: ["ETag": "\"v2\""], status: 304, previous: metadata, at: checked)
        _ = try await restored.refreshSaved(from: url, catalog: { channels }, trigger: .manual) { prior in
            XCTAssertEqual(prior, metadata)
            return .notModified(updated)
        }
        let rows = stale
        let after = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        XCTAssertEqual(rows, fresh)
        XCTAssertEqual(before?.generation, after?.generation)
        XCTAssertEqual(after?.cacheMetadata, updated)
        XCTAssertEqual(after?.expiresAt, updated.expiresAt)
    }

    func testManualRefreshCanRevalidateFreshIndexAnd200ReplacesItsListingsAndValidators() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let time = now
        let index = LiveTVGuideIndex(cache: fixture.cache, clock: { time })
        let channels = [channel("a")]
        let metadata = try httpMetadata()
        let initial = httpDocument(metadata)
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { initial }
        await index.invalidate()
        let updated = httpDocument(try httpMetadata(headers: ["ETag": "\"v2\""]), title: "New bulletin")
        let rows = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { previous in
            XCTAssertEqual(previous, metadata)
            return .document(updated)
        }
        XCTAssertEqual(rows.map(\.title), ["New bulletin"])
        let state = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        XCTAssertEqual(state?.cacheMetadata?.etag, "\"v2\"")
    }

    func testIncompatibleProjectionOrWindowNeverSendsValidators() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let initial = httpDocument(try httpMetadata())
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { initial }
        let expanded = channels + [channel("b", guideID: "sport", name: "Sport")]
        let rows = try await index.programs(from: url, catalog: expanded, channels: expanded, range: range) { previous in
            XCTAssertNil(previous)
            return .document(initial)
        }
        XCTAssertEqual(Set(rows.map(\.title)), ["Bulletin", "Match"])
        let future = DateInterval(start: now.addingTimeInterval(8 * 86_400), duration: 400)
        _ = try await index.programs(from: url, catalog: expanded, channels: expanded, range: future) { previous in
            XCTAssertNil(previous)
            return .document(initial)
        }
    }

    func test304WithoutEligibleRepresentationFailsInsteadOfPublishingEmptySuccess() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let metadata = try httpMetadata(status: 304)
        do {
            _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { _ in
                .notModified(metadata)
            }
            XCTFail("304 cannot stand in for missing rows")
        } catch { XCTAssertEqual(error as? LiveTVSourceImportError, .invalidResponse) }
        let saved = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        XCTAssertNil(saved)
    }

    func test304NoStoreRevokesIndexBeforeUnconditionalReplacement() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let metadata = try httpMetadata()
        let initial = httpDocument(metadata)
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { initial }
        let noStore = try httpMetadata(headers: ["Cache-Control": "no-store"], status: 304, previous: metadata)
        let calls = Mutex(0)
        let cache = fixture.cache
        let url = url
        let rows = try await index.programs(
            from: url, catalog: channels, channels: channels, range: range, trustsGuideIDs: false, forcing: true
        ) { previous in
            let count = calls.withLock { $0 += 1; return $0 }
            if count == 1 {
                XCTAssertNotNil(previous)
                return .notModified(noStore)
            }
            XCTAssertNil(previous)
            let saved = try await cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
            XCTAssertNil(saved)
            return .document(initial)
        }
        XCTAssertEqual(rows.map(\.title), ["Bulletin"])
        XCTAssertEqual(calls.withLock { $0 }, 2)
    }

    func testFailedConditionalRequestPreservesSavedMetadataAndListingsButReportsFailure() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let metadata = try httpMetadata()
        let initial = httpDocument(metadata)
        let old = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { initial }
        let sourceID = LiveTVGuideIndex.sourceID(url)
        let saved = try await fixture.cache.guideIndexState(sourceID: sourceID, sourceURL: url)
        let state = try XCTUnwrap(saved)
        do {
            _ = try await index.programs(
                from: url, catalog: channels, channels: channels, range: range, trustsGuideIDs: false, forcing: true
            ) { previous in
                XCTAssertEqual(previous, metadata)
                throw URLError(.notConnectedToInternet)
            }
            XCTFail("Stale rows must not mask a failed refresh")
        } catch { XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet) }
        let after = try await fixture.cache.guideIndexState(sourceID: sourceID, sourceURL: url)
        let retained = try await fixture.cache.indexedAccountPrograms(
            sourceID: sourceID, sourceURL: url, generation: state.generation, channels: channels, range: range
        )
        XCTAssertEqual(after?.cacheMetadata, metadata)
        XCTAssertEqual(after?.expiresAt, state.expiresAt)
        XCTAssertEqual(retained, old)
    }

    func testCancelled304NoStoreStillRevokesPersistence() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let metadata = try httpMetadata()
        let initial = httpDocument(metadata)
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { initial }
        let noStore = try httpMetadata(headers: ["Cache-Control": "no-store"], status: 304, previous: metadata)
        do {
            _ = try await index.programs(
                from: url, catalog: channels, channels: channels, range: range, trustsGuideIDs: false, forcing: true
            ) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return .notModified(noStore)
            }
            XCTFail("Cancellation must not return stale success")
        } catch { XCTAssertTrue(error is CancellationError) }
        let state = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        XCTAssertNil(state)
    }

    func testCachedProgramsAnswerFromAValidatedIndexRegardlessOfAge() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let clock = Mutex(now)
        let index = LiveTVGuideIndex(cache: fixture.cache, clock: { clock.withLock { $0 } })
        let channels = [channel("a"), channel("b", guideID: "sport", name: "Sport")]
        let lineupReads = Mutex(0)
        let unsaved = try await index.cachedPrograms(from: url, channels: channels, range: range) {
            lineupReads.withLock { $0 += 1 }
            return channels
        }
        XCTAssertNil(unsaved, "Nothing is saved yet; only a loading source can answer.")
        XCTAssertEqual(lineupReads.withLock { $0 }, 0, "A miss must not cost a read of the whole lineup.")
        let metadata = try httpMetadata()
        let initial = httpDocument(metadata)
        _ = try await index.programs(from: url, catalog: channels, channels: [channels[0]], range: range) { initial }

        let restored = LiveTVGuideIndex(cache: fixture.reopen(), clock: { clock.withLock { $0 } })
        let saved = try await restored.cachedPrograms(from: url, channels: [channels[1]], range: range) {
            channels.reversed()
        }
        XCTAssertEqual(saved?.map(\.title), ["Match"], "Another batch reads the saved rows without a download.")
        let otherLineup = try await restored.cachedPrograms(from: url, channels: [channels[0]], range: range) {
            [channels[0]]
        }
        XCTAssertNil(otherLineup, "Rows indexed for another lineup cannot answer.")

        clock.withLock { $0 = metadata.checkedAt.addingTimeInterval(43_200) }
        let aged = try await restored.cachedPrograms(from: url, channels: channels, range: range) {
            lineupReads.withLock { $0 += 1 }
            return channels
        }
        XCTAssertEqual(aged?.map(\.title).sorted(), ["Bulletin", "Match"])

        clock.withLock { $0 = now }
        await restored.invalidate()
        let refreshed = try await restored.cachedPrograms(from: url, channels: channels, range: range) { channels }
        XCTAssertNil(refreshed, "An explicit refresh must reach the provider before saved rows are trusted.")
        _ = try await restored.programs(from: url, catalog: channels, channels: channels, range: range) { _ in
            .document(initial)
        }
        let validated = try await restored.cachedPrograms(from: url, channels: channels, range: range) { channels }
        XCTAssertEqual(validated?.map(\.title).sorted(), ["Bulletin", "Match"])
    }

    func testWarmDocumentRechecksSameGenerationExpiryAfterAwaitingLineup() async throws {
        let fixture = try documentFixture()
        let now = now, url = url, range = range
        let sourceID = LiveTVGuideIndex.sourceID(url)
        let channels = [channel("a")]
        let initial = httpDocument(try httpMetadata(headers: ["Cache-Control": "max-age=600", "ETag": "v1"]))
        let writer = LiveTVGuideIndex(cache: fixture.cache, clock: { now })
        let reader = LiveTVGuideIndex(cache: fixture.reopen(), clock: { now })
        let expected = try await writer.programs(from: url, catalog: channels, channels: channels, range: range) { initial }
        let primed = try await reader.cachedPrograms(from: url, channels: channels, range: range) { channels }
        XCTAssertEqual(primed, expected)
        let oldFreshness = try await fixture.cache.freshness(kind: "guide", sourceID: sourceID)
        let initialMetadata = try XCTUnwrap(initial.cacheMetadata)
        let expired = try httpMetadata(headers: ["Cache-Control": "max-age=0", "ETag": "v2"],
                                       status: 304, previous: initialMetadata)
        let writerCache = fixture.cache
        let directory = fixture.directory
        let result = try await reader.cachedPrograms(from: url, channels: channels, range: range) {
            // Older writers can change the sealed metadata without updating the
            // timestamps.
            try Self.documentSQL(directory, """
            CREATE TRIGGER keep_refresh AFTER UPDATE OF payload ON documents
            BEGIN UPDATE documents SET refreshed=OLD.refreshed WHERE kind=OLD.kind AND source=OLD.source; END
            """)
            await writer.invalidate()
            let revalidated = try await writer.programs(from: url, catalog: channels, channels: channels, range: range) { previous in
                XCTAssertEqual(previous, initialMetadata)
                return .notModified(expired)
            }
            XCTAssertEqual(revalidated, expected)
            return channels
        }
        let newFreshness = try await writerCache.freshness(kind: "guide", sourceID: sourceID)
        XCTAssertEqual(newFreshness, oldFreshness)
        let authoritative = try await writerCache.guideIndexState(sourceID: sourceID, sourceURL: url)
        XCTAssertEqual(authoritative?.cacheMetadata, expired)
        // Eligibility is re-read after the lineup await (the same-generation commit above is what is checked), and
        // saved listings never lapse by age (`LiveTVGuideIndexState.isReusable(at:)`): the revalidated index still answers.
        XCTAssertEqual(result, expected, "Eligibility must reflect the same-generation commit during the lineup await")
    }

    func testWarmDocumentRejectsReplacedDatabaseFile() async throws {
        let fixture = try documentFixture()
        let replacement = try documentFixture()
        let now = now, url = url, range = range
        let channels = [channel("a")]
        let original = response(document())
        let other = response(document(title: "Replacement"))
        let reader = LiveTVGuideIndex(cache: fixture.cache, clock: { now })
        let writer = LiveTVGuideIndex(cache: replacement.cache, clock: { now })
        let primed = try await reader.programs(from: url, catalog: channels, channels: channels, range: range) { original }
        XCTAssertEqual(primed.map(\.title), ["Bulletin"])
        let written = try await writer.programs(from: url, catalog: channels, channels: channels, range: range) { other }
        XCTAssertEqual(written.map(\.title), ["Replacement"])
        await replacement.lifecycle.setApplicationActive(false, revision: 1)

        let parked = fixture.directory.appendingPathExtension("parked")
        let fm = FileManager.default
        try fm.moveItem(at: fixture.directory, to: parked)
        defer { XCTAssertNoThrow(try fm.moveItem(at: parked, to: fixture.directory)) }
        try fm.moveItem(at: replacement.directory, to: fixture.directory)
        defer { XCTAssertNoThrow(try fm.moveItem(at: fixture.directory, to: replacement.directory)) }
        do {
            let result = try await reader.cachedPrograms(from: url, channels: channels, range: range) { channels }
            XCTAssertNil(result, "An open connection to the old file must not return old listings")
        } catch { XCTAssertEqual(error as? LiveTVCacheError, .unavailable) }
    }

    func testWarmDocumentDiscardsSpeculativeRowsAfterCommitBeforeSnapshot() async throws {
        let fixture = try documentFixture()
        let now = now, url = url, range = range
        let channels = [channel("a")]
        let reader = LiveTVGuideIndex(cache: fixture.cache, clock: { now })
        let initial = response(document())
        let seeded = try await reader.programs(from: url, catalog: channels, channels: channels, range: range) { initial }
        XCTAssertEqual(seeded.map(\.title), ["Bulletin"])
        let before = await fixture.cache.guideSQLWorkForTesting
        let directory = fixture.directory
        let invoked = Mutex(false)
        await fixture.cache.setBeforeMemoProgrammeSnapshotForTesting {
            try Self.documentSQL(directory, "BEGIN IMMEDIATE; DELETE FROM programs; DELETE FROM documents; COMMIT")
            invoked.withLock { $0 = true }
        }
        let result = try await reader.cachedPrograms(from: url, channels: channels, range: range) { channels }
        XCTAssertNil(result, "Discard the speculative empty rows; the new snapshot has no document")
        XCTAssertTrue(invoked.withLock { $0 })
        let after = await fixture.cache.guideSQLWorkForTesting
        XCTAssertEqual(after.programmeSelects - before.programmeSelects, 1)
        XCTAssertEqual(after.documentSelects - before.documentSelects, 1, "Use one uncached snapshot, without retrying the memo")
    }

    func testWarmDocumentRollbackRetainsMemoButLocalReplacementAndRemovalDoNot() async throws {
        let fixture = try documentFixture()
        let now = now, url = url, range = range
        let channels = [channel("a", guideID: "News")]
        let reader = LiveTVGuideIndex(cache: fixture.cache, clock: { now })
        let initial = response(document())
        let replacement = response(Data(String(decoding: document(title: "Replacement"), as: UTF8.self)
            .replacingOccurrences(of: "\"news\"", with: "\"NEWS\"").utf8))
        func cached() async throws -> [LiveTVProgram]? {
            try await reader.cachedPrograms(from: url, channels: channels, range: range, trustsGuideIDs: true) { channels }
        }
        let seeded = try await reader.programs(from: url, catalog: channels, channels: channels, range: range,
                                               trustsGuideIDs: true) { _ in .document(initial) }
        XCTAssertEqual(seeded.map(\.title), ["Bulletin"])
        let before = await fixture.cache.guideSQLWorkForTesting
        try Self.documentSQL(fixture.directory, "BEGIN IMMEDIATE; DELETE FROM programs; DELETE FROM documents; ROLLBACK")
        let rolledBack = try await cached()
        XCTAssertEqual(rolledBack, seeded)
        let afterRollback = await fixture.cache.guideSQLWorkForTesting
        XCTAssertEqual(afterRollback.documentSelects, before.documentSelects)
        await reader.invalidate()
        let replaced = try await reader.programs(from: url, catalog: channels, channels: channels, range: range,
                                                 trustsGuideIDs: true) { _ in .document(replacement) }
        XCTAssertEqual(replaced.map(\.title), ["Replacement"], "Replacement must not inherit the old station spellings")
        let cachedReplacement = try await cached()
        XCTAssertEqual(cachedReplacement, replaced)
        try await fixture.cache.removeDownloadedGuide(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        let removed = try await cached()
        XCTAssertNil(removed)
    }

    func testWarmDocumentCancellationAfterLineupAwaitDoesNotReadProgrammes() async throws {
        let fixture = try documentFixture()
        let now = now, url = url, range = range
        let channels = [channel("a")]
        let reader = LiveTVGuideIndex(cache: fixture.cache, clock: { now })
        let initial = response(document())
        let seeded = try await reader.programs(from: url, catalog: channels, channels: channels, range: range) { initial }
        let before = await fixture.cache.guideSQLWorkForTesting
        let task = Task {
            try await reader.cachedPrograms(from: url, channels: channels, range: range) {
                await Task.yield()
                withUnsafeCurrentTask { $0?.cancel() }
                return channels
            }
        }
        do { _ = try await task.value; XCTFail("A cancelled query must not publish") }
        catch { XCTAssertTrue(error is CancellationError) }
        let after = await fixture.cache.guideSQLWorkForTesting
        XCTAssertEqual(after.programmeSelects, before.programmeSelects)
        let next = try await reader.cachedPrograms(from: url, channels: channels, range: range) { channels }
        XCTAssertEqual(next, seeded)
    }

    func testWarmDocumentDoesNotOverwriteNewValidatorsWithAnOlder304() async throws {
        let fixture = try documentFixture()
        let now = now, url = url, range = range
        let channels = [channel("a")]
        let original = try httpMetadata(headers: ["Cache-Control": "max-age=600", "ETag": "original"])
        let initial = httpDocument(original)
        let older = try httpMetadata(headers: ["ETag": "older"], status: 304, previous: original)
        let newer = try httpMetadata(headers: ["ETag": "newer"], status: 304, previous: original)
        let first = LiveTVGuideIndex(cache: fixture.cache, clock: { now })
        let secondCache = fixture.reopen()
        let second = LiveTVGuideIndex(cache: secondCache, clock: { now })
        let seeded = try await first.programs(from: url, catalog: channels, channels: channels, range: range) { initial }
        await first.invalidate()
        await second.invalidate()
        do {
            _ = try await first.programs(from: url, catalog: channels, channels: channels, range: range) { previous in
                XCTAssertEqual(previous, original)
                let result = try await second.programs(from: url, catalog: channels, channels: channels, range: range) { previous in
                    XCTAssertEqual(previous, original)
                    return .notModified(newer)
                }
                XCTAssertEqual(result, seeded)
                return .notModified(older)
            }
            XCTFail("The older validation must not overwrite the newer validators")
        } catch LiveTVGuideIndexError.generationChanged {}
        let committed = try await secondCache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        XCTAssertEqual(committed?.cacheMetadata, newer)
    }

    func testWarmDocument304NoStoreRevocationSurvivesAReplacementFailure() async throws {
        let fixture = try documentFixture()
        let now = now, url = url, range = range
        let channels = [channel("a")]
        let original = try httpMetadata(headers: ["Cache-Control": "max-age=600", "ETag": "original"])
        let initial = httpDocument(original)
        let noStore = try httpMetadata(headers: ["Cache-Control": "no-store"], status: 304, previous: original)
        let writer = LiveTVGuideIndex(cache: fixture.cache, clock: { now })
        let reader = LiveTVGuideIndex(cache: fixture.reopen(), clock: { now })
        let seeded = try await writer.programs(from: url, catalog: channels, channels: channels, range: range) { initial }
        let warm = try await reader.cachedPrograms(from: url, channels: channels, range: range) { channels }
        XCTAssertEqual(warm, seeded)
        await writer.invalidate()
        let calls = Mutex(0)
        do {
            _ = try await writer.programs(from: url, catalog: channels, channels: channels, range: range) { previous in
                if calls.withLock({ $0 += 1; return $0 }) == 1 {
                    XCTAssertEqual(previous, original)
                    return .notModified(noStore)
                }
                XCTAssertNil(previous)
                let revoked = try await reader.cachedPrograms(from: url, channels: channels, range: range) { channels }
                XCTAssertNil(revoked)
                throw URLError(.notConnectedToInternet)
            }
            XCTFail("Failure of the unconditional replacement must surface")
        } catch { XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet) }
        XCTAssertEqual(calls.withLock { $0 }, 2)
        let after = try await reader.cachedPrograms(from: url, channels: channels, range: range) { channels }
        XCTAssertNil(after)
    }

    private static func documentSQL(_ directory: URL, _ sql: String) throws {
        var handle: OpaquePointer?
        let path = directory.appendingPathComponent("catalog.sqlite").path
        let opened = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE, nil)
        defer { if let handle { XCTAssertEqual(sqlite3_close(handle), SQLITE_OK) } }
        guard opened == SQLITE_OK, let handle, sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw LiveTVCacheError.unavailable
        }
    }

    private func documentFixture() throws -> CacheFixture {
        let lifecycle = ApplicationStorageLifecycle()
        let fixture = try CacheFixture(lifecycle: lifecycle)
        addTeardownBlock {
            await lifecycle.setApplicationActive(false, revision: UInt64.max)
            fixture.removeOwnedFiles()
        }
        return fixture
    }

    func testFiveWarmGuideReadsDoNotReloadDocumentPayload() async throws {
        let fixture = try documentFixture()
        let now = now
        let url = url
        let range = range
        let channels = [channel("a")]
        let stationCount = 20_000
        let stations = (1..<stationCount).map {
            "<channel id=\"unused-\($0)\"><display-name>Unused Station \($0)</display-name></channel>"
        }.joined()
        let data = Data("""
        <tv><channel id="news"><display-name>News</display-name></channel>
        \(stations)
        <programme channel="news" start="19700101000140 +0000" stop="19700101000820 +0000">
        <title>Bulletin</title><sub-title>Headlines</sub-title><desc>Synopsis</desc>
        </programme></tv>
        """.utf8)
        let download = DownloadCounter(response(data))
        let writer = LiveTVGuideIndex(cache: fixture.cache, clock: { now })
        let readerCache = fixture.reopen()
        let reader = LiveTVGuideIndex(cache: readerCache, clock: { now })

        func read(_ index: LiveTVGuideIndex) async throws -> [LiveTVProgram] {
            try await index.programs(from: url, catalog: channels, channels: channels, range: range) {
                await download.get()
            }
        }

        let expected = [LiveTVProgram(
            id: "xmltv-dc07b9f3cdab579e6749807a6683fee11590e011a92a769960fbad0c4396956d",
            channelID: "a", title: "Bulletin", subtitle: "Headlines", start: range.start, end: range.end,
            details: .init(description: "Synopsis")
        )]
        let seeded = try await read(writer)
        XCTAssertEqual(seeded, expected)
        let seedDownloads = await download.count
        XCTAssertEqual(seedDownloads, 1)

        let primed = try await read(reader)
        XCTAssertEqual(primed, expected)
        let before = await readerCache.guideSQLWorkForTesting
        let decodesBefore = await readerCache.guideDocumentDecodesForTesting
        let httpBefore = await download.count
        let sealedBytes = before.lastDocumentBytesCopied
        XCTAssertGreaterThan(sealedBytes, 500_000, "The retained station document must be large")
        XCTAssertEqual(before.documentSelects, 1, "A reopened reader must load one document")
        XCTAssertEqual(before.documentBytesCopied, sealedBytes)
        XCTAssertEqual(decodesBefore, 1, "A reopened reader must decode the saved document")
        XCTAssertEqual(before.programmeSelects, 1)
        XCTAssertEqual(httpBefore, seedDownloads, "The reopened reader must use the saved index")

        let warmReads = 5
        for _ in 0..<warmReads {
            let answer = try await read(reader)
            XCTAssertEqual(answer, expected)
        }
        let after = await readerCache.guideSQLWorkForTesting
        let selects = after.documentSelects - before.documentSelects
        let copied = after.documentBytesCopied - before.documentBytesCopied
        let decodes = await readerCache.guideDocumentDecodesForTesting - decodesBefore
        let programmeQueries = after.programmeSelects - before.programmeSelects
        let http = await download.count - httpBefore
        print("Guide document probe: B=\(sealedBytes) warmReads=\(warmReads) "
              + "payloadSELECTs=\(selects) copiedBytes=\(copied) decodes=\(decodes) "
              + "programmeQueries=\(programmeQueries) fixtureHTTP=\(http)")
        XCTAssertEqual(programmeQueries, warmReads)
        XCTAssertEqual(http, 0)
        XCTAssertEqual(decodes, 0)
        XCTAssertEqual(selects, 0, "Warm reads must not SELECT the guide-document payload")
        XCTAssertEqual(copied, 0, "Warm reads must not copy guide-document BLOB bytes from SQLite")
    }

    func testCachedBatchesValidateLargeLineupOncePerCommittedRevision() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let now = now
        let download = response(document())
        let channels = [channel("a"), channel("b", guideID: "sport", name: "Sport")]
        let catalog = channels + (0..<19_998).map {
            channel("extra-\($0)", guideID: "extra-\($0)", name: "Channel \($0)")
        }
        let index = LiveTVGuideIndex(cache: fixture.cache, clock: { now })
        _ = try await index.programs(from: url, catalog: catalog, channels: channels, range: range) {
            download
        }
        let decodesBefore = await fixture.cache.guideDocumentDecodesForTesting
        let uncachedReads = Mutex(0)
        let revisionReads = Mutex(0)
        for batch in 0..<5 {
            let requested = [channels[batch % channels.count]]
            let expected = try await index.cachedPrograms(from: url, channels: requested, range: range) {
                uncachedReads.withLock { $0 += 1 }
                return catalog
            }
            let actual = try await index.cachedPrograms(
                from: url, channels: requested, range: range, catalogRevision: "committed-1"
            ) {
                revisionReads.withLock { $0 += 1 }
                return catalog
            }
            XCTAssertFalse(try XCTUnwrap(actual).isEmpty)
            XCTAssertEqual(actual, expected)
        }
        XCTAssertEqual(uncachedReads.withLock { $0 }, 5)
        XCTAssertEqual(revisionReads.withLock { $0 }, 1)
        let decodesAfter = await fixture.cache.guideDocumentDecodesForTesting
        XCTAssertEqual(decodesAfter, decodesBefore, "Repeat lookup must reuse the decoded station document")

        let changed = try await index.cachedPrograms(
            from: url, channels: channels, range: range, catalogRevision: "committed-2"
        ) {
            revisionReads.withLock { $0 += 1 }
            return [channels[0]]
        }
        XCTAssertNil(changed, "A different committed lineup cannot reuse the previous projection.")
        XCTAssertEqual(revisionReads.withLock { $0 }, 2)

        await index.invalidate()
        _ = try await index.programs(from: url, catalog: catalog, channels: channels, range: range) {
            download
        }
        _ = try await index.cachedPrograms(
            from: url, channels: channels, range: range, catalogRevision: "committed-1"
        ) {
            revisionReads.withLock { $0 += 1 }
            return catalog
        }
        XCTAssertEqual(revisionReads.withLock { $0 }, 3)
    }

    func testDifferentBatchesReuseOneIndexAndRestoreAcrossInstances() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a"), channel("b", guideID: "sport", name: "Sport")]
        let download = DownloadCounter(response(document()))
        let first = try await index.programs(
            from: url, catalog: channels, channels: [channels[0]], range: range, download: { await download.get() }
        )
        let state = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        let reopened = LiveTVGuideIndex(cache: fixture.reopen())
        let second = try await reopened.programs(
            from: url, catalog: channels.reversed(), channels: [channels[1]], range: range,
            download: { await download.get() }
        )
        let current = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        XCTAssertEqual(first.map(\.title), ["Bulletin"])
        XCTAssertEqual(second.map(\.title), ["Match"])
        XCTAssertEqual(state?.generation, current?.generation)
        let count = await download.count
        XCTAssertEqual(count, 1)
    }

    func testMatchingAndAiringIdentityEqualLegacyForDifferentRequestSubsets() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a"), channel("b", name: "Different station"), channel("c", guideID: "sport", name: "Sport")]
        let data = document()
        let response = response(data)
        for requested in [[channels[0]], [channels[1]], Array(channels.prefix(2)), channels] {
            let actual = try await index.programs(
                from: url, catalog: channels, channels: requested, range: range, download: { response }
            )
            let expected = try LiveTVXMLTVParser().parseXML(data: data, channels: requested, now: now)
                .programs.filter { $0.start < range.end && $0.end > range.start }
            XCTAssertEqual(Set(actual.map(\.id)), Set(expected.map(\.id)))
            XCTAssertEqual(Set(actual.map(\.channelID)), Set(expected.map(\.channelID)))
        }
    }

    func testNameMatchingPriorityUsesRequestedSetNotFullCatalog() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("exact", guideID: "news.us"), channel("name", guideID: "NEWS.us")]
        let data = Data("""
        <tv><channel id="news.us"><display-name>News</display-name></channel>
        <programme channel="news.us" start="19700101000140" stop="19700101000820"><title>News</title></programme></tv>
        """.utf8)
        let response = response(data)
        for requested in [[channels[0]], [channels[1]], channels] {
            let actual = try await index.programs(
                from: url, catalog: channels, channels: requested, range: range, download: { response }
            )
            let expected = try LiveTVXMLTVParser().parseXML(data: data, channels: requested, now: now)
            XCTAssertEqual(Set(actual.map(\.id)), Set(expected.programs.map(\.id)))
        }

    }

    func testAccountQueryDoesNotTruncateAtUIWindowLimit() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = (0..<1_000).map { channel("variant-\($0)") }
        let programmes = (0..<25).map {
            "<programme channel=\"news\" start=\"19700101000140\" stop=\"19700101000820\"><title>Show \($0)</title></programme>"
        }.joined()
        let body = response(Data(("<tv>" + programmes + "</tv>").utf8))
        let rows = try await index.programs(
            from: url, catalog: channels, channels: channels, range: range, download: { body }
        )
        XCTAssertEqual(rows.count, 25_000)
        XCTAssertEqual(Set(rows.map(\.channelID)), Set(channels.map(\.id)))
    }

    func testLanguageChangeRebuildsLocalizedIndex() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let channels = [channel("a")]
        let body = response(Data("""
        <tv><programme channel="news" start="19700101000140" stop="19700101000820">
        <title lang="en">English</title><title lang="fr">French</title></programme></tv>
        """.utf8))
        let english = LiveTVGuideIndex(cache: fixture.cache, preferredLanguage: "en")
        let first = try await english.programs(from: url, catalog: channels, channels: channels, range: range, download: { body })
        let french = LiveTVGuideIndex(cache: fixture.reopen(), preferredLanguage: "fr")
        let second = try await french.programs(from: url, catalog: channels, channels: channels, range: range, download: { body })
        XCTAssertEqual(first.map(\.title), ["English"])
        XCTAssertEqual(second.map(\.title), ["French"])
    }

    func testValidEmptyGuideIsReusableWithoutInventingListings() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let download = DownloadCounter(response(Data("<tv/>".utf8)))
        for _ in 0..<2 {
            let rows = try await index.programs(
                from: url, catalog: channels, channels: channels, range: range, download: { await download.get() }
            )
            XCTAssertTrue(rows.isEmpty)
        }
        let count = await download.count
        XCTAssertEqual(count, 1)
    }

    func testPreviousParserEmptyIndexIsRebuiltForShortenedDates() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let channels = [channel("a")]
        let data = Data("""
        <tv><programme channel="news" start="19700101" stop="1970010101"><title>Recovered listing</title></programme></tv>
        """.utf8)
        var legacy = SHA256()
        legacy.update(data: try JSONEncoder().encode(["account-xmltv-stations-v1", nil] as [String?]))
        for channel in channels {
            legacy.update(data: try JSONEncoder().encode(
                [channel.id, channel.name, channel.guideID, channel.guideName, channel.country]
            ))
        }
        func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }
        let oldState = LiveTVGuideIndexState(
            generation: UUID(), projection: hex(legacy.finalize()), digest: hex(SHA256.hash(data: data)),
            lowerBound: .distantPast, upperBound: .distantFuture, expiresAt: .distantFuture
        )
        _ = try await fixture.cache.importGuide(
            data: Data("<tv/>".utf8), sourceID: LiveTVGuideIndex.sourceID(url), channels: channels,
            provider: nil, now: now, sourceURL: url, preferredLanguage: nil, indexState: oldState
        )
        let index = LiveTVGuideIndex(cache: fixture.reopen(), preferredLanguage: nil)
        let download = DownloadCounter(response(data))
        let programs = try await index.programs(
            from: url, catalog: channels, channels: channels, range: range, download: { await download.get() }
        )
        XCTAssertEqual(programs.map(\.title), ["Recovered listing"])
        XCTAssertEqual(programs.first?.start, Date(timeIntervalSince1970: 0))
        XCTAssertEqual(programs.first?.end, Date(timeIntervalSince1970: 3_600))
        let count = await download.count
        XCTAssertEqual(count, 1)
    }

    /// The stations a saved guide retains come from the matcher's rules, so a guide saved under other rules is read again once
    /// (a parent had to delete the cache by hand to see call-sign matches).
    func testAGuideSavedUnderOtherMatcherRulesIsIndexedAgainOnce() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let channels = [channel("a")]
        let data = Data("""
        <tv><programme channel="news" start="19700101" stop="1970010101"><title>Listing</title></programme></tv>
        """.utf8)
        func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }
        func projection(rules: String) throws -> String {
            var hasher = SHA256()
            hasher.update(data: try JSONEncoder().encode([
                "account-xmltv-stations-v3", String(LiveTVXMLTVParser.cacheVersion), rules, nil
            ] as [String?]))
            for channel in channels {
                hasher.update(data: try JSONEncoder().encode(
                    [channel.id, channel.name, channel.guideID, channel.guideName, channel.country]
                ))
            }
            return hex(hasher.finalize())
        }
        func save(rules: String, into cache: LiveTVIndexedCache) async throws {
            let state = LiveTVGuideIndexState(
                generation: UUID(), projection: try projection(rules: rules), digest: hex(SHA256.hash(data: Data("<tv/>".utf8))),
                lowerBound: .distantPast, upperBound: .distantFuture, expiresAt: .distantFuture
            )
            _ = try await cache.importGuide(
                data: Data("<tv/>".utf8), sourceID: LiveTVGuideIndex.sourceID(url), channels: channels,
                provider: nil, now: now, sourceURL: url, preferredLanguage: nil, indexState: state
            )
        }
        let current = LiveTVGuideStationIndex.rulesFingerprint
        try await save(rules: current, into: fixture.cache)
        let reused = LiveTVGuideIndex(cache: fixture.reopen(), preferredLanguage: nil)
        let unchanged = DownloadCounter(response(data))
        _ = try await reused.programs(from: url, catalog: channels, channels: channels, range: range, download: { await unchanged.get() })
        let unchangedCount = await unchanged.count
        XCTAssertEqual(unchangedCount, 0, "A guide saved under the current rules is reused")

        try await save(rules: "an-older-rules-version", into: fixture.cache)
        let stale = LiveTVGuideIndex(cache: fixture.reopen(), preferredLanguage: nil)
        let changed = DownloadCounter(response(data))
        let rows = try await stale.programs(from: url, catalog: channels, channels: channels, range: range, download: { await changed.get() })
        XCTAssertEqual(rows.map(\.title), ["Listing"])
        let changedCount = await changed.count
        XCTAssertEqual(changedCount, 1, "A guide saved under other rules is downloaded and indexed again")
        let again = DownloadCounter(response(data))
        _ = try await stale.programs(from: url, catalog: channels, channels: channels, range: range, download: { await again.get() })
        let againCount = await again.count
        XCTAssertEqual(againCount, 0, "…and only once")
    }

    /// STARTUP-10S: a saved guide for the SAME lineup that was indexed under older matcher rules still answers at once; the
    /// current index is built behind the read, once. A guide saved for another lineup is never answered from.
    func testAGuideSavedUnderOlderRulesAnswersAtOnceWhileTheCurrentIndexIsBuiltInTheBackground() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let channels = [channel("a")]
        func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }
        func saveUnderOlderRules(_ title: String, lineup: [LiveTVChannel]) async throws {
            let data = Data("""
            <tv><programme channel="news" start="19700101000140" stop="19700101000820"><title>\(title)</title></programme></tv>
            """.utf8)
            let state = LiveTVGuideIndexState(
                generation: UUID(), projection: "projection-of-older-rules",
                lineupKey: try LiveTVGuideIndex.lineupKey(lineup, language: nil), digest: hex(SHA256.hash(data: data)),
                lowerBound: .distantPast, upperBound: .distantFuture, expiresAt: .distantFuture
            )
            _ = try await fixture.cache.importGuide(
                data: data, sourceID: LiveTVGuideIndex.sourceID(url), channels: lineup,
                provider: nil, now: now, sourceURL: url, preferredLanguage: nil, indexState: state
            )
        }
        try await saveUnderOlderRules("Saved", lineup: channels)
        let current = Data("""
        <tv><programme channel="news" start="19700101000140" stop="19700101000820"><title>Current</title></programme></tv>
        """.utf8)
        let currentDocument = response(current)
        let release = Mutex(false)
        let downloads = Mutex(0)
        let index = LiveTVGuideIndex(cache: fixture.reopen(), preferredLanguage: nil)
        let served = try await index.programs(from: url, catalog: channels, channels: channels, range: range) {
            downloads.withLock { $0 += 1 }
            while !release.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(20)) }
            return currentDocument
        }
        XCTAssertEqual(served.map(\.title), ["Saved"], "the older index answers without waiting for the download")
        release.withLock { $0 = true }
        await index.waitForReindexForTesting()
        XCTAssertEqual(downloads.withLock { $0 }, 1, "the current index is built once, behind the read")
        let after = try await index.programs(from: url, catalog: channels, channels: channels, range: range) {
            XCTFail("indexed under the current rules: no further download")
            throw URLError(.badServerResponse)
        }
        XCTAssertEqual(after.map(\.title), ["Current"])

        // Another lineup: the older index says nothing about the new channels, so nothing is answered from it.
        try await saveUnderOlderRules("Saved", lineup: channels)
        let changed = channels + [channel("b", guideID: "sport", name: "Sport")]
        let other = LiveTVGuideIndex(cache: fixture.reopen(), preferredLanguage: nil)
        let counter = DownloadCounter(currentDocument)
        let rows = try await other.programs(from: url, catalog: changed, channels: changed, range: range) { await counter.get() }
        XCTAssertEqual(rows.map(\.title), ["Current"])
        let count = await counter.count
        XCTAssertEqual(count, 1, "a changed lineup is indexed before it answers")
    }

    func testIndexedQueryEnforcesLanguageEpisodeAndRatingTextBudget() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = (0..<1_000).map { channel("variant-\($0)") }
        let text = String(repeating: "x", count: 16_384)
        let data = Data("""
        <tv><programme channel="news" start="19700101000140" stop="19700101000820">
        <title>News</title><language>\(text)</language><episode-num>\(text)</episode-num>
        <rating><value>\(text)</value></rating></programme></tv>
        """.utf8)
        let body = response(data)
        do {
            _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range, download: { body })
            XCTFail("All retained programme text must count toward the output budget.")
        } catch { XCTAssertEqual(error as? LiveTVSourceImportError, .guideTooLarge) }
        do {
            _ = try await index.cachedPrograms(from: url, channels: channels, range: range) { channels }
            XCTFail("Saved reads must enforce the same text budget")
        } catch { XCTAssertEqual(error as? LiveTVSourceImportError, .guideTooLarge) }
    }

    func testQueuedDifferentSourceCanCancelWithoutWaitingForCurrentImport() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let url = url
        let otherURL = try XCTUnwrap(URL(string: "https://fixture.test/other.xml"))
        let range = range
        let download = HeldDownload(response(document()))
        let first = Task { try await index.programs(
            from: url, catalog: channels, channels: channels, range: range, download: { try await download.get() }
        ) }
        await download.waitUntilStarted()
        let second = Task { try await index.programs(
            from: otherURL, catalog: channels, channels: channels, range: range, download: { try await download.get() }
        ) }
        await index.waitForAdmissionForTesting()
        second.cancel()
        do { _ = try await second.value; XCTFail("Queued consumer must cancel promptly.") }
        catch { XCTAssertTrue(error is CancellationError) }
        await download.release()
        let rows = try await first.value
        XCTAssertEqual(rows.map(\.title), ["Bulletin"])
        let count = await download.count
        XCTAssertEqual(count, 1)
    }

    func testExplicitlyRevalidatingUnchangedBodyKeepsGeneration() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let download = DownloadCounter(response(document(), expires: .distantPast))
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range, download: { await download.get() })
        let first = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        _ = try await index.programs(
            from: url, catalog: channels, channels: channels, range: range, trustsGuideIDs: false, forcing: true
        ) { _ in .document(await download.get()) }
        let second = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        let count = await download.count
        XCTAssertEqual(count, 2)
        XCTAssertEqual(first?.generation, second?.generation)
    }

    func testFailedReplacementKeepsCommittedRowsAndDoesNotAdvanceFreshness() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let initial = response(document(), expires: .distantPast)
        let old = try await index.programs(from: url, catalog: channels, channels: channels, range: range, download: { initial })
        let sourceID = LiveTVGuideIndex.sourceID(url)
        let saved = try await fixture.cache.guideIndexState(sourceID: sourceID, sourceURL: url)
        let state = try XCTUnwrap(saved)
        let invalid = response(Data("<tv><programme".utf8))
        do {
            _ = try await index.programs(
                from: url, catalog: channels, channels: channels, range: range, trustsGuideIDs: false, forcing: true
            ) { _ in .document(invalid) }
            XCTFail("Malformed replacement must fail.")
        } catch { XCTAssertEqual(error as? LiveTVSourceImportError, .invalidGuide) }
        let current = try await fixture.cache.guideIndexState(sourceID: sourceID, sourceURL: url)
        let retained = try await fixture.cache.indexedAccountPrograms(
            sourceID: sourceID, sourceURL: url, generation: state.generation, channels: channels, range: range
        )
        XCTAssertEqual(state.generation, current?.generation)
        XCTAssertEqual(state.expiresAt, current?.expiresAt)
        XCTAssertEqual(retained, old)
    }

    func testNoStoreRevokesPersistedRowsEvenWhenReplacementIsMalformed() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let initial = response(document(), expires: .distantPast)
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range, download: { initial })
        let invalid = response(Data("<tv>".utf8), persists: false)
        do {
            _ = try await index.programs(
                from: url, catalog: channels, channels: channels, range: range, trustsGuideIDs: false, forcing: true
            ) { _ in .document(invalid) }
            XCTFail("Invalid no-store body must fail.")
        } catch { XCTAssertEqual(error as? LiveTVSourceImportError, .invalidGuide) }
        let state = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        XCTAssertNil(state)
    }

    func testNoStoreNeverCreatesAnIndexAndUsesRequestedChannelsOnly() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a"), channel("b", name: "Different station")]
        let download = DownloadCounter(response(document(), persists: false))
        for requested in channels {
            let rows = try await index.programs(
                from: url, catalog: channels, channels: [requested], range: range, download: { await download.get() }
            )
            XCTAssertEqual(rows.map(\.channelID), [requested.id])
        }
        let state = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        let count = await download.count
        XCTAssertNil(state)
        XCTAssertEqual(count, 2)
    }

    func testManualInvalidationBypassesFreshnessAndTeardownRejectsAdmission() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let initial = response(document())
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range, download: { initial })
        await index.invalidate()
        let updated = response(document(title: "Updated"))
        let rows = try await index.programs(from: url, catalog: channels, channels: channels, range: range, download: { updated })
        XCTAssertEqual(rows.map(\.title), ["Updated"])
        await index.cancel()
        do {
            _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range, download: { initial })
            XCTFail("Closed index must reject work.")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testRenamingOrAddingChannelsWithoutAGuideIDKeepsTheSavedGuide() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        func event(_ id: String, _ name: String) -> LiveTVChannel {
            LiveTVChannel(
                id: id, number: 0, name: name, category: "Live TV", symbol: "tv",
                accent: 0, source: .iptv, tagline: "", guideID: nil
            )
        }
        let download = DownloadCounter(response(document()))
        let morning = [channel("a"), event("e1", "NEXT | Final | 19:45")]
        _ = try await index.programs(from: url, catalog: morning, channels: morning, range: range, download: { await download.get() })
        let evening = [channel("a"), event("e1", "NO EVENT STREAMING"), event("e2", "LIVE | Replay")]
        let rows = try await index.programs(from: url, catalog: evening, channels: evening, range: range, download: { await download.get() })
        XCTAssertEqual(rows.map(\.channelID), ["a"])
        var count = await download.count
        XCTAssertEqual(count, 1, "Event channels cannot have listings, so they must not force a download")
        let cached = try await index.cachedPrograms(from: url, channels: [evening[0]], range: range) {
            [evening[0]]
        }
        XCTAssertEqual(cached, rows, "Whole lineup and guided subset have the same v2 projection")

        let renamed = [channel("a", name: "News HD")] + evening.dropFirst()
        _ = try await index.programs(from: url, catalog: renamed, channels: renamed, range: range, download: { await download.get() })
        count = await download.count
        XCTAssertEqual(count, 2, "A change to a channel that has a guide ID still rebuilds")
    }

    func testAccountGuideFindsListingsFiledUnderAnotherSpellingOfTheGuideIDOnce() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        func show(_ station: String, _ title: String) -> String {
            "<programme channel=\"\(station)\" start=\"19700101000140 +0000\" stop=\"19700101000820 +0000\"><title>\(title)</title></programme>"
        }
        let xml = Data(("<tv><channel id=\"Alibi.uk\"><display-name>Alibi</display-name></channel>"
            + "<channel id=\"alibi.uk\"><display-name>Alibi</display-name></channel>"
            + "<channel id=\"BBC1.uk\"><display-name>BBC One</display-name></channel>"
            + "<channel id=\"bbc1.uk\"><display-name>BBC One</display-name></channel>"
            + show("alibi.uk", "Drama") + show("BBC1.uk", "Own") + show("bbc1.uk", "Other") + "</tv>").utf8)
        let lineup = [
            channel("hd", guideID: "Alibi.uk", name: "UK: ALIBI HD"),
            channel("4k", guideID: "Alibi.uk", name: "UK: ALIBI 4K"),
            channel("one", guideID: "BBC1.uk", name: "UK: BBC ONE")
        ]
        let trusted = try await index.programs(
            from: url, catalog: lineup, channels: lineup, range: range, trustsGuideIDs: true
        ) { _ in .document(self.response(xml)) }
        XCTAssertEqual(
            trusted.map { $0.channelID + "=" + $0.title }.sorted(), ["4k=Drama", "hd=Drama", "one=Own"]
        )
        let cached = try await index.cachedPrograms(
            from: url, channels: lineup, range: range, trustsGuideIDs: true
        ) { lineup }
        XCTAssertEqual(cached, trusted)
        await index.invalidate()
        let noStore = response(xml, persists: false)
        let transient = try await index.programs(
            from: url, catalog: lineup, channels: lineup, range: range, trustsGuideIDs: true
        ) { _ in .document(noStore) }
        XCTAssertEqual(transient, trusted, "Empty own spelling falls back; populated own spelling never mixes")
        let saved = response(xml)
        _ = try await index.programs(from: url, catalog: lineup, channels: [], range: range) { saved }
        let strict = try await index.cachedPrograms(from: url, channels: lineup, range: range) { lineup }
        XCTAssertEqual(strict?.map(\.channelID), ["one"], "Other guides keep the stricter rule")
    }

    func testSavedAndNoStoreTrustedGuidesHaveIdenticalListings() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let lineup = [channel("hd", name: "Different"), channel("4k", name: "Another")]
        let xml = Data("""
        <tv><channel id="NEWS"><display-name>Station</display-name></channel>
        <channel id="news"><display-name>Station</display-name></channel>
        <programme channel="NEWS" start="19700101000140" stop="19700101000820"><title>Fallback</title></programme>
        <programme channel="news" start="19700101000140" stop="19700101000820"><title>Own</title></programme></tv>
        """.utf8)
        let stored = response(xml)
        let saved = try await index.programs(
            from: url, catalog: lineup, channels: lineup, range: range, trustsGuideIDs: true
        ) { _ in .document(stored) }
        await index.invalidate()
        let noStore = response(xml, persists: false)
        let transient = try await index.programs(
            from: url, catalog: lineup, channels: lineup, range: range, trustsGuideIDs: true
        ) { _ in .document(noStore) }
        XCTAssertEqual(saved, transient)
        XCTAssertEqual(saved.map(\.title), ["Own", "Own"])
    }

    func testCachedMissesSkipCatalogAndEmptyProbeSkipsListings() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let clock = Mutex(now)
        let index = LiveTVGuideIndex(cache: fixture.cache, clock: { clock.withLock { $0 } })
        let lineup = [channel("a")]
        let reads = Mutex(0)
        let catalog: @Sendable () async throws -> [LiveTVChannel] = {
            reads.withLock { $0 += 1 }; return lineup
        }
        let unsaved = try await index.cachedPrograms(from: url, channels: [], range: range, catalog: catalog)
        XCTAssertNil(unsaved)
        let body = response(document(), expires: now.addingTimeInterval(3_600))
        _ = try await index.programs(from: url, catalog: lineup, channels: [], range: range) { body }
        let outside = DateInterval(start: now.addingTimeInterval(10 * 86_400), duration: 3_600)
        let missing = try await index.cachedPrograms(from: url, channels: [], range: outside, catalog: catalog)
        XCTAssertNil(missing)
        XCTAssertEqual(reads.withLock { $0 }, 0)
        clock.withLock { $0 = now.addingTimeInterval(3_601) }
        let empty = try await index.cachedPrograms(from: url, channels: [], range: range, catalog: catalog)
        XCTAssertEqual(empty, [])
        await index.cancel()
        do {
            _ = try await index.cachedPrograms(from: url, channels: [], range: range, catalog: catalog)
            XCTFail("Closed misses must throw cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testGuideWindowKeepsTwentyThousandProgrammeLimit() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let lineup = [channel("a")]
        let shows = (0..<20_001).map {
            "<programme channel=\"news\" start=\"19700101000140\" stop=\"19700101000820\"><title>Show \($0)</title></programme>"
        }.joined()
        let body = response(Data(("<tv>" + shows + "</tv>").utf8))
        _ = try await index.programs(from: url, catalog: lineup, channels: [], range: range) { body }
        let rows = try await fixture.cache.programs(
            sourceID: LiveTVGuideIndex.sourceID(url), channelIDs: ["news"], range: range,
            limit: 30_000, sourceURL: url
        )
        XCTAssertEqual(rows.count, 20_000)
    }

    func testCachedRequestAndRetainedProgrammeLimits() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let lineup = (0..<2_000).map { channel("variant-\($0)") }
        do {
            _ = try await index.cachedPrograms(from: url, channels: lineup + [channel("extra")], range: range) {
                XCTFail("Oversized request must not read the lineup"); return lineup
            }
            XCTFail("Request limit must be enforced even on a miss")
        } catch { XCTAssertEqual(error as? LiveTVCacheError, .invalidRange) }
        let shows = (0..<126).map {
            "<programme channel=\"news\" start=\"19700101000140\" stop=\"19700101000820\"><title>Show \($0)</title></programme>"
        }.joined()
        let body = response(Data(("<tv>" + shows + "</tv>").utf8))
        _ = try await index.programs(from: url, catalog: lineup, channels: [], range: range) { body }
        do {
            _ = try await index.cachedPrograms(from: url, channels: lineup, range: range) { lineup }
            XCTFail("Fan-out must respect the retained programme limit")
        } catch { XCTAssertEqual(error as? LiveTVSourceImportError, .guideTooLarge) }
    }

    func testProjectionAndRetentionChangesRebuildInsteadOfReturningFalseEmptyCoverage() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let firstChannels = [channel("a")]
        let expanded = firstChannels + [channel("b", guideID: "sport", name: "Sport")]
        let download = DownloadCounter(response(document()))
        _ = try await index.programs(from: url, catalog: firstChannels, channels: firstChannels, range: range, download: { await download.get() })
        let before = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        let rows = try await index.programs(from: url, catalog: expanded, channels: [expanded[1]], range: range, download: { await download.get() })
        let changed = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        XCTAssertEqual(rows.map(\.title), ["Match"])
        XCTAssertNotEqual(before?.generation, changed?.generation)
        let future = DateInterval(start: now.addingTimeInterval(8 * 86_400), duration: 400)
        _ = try await index.programs(from: url, catalog: expanded, channels: expanded, range: future, download: { await download.get() })
        let after = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        XCTAssertNotEqual(changed?.generation, after?.generation)
        let count = await download.count
        XCTAssertEqual(count, 3)
    }

    func testCancellingOneWaiterDoesNotCancelAnotherConsumersImport() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let url = url
        let range = range
        let download = HeldDownload(response(document()))
        let first = Task { try await index.programs(
            from: url, catalog: channels, channels: channels, range: range, download: { try await download.get() }
        ) }
        await download.waitUntilStarted()
        let second = Task { try await index.programs(
            from: url, catalog: channels, channels: channels, range: range, download: { try await download.get() }
        ) }
        await index.waitForWaitersForTesting(2)
        first.cancel()
        do { _ = try await first.value; XCTFail("Cancelled waiter must fail promptly.") }
        catch { XCTAssertTrue(error is CancellationError) }
        await download.release()
        let rows = try await second.value
        XCTAssertEqual(rows.map(\.title), ["Bulletin"])
        let count = await download.count
        XCTAssertEqual(count, 1)
    }

    func testCancelledPinnedProjectionDoesNotInstallMemoForNextConsumer() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let url = url
        let range = range
        let download = DownloadCounter(response(document()))
        let cancelled = Task {
            try await index.programs(from: url, channels: channels, range: range, catalogRevision: "pinned",
                                     pinnedCatalog: {
                withUnsafeCurrentTask { $0?.cancel() }
                return channels
            }, revalidate: { _ in
                XCTFail("A cancelled projection must not reach guide resolution")
                return .document(await download.get())
            })
        }
        do { _ = try await cancelled.value; XCTFail("Cancelled builder returned normally") }
        catch is CancellationError {}
        let maps = Mutex(0)
        let rows = try await index.programs(from: url, channels: channels, range: range, catalogRevision: "pinned",
                                            pinnedCatalog: {
            maps.withLock { $0 += 1 }
            return channels
        }, revalidate: { _ in .document(await download.get()) })
        XCTAssertEqual(rows.map(\.title), ["Bulletin"])
        XCTAssertEqual(maps.withLock { $0 }, 1, "The cancelled builder must not prime the projection memo")
        let downloads = await download.count
        XCTAssertEqual(downloads, 1)
    }

    func testPinnedProjectionSharesColdImportAndCancellationRemainsPerCaller() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let url = url
        let range = range
        let download = HeldDownload(response(document()))
        let maps = Mutex(0)
        let catalog: LiveTVGuideIndex.PinnedCatalog = {
            maps.withLock { $0 += 1 }
            return channels
        }
        let read: @Sendable () async throws -> [LiveTVProgram] = {
            try await index.programs(from: url, channels: channels, range: range, catalogRevision: "pinned",
                                     pinnedCatalog: catalog, revalidate: { _ in .document(try await download.get()) })
        }
        let first = Task { try await read() }
        await download.waitUntilStarted()
        let second = Task { try await read() }
        await index.waitForWaitersForTesting(2)
        first.cancel()
        do { _ = try await first.value; XCTFail("Cancelled caller returned normally") }
        catch is CancellationError {}
        await download.release()
        let rows = try await second.value
        XCTAssertEqual(rows.map(\.title), ["Bulletin"])
        XCTAssertEqual(maps.withLock { $0 }, 1)
        let downloads = await download.count
        XCTAssertEqual(downloads, 1)
    }

    /// A guide refresh falls due while the TV sits idle, so the press that brings the guide back meets a save of a minute.
    func testSavedListingsAreReadWhileARefreshIsBeingSaved() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let now = now
        let index = LiveTVGuideIndex(cache: fixture.cache, clock: { now })
        let channels = [channel("a")]
        let url = url
        let range = range
        let programmes = (0..<1_001).map {
            "<programme channel=\"news\" start=\"19700101000140 +0000\" stop=\"19700101000820 +0000\"><title>New \($0)</title></programme>"
        }.joined()
        let replacement = Data((
            "<tv><channel id=\"news\"><display-name>News</display-name></channel>" + programmes + "</tv>"
        ).utf8)
        let saved = response(document())
        _ = try await index.programs(from: url, catalog: channels, channels: channels, range: range) { saved }

        let saving = expectation(description: "The refresh is partly saved")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        await fixture.cache.setGuideImportProgressForTesting { count in
            guard count == 1_000 else { return }
            saving.fulfill()
            guard release.wait(timeout: .now() + 20) == .success else { throw URLError(.timedOut) }
        }
        let refreshed = response(replacement)
        let refresh = Task {
            try await index.refreshSaved(from: url, catalog: { channels }, trigger: .manual) { _ in .document(refreshed) }
        }
        await fulfillment(of: [saving], timeout: 20)

        let read = expectation(description: "The guide reads its saved listings")
        let reading = Task {
            defer { read.fulfill() }
            return try await index.cachedPrograms(from: url, channels: channels, range: range) { channels }
        }
        await fulfillment(of: [read], timeout: 5)
        release.signal()
        let during = try await reading.value
        XCTAssertEqual(during?.map(\.title), ["Bulletin"], "The previous guide answers until the new one is complete")

        _ = try await refresh.value
        let after = try await index.cachedPrograms(from: url, channels: channels, range: range) { channels }
        XCTAssertEqual(after?.count, 1_001, "The new guide answers once it is saved")
    }

    func testInvalidationCancelsAndDrainsInFlightImport() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let index = LiveTVGuideIndex(cache: fixture.cache)
        let channels = [channel("a")]
        let url = url
        let range = range
        let started = expectation(description: "Download began")
        let task = Task { try await index.programs(
            from: url, catalog: channels, channels: channels, range: range,
            download: {
                started.fulfill()
                try await Task.sleep(for: .seconds(60))
                throw CancellationError()
            }
        ) }
        await fulfillment(of: [started], timeout: 2)
        await index.invalidate()
        do { _ = try await task.value; XCTFail("Invalidated worker must not publish.") }
        catch { XCTAssertTrue(error is CancellationError) }
        let state = try await fixture.cache.guideIndexState(sourceID: LiveTVGuideIndex.sourceID(url), sourceURL: url)
        XCTAssertNil(state)
    }
}

private actor DownloadCounter {
    var count = 0
    let response: XMLTVDownloadedDocument
    init(_ response: XMLTVDownloadedDocument) { self.response = response }
    func get() -> XMLTVDownloadedDocument { count += 1; return response }
}

private actor HeldDownload {
    var count = 0
    let response: XMLTVDownloadedDocument
    var started: CheckedContinuation<Void, Never>?
    var releaseContinuation: CheckedContinuation<Void, Never>?
    init(_ response: XMLTVDownloadedDocument) { self.response = response }
    func get() async throws -> XMLTVDownloadedDocument {
        count += 1
        started?.resume()
        started = nil
        await withCheckedContinuation { releaseContinuation = $0 }
        try Task.checkCancellation()
        return response
    }
    func waitUntilStarted() async {
        if count == 0 { await withCheckedContinuation { started = $0 } }
    }
    func release() { releaseContinuation?.resume(); releaseContinuation = nil }
}
