import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import ProviderIPTV

final class IPTVLineupTests: XCTestCase {
    private let key = Data(repeating: 7, count: 32)

    private func location() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root.appendingPathComponent("catalog.sqlite")
    }

    private func live(_ id: String, title: String = "Channel", number: Int? = nil) -> IPTVRecord {
        IPTVRecord(
            item: .init(id: id, title: title, kind: .video, libraryID: "live"),
            channelNumber: number, isLive: true
        )
    }

    private func entries() -> [IPTVLineupEntry] {
        var full = live("live:1", title: "Nyheter Ünïcode 📺", number: 12)
        full.item.posterURL = URL(string: "https://logos.example.test/one.png?size=2")
        full.item.tags = ["News", "", "Sverige"]
        full.guideID = "news.se"
        full.guideName = "Nyheter"
        full.guideCountry = "SE"
        full.guideLanguage = "SV"
        full.replay = .xtream(LiveTVReplayAvailability(retentionDays: 2, xtreamTimeZoneID: "Europe/Stockholm")!, hls: false)
        return [IPTVLineupEntry(full), IPTVLineupEntry(live("live:2", title: ""))]
    }

    private func replace(library: String, with records: [IPTVRecord], in catalog: IPTVCatalog) throws {
        try catalog.beginImport()
        defer { catalog.discardImport() }
        for record in records { try catalog.insert(record, into: .incoming) }
        try catalog.commitImport(library: library, scope: library)
    }

    private func playlistRows(_ urls: [String]) throws -> [IPTVRecord] {
        var parser = M3UPlaylistParser().makeCatalogStream()
        let text = "#EXTM3U\n" + urls.map { "#EXTINF:-1 group-title=\"News\",Aurora News\n\($0)\n" }.joined()
        try parser.append(Data(text.utf8))
        _ = try parser.finish()
        return parser.takeCatalogEntries().flatMap(IPTVMapping.playlistEntry)
    }

    private func imported(_ urls: [String], secrets: Set<String> = []) throws -> [IPTVRecord] {
        let catalog = try IPTVCatalog(url: location(), key: key)
        try catalog.beginImport()
        defer { catalog.discardImport() }
        var collisions = Set<String>()
        for row in try playlistRows(urls) { try catalog.insertPlaylistLive(row, secrets: secrets, collidedIDs: &collisions) }
        try catalog.commitImport(library: nil, scope: "playlist")
        return try catalog.records(where: "live = 1", values: [], order: "id")
    }

    func testPlaylistEndpointCollisionsAreOrderIndependentAndKeepEveryEndpoint() throws {
        let urls = ["https://tv.example.test/london/index.m3u8", "https://tv.example.test/manchester/index.m3u8",
                    "https://tv.example.test/glasgow/index.m3u8"]
        for count in [2, 3] {
            let forward = try imported(Array(urls.prefix(count)))
            let reverse = try imported(Array(urls.prefix(count).reversed()))
            XCTAssertEqual(forward.count, count)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: forward.map { ($0.streamURL, $0.item.id) }),
                           Dictionary(uniqueKeysWithValues: reverse.map { ($0.streamURL, $0.item.id) }))
            XCTAssertTrue(forward.allSatisfy { $0.item.id.count == "live:".count + 64 + 1 + 24 })
        }
    }

    func testPlaylistEndpointFingerprintKeepsChannelQueryButNotCredentialsOrExpiry() throws {
        let separate = try imported(["https://tv.example.test/play/index.m3u8?id=1", "https://tv.example.test/play/index.m3u8?id=2"])
        XCTAssertEqual(separate.count, 2)
        let rotated = try imported(["https://tv.example.test/play/index.m3u8?id=1&token=first&exp=1",
                                    "http://TV.example.test/play/index.m3u8?exp=2&token=second&id=1"])
        XCTAssertEqual(rotated.count, 1)
        let old = try imported(["https://tv.example.test/user/old-secret/london/index.m3u8?route=old-secret",
                                "https://tv.example.test/user/old-secret/manchester/index.m3u8?route=old-secret"],
                               secrets: ["user", "old-secret"])
        let new = try imported(["https://tv.example.test/user/new-secret/london/index.m3u8?route=new-secret",
                                "https://tv.example.test/user/new-secret/manchester/index.m3u8?route=new-secret"],
                               secrets: ["user", "new-secret"])
        XCTAssertEqual(old.map(\.item.id), new.map(\.item.id))
        XCTAssertEqual(try imported(["https://tv.example.test/london/index.m3u8"]).map(\.item.id),
            ["live:8a4d20c7d8a897d8d23488c884ae6b969c123296cc909a52df0e75c3aaeffd6c"])
    }

    func testDiscardedPlaylistCollisionCannotLeakIntoRetriedImport() throws {
        let catalog = try IPTVCatalog(url: location(), key: key)
        var collisions = Set<String>()
        let rows = try playlistRows(["https://tv.example.test/london/index.m3u8", "https://tv.example.test/manchester/index.m3u8"])
        let first = try catalog.beginImport()
        for row in rows { try catalog.insertPlaylistLive(row, secrets: [], collidedIDs: &collisions) }
        catalog.discardImport(first)
        let second = try catalog.beginImport()
        defer { catalog.discardImport(second) }
        collisions = []
        XCTAssertTrue(try catalog.records(where: "1 = 1", values: [], in: .incoming).isEmpty)
        try catalog.insertPlaylistLive(rows[0], secrets: [], collidedIDs: &collisions)
        try catalog.commitImport(library: nil, scope: "playlist")
        XCTAssertEqual(try catalog.records(where: "1 = 1", values: []).map(\.item.id), [rows[0].item.id])
    }

    func testLineupSurvivesEncodingWithAbsentAndEmptyFields() throws {
        let entries = entries()
        let data = try XCTUnwrap(IPTVLineupEntry.encode(entries))
        XCTAssertEqual(IPTVLineupEntry.decode(data), entries)
        XCTAssertEqual(IPTVLineupEntry.decode(try XCTUnwrap(IPTVLineupEntry.encode([]))), [])
    }

    func testOldLineupAndRecordWithoutLanguageStillDecode() throws {
        var data = Data([1, 1, 0, 0, 0])
        for value in ["old", "Aurora News"] {
            var length = UInt32(value.utf8.count).littleEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(contentsOf: value.utf8)
        }
        for _ in 0..<5 { data.append(contentsOf: [255, 255, 255, 255]) }
        data.append(contentsOf: [0, 0, 0, 0])
        let decoded = try XCTUnwrap(IPTVLineupEntry.decode(data))
        XCTAssertEqual(decoded.map(\.title), ["Aurora News"])
        XCTAssertNil(decoded.first?.guideLanguage)
        let oldRecord = try JSONEncoder().encode(live("old", title: "Aurora News"))
        XCTAssertNil(try JSONDecoder().decode(IPTVRecord.self, from: oldRecord).guideLanguage)
    }

    func testLegacyLineupRestoresWithoutInventingArchiveSupport() throws {
        let entry = IPTVLineupEntry(live("live:1"))
        // Construct a genuine v1 blob (no tag table, string channelNumber, no guideLanguage, no replay).
        var legacy = Data([1, 1, 0, 0, 0])
        for value in [entry.id, entry.title] {
            var length = UInt32(value.utf8.count).littleEndian
            withUnsafeBytes(of: &length) { legacy.append(contentsOf: $0) }
            legacy.append(contentsOf: value.utf8)
        }
        // Five absent optional strings: channelNumber, posterURL, guideID, guideName, guideCountry.
        for _ in 0..<5 { legacy.append(contentsOf: [255, 255, 255, 255]) }
        // Zero tags.
        legacy.append(contentsOf: [0, 0, 0, 0])
        let saved = try XCTUnwrap(IPTVLineupEntry.decode(legacy))
        XCTAssertEqual(saved, [entry])
        XCTAssertNil(saved.first?.replayAvailability)
    }

    func testXtreamArchiveRequiresUsablePanelTimeAndHonorsHLSOnlyOutput() throws {
        let object: IPTVObject = ["stream_id": .number(8), "tv_archive": .number(1), "tv_archive_duration": .text("5")]
        XCTAssertNil(try IPTVMapping.listEntry(object, library: "live").replay)
        XCTAssertNil(try IPTVMapping.listEntry(object, library: "live", archiveTimeZone: "not-a-zone").replay)
        let record = try IPTVMapping.listEntry(object, library: "live", archiveTimeZone: "UTC", outputFormats: ["m3u8"])
        guard case .xtream(let policy, true) = record.replay else { return XCTFail("Expected HLS-only archive.") }
        XCTAssertEqual(policy.retentionDays, 5)
        XCTAssertNil(try IPTVMapping.listEntry(object, library: "movies", archiveTimeZone: "UTC").replay)
        var malformed = object
        malformed["tv_archive_duration"] = .boolean(true)
        XCTAssertNil(try IPTVMapping.listEntry(malformed, library: "live", archiveTimeZone: "UTC").replay)
    }

    func testVersionTwoLineupIsRebuiltBecauseItsLayoutIsAmbiguous() throws {
        var data = try XCTUnwrap(IPTVLineupEntry.encode([IPTVLineupEntry(live("live:1"))]))
        data[data.startIndex] = 2
        XCTAssertNil(IPTVLineupEntry.decode(data))
    }

    func testDamagedLineupIsRejectedRatherThanPartlyRead() throws {
        let data = try XCTUnwrap(IPTVLineupEntry.encode(entries()))
        XCTAssertNil(IPTVLineupEntry.decode(Data()))
        XCTAssertNil(IPTVLineupEntry.decode(data.dropLast()))
        XCTAssertNil(IPTVLineupEntry.decode(data + [0]))
        var otherVersion = data
        otherVersion[otherVersion.startIndex] = 0xff
        XCTAssertNil(IPTVLineupEntry.decode(otherVersion))
        var inflatedCount = data
        inflatedCount.replaceSubrange(1..<5, with: [0xFE, 0xFF, 0xFF, 0xFF])
        XCTAssertNil(IPTVLineupEntry.decode(inflatedCount))
        for length in 0..<data.count { XCTAssertNil(IPTVLineupEntry.decode(data.prefix(length))) }
    }

    func testSavedLineupIsReturnedOnlyForItsCatalogueStateAndKey() throws {
        let url = try location()
        let catalog = try IPTVCatalog(url: url, key: key)
        XCTAssertNil(try catalog.lineup(token: "one"))
        try catalog.saveLineup(entries(), token: "one")
        XCTAssertEqual(try catalog.lineup(token: "one"), entries())
        XCTAssertNil(try catalog.lineup(token: "two"))

        let reopened = try IPTVCatalog(url: url, key: key)
        XCTAssertEqual(try reopened.lineup(token: "one"), entries())
        let otherKey = try IPTVCatalog(url: url, key: Data(repeating: 8, count: 32))
        XCTAssertNil(try otherKey.lineup(token: "one"))
    }

    func testChangingLiveRecordsDiscardsTheSavedLineup() throws {
        let catalog = try IPTVCatalog(url: location(), key: key)
        try replace(library: "live", with: [live("live:1")], in: catalog)

        try catalog.saveLineup(entries(), token: "one")
        let revision = try catalog.state("live-revision")
        try catalog.insert(live("live:1", title: "Renamed"))
        XCTAssertNil(try catalog.lineup(token: "one"))
        XCTAssertNotEqual(try catalog.state("live-revision"), revision)

        try catalog.saveLineup(entries(), token: "one")
        try replace(library: "live", with: [live("live:2")], in: catalog)
        XCTAssertNil(try catalog.lineup(token: "one"))

        try catalog.saveLineup(entries(), token: "one")
        try replace(library: "live", with: [], in: catalog)
        XCTAssertNil(try catalog.lineup(token: "one"), "Removing every channel changes the lineup too.")
    }

    func testChangingOtherLibrariesKeepsTheSavedLineup() throws {
        let catalog = try IPTVCatalog(url: location(), key: key)
        try replace(library: "live", with: [live("live:1")], in: catalog)
        try catalog.saveLineup(entries(), token: "one")
        let revision = try catalog.state("live-revision")

        let movie = IPTVRecord(item: .init(id: "movie:1", title: "Movie", kind: .movie, libraryID: "movies"))
        try replace(library: "movies", with: [movie], in: catalog)
        try catalog.insert(movie)

        XCTAssertEqual(try catalog.lineup(token: "one"), entries())
        XCTAssertEqual(try catalog.state("live-revision"), revision)
    }

    func testChannelProjectionInvalidatesForChangedSameAndMissingRevision() async throws {
        for revisionMode in ["changed", "same", "missing"] {
            let (reader, writer, _) = try await guideLookupFixture()
            let savedRevision = try XCTUnwrap(writer.state("live-revision"))
            let before = try await reader.cachedLiveTVCatalog()
            XCTAssertEqual(before?.channels.map(\.name), ["Original"])
            let cached = try await reader.cachedLiveTVCatalog()
            XCTAssertEqual(cached?.channels, before?.channels)

            var replacement = live("live:1", title: "Replacement", number: 42)
            replacement.item.tags = ["New group"]
            replacement.item.posterURL = URL(string: "https://fixture.test/replacement.png")
            replacement.guideID = "replacement.guide"
            replacement.guideName = "Replacement guide"
            replacement.guideCountry = "GB"
            try writer.execute("BEGIN IMMEDIATE")
            try writer.insert(replacement)
            if revisionMode == "same" { try writer.setState("live-revision", savedRevision) }
            if revisionMode == "missing" { try writer.execute("DELETE FROM state WHERE key = 'live-revision'") }
            try writer.execute("COMMIT")

            let latest = try await reader.cachedLiveTVCatalog()
            let expected = ServerLiveTVChannel(
                id: "live:1", name: "Replacement", number: "42", imageURL: replacement.item.posterURL,
                groups: ["New group"], guideID: "replacement.guide", guideName: "Replacement guide", guideCountry: "GB"
            )
            XCTAssertEqual(latest?.channels, [expected])
            XCTAssertEqual(before?.channels.map(\.name), ["Original"], "Previously returned values stay immutable")
            var callerCopy = try XCTUnwrap(latest?.channels)
            callerCopy.removeAll()
            let again = try await reader.cachedLiveTVCatalog()
            XCTAssertEqual(again?.channels, [expected], "Caller mutation must not corrupt the cache")
            try replace(library: "live", with: [], in: writer)
            let empty = try await reader.cachedLiveTVCatalog()
            XCTAssertEqual(empty?.channels, [], "Removing every channel must discard the cached projection")
        }
    }

    func testGuideLookupInvalidatesOnExternalCommitEvenAtSameRevisionAndCount() async throws {
        let (reader, writer, original) = try await guideLookupFixture()
        let savedRevision = try XCTUnwrap(writer.state("live-revision"))
        try writer.execute("BEGIN IMMEDIATE")
        try writer.insert(live("live:1", title: "Replacement"))
        try writer.setState("live-revision", savedRevision)
        try writer.execute("COMMIT")

        let current = try await reader.isCurrentGuideLineup(original)
        XCTAssertFalse(current)
        let latest = try await reader.savedGuideLineup()
        XCTAssertNotEqual(latest?.revision, original.revision)
        XCTAssertEqual(latest?.ordered.map(\.name), ["Replacement"])
        XCTAssertEqual(latest?.byID["live:1"]?.name, "Replacement")
    }

    func testGuideLookupRemainsCurrentAfterUnrelatedExternalCommit() async throws {
        let (reader, writer, original) = try await guideLookupFixture()
        try writer.setState("unrelated", "1")

        let matches = try await reader.guideLineupStillMatches(original)
        XCTAssertTrue(matches)
    }

    func testGuideLookupRemainsCurrentAfterIdenticalReimport() async throws {
        let (reader, writer, original) = try await guideLookupFixture()
        let savedRevision = try XCTUnwrap(writer.state("live-revision"))
        try replace(library: "live", with: [live("live:1", title: "Original")], in: writer)
        XCTAssertNotEqual(try XCTUnwrap(writer.state("live-revision")), savedRevision)

        let matches = try await reader.guideLineupStillMatches(original)
        XCTAssertTrue(matches)
    }

    func testGuideLineupContentComparisonRejectsChangesAtSameRevisionAndCount() async throws {
        let (reader, writer, original) = try await guideLookupFixture()
        let savedRevision = try XCTUnwrap(writer.state("live-revision"))
        try writer.execute("BEGIN IMMEDIATE")
        try writer.insert(live("live:1", title: "Replacement"))
        try writer.setState("live-revision", savedRevision)
        try writer.execute("COMMIT")

        let matches = try await reader.guideLineupStillMatches(original)
        XCTAssertFalse(matches)
    }

    func testUnversionedGuideLineupValidatesRecordsRatherThanUsingLegacySentinel() async throws {
        let (reader, writer, original) = try await guideLookupFixture()
        let stamp = try XCTUnwrap(writer.state("live"))
        let token = [stamp, "", "", "", "1"].joined(separator: "|")
        try writer.execute("BEGIN IMMEDIATE")
        try writer.insert(live("live:1", title: "Legacy replacement"))
        try writer.execute("DELETE FROM state WHERE key = 'live-revision'")
        try writer.saveLineup([IPTVLineupEntry(live("live:1", title: "Original"))], token: token)
        try writer.execute("COMMIT")
        let legacy = try await reader.savedGuideLineup()
        XCTAssertNotNil(original.revision)
        XCTAssertNil(legacy?.revision)
        XCTAssertEqual(legacy?.ordered.map(\.name), ["Legacy replacement"])
        XCTAssertEqual(legacy?.byID["live:1"]?.name, "Legacy replacement")
    }

    private func guideLookupFixture() async throws -> (IPTVClient, IPTVCatalog, IPTVClient.SavedGuideLineup) {
        let root = try location().deletingLastPathComponent()
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://fixture.test")),
            username: "fixture-user", password: "fixture-password"
        )
        let writer = try IPTVCatalog(url: root.appendingPathComponent(credential.identity.uuidString + ".sqlite"),
                                     key: credential.catalogKey)
        try replace(library: "live", with: [live("live:1", title: "Original")], in: writer)
        let reader = try IPTVClient(credential: credential, directory: root, configuration: .ephemeral)
        addTeardownBlock { await reader.cancel() }
        let saved = try await reader.savedGuideLineup()
        let original = try XCTUnwrap(saved)
        XCTAssertEqual(original.ordered.map(\.name), ["Original"])
        return (reader, writer, original)
    }

    func testAnotherConnectionCommitChangesTheDataVersion() throws {
        let url = try location()
        let catalog = try IPTVCatalog(url: url, key: key)
        let before = try catalog.dataVersion()
        try catalog.insert(live("live:1"))
        XCTAssertEqual(try catalog.dataVersion(), before, "A connection's own writes are tracked by the persisted lineup revision.")

        let other = try IPTVCatalog(url: url, key: key)
        try other.insert(live("live:2"))
        XCTAssertNotEqual(try catalog.dataVersion(), before)
    }

    func testXtreamIsAdultFlagPropagatesThroughLineupAndCatalog() throws {
        let payload: IPTVObject = [
            "stream_id": .text("555"),
            "name": .text("Playboy TV"),
            "category_id": .text("10"),
            "is_adult": .number(1)
        ]
        let record = try IPTVMapping.listEntry(payload, library: "live", categories: ["10": "Entertainment"])
        XCTAssertEqual(record.item.officialRating, "18+")

        let adultEntry = IPTVLineupEntry(record)
        let normalEntry = IPTVLineupEntry(live("live:556", title: "News One"))
        XCTAssertTrue(adultEntry.isAdult)
        XCTAssertFalse(normalEntry.isAdult)

        let encoded = try XCTUnwrap(IPTVLineupEntry.encode([adultEntry, normalEntry]))
        let decoded = try XCTUnwrap(IPTVLineupEntry.decode(encoded))
        XCTAssertEqual(decoded, [adultEntry, normalEntry])
        XCTAssertTrue(decoded[0].isAdult)
        XCTAssertFalse(decoded[1].isAdult)

        let built = IPTVCatalogReader.buildLiveChannels(decoded)
        XCTAssertEqual(built.count, 2)
        XCTAssertEqual(built[0].name, "Playboy TV")
        XCTAssertEqual(built[0].groups, ["Entertainment"])
        XCTAssertTrue(built[0].isAdult)
        XCTAssertFalse(built[1].isAdult)

        var v4 = Data([4])
        func appendU32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { v4.append(contentsOf: $0) } }
        func appendText(_ text: String?) {
            guard let text else { appendU32(UInt32.max); return }
            appendU32(UInt32(text.utf8.count))
            v4.append(contentsOf: text.utf8)
        }
        appendU32(1)
        appendText("Entertainment")
        appendU32(1)
        appendText("live:555")
        appendText("Playboy TV")
        appendU32(UInt32.max)
        appendText(nil)
        appendText(nil)
        appendText(nil)
        appendText(nil)
        appendText(nil)
        appendU32(1)
        appendU32(0)
        appendU32(UInt32.max)
        appendText(nil)
        let decodedV4 = try XCTUnwrap(IPTVLineupEntry.decode(v4))
        XCTAssertEqual(decodedV4.count, 1)
        XCTAssertFalse(decodedV4[0].isAdult)
    }
}
