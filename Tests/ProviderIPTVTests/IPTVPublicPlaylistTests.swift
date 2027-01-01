import CoreModels
import CoreNetworking
import CryptoKit
import FeatureLiveTVCore
import Foundation
import ProviderIPTV
@testable import TestSupportPerformance
import XCTest

@MainActor
final class IPTVPublicPlaylistTests: XCTestCase {
    // MARK: Small invented playlist (always runs)

    func testSmallPlaylistPreservesEveryRecordAndMetadataField() throws {
        let (source, data) = try smallSource()
        try checkEveryRecord(source, data: data, repeated: Self.smallRepeatedRow)
    }

    func testSmallPlaylistAcceptsBOMAndLineEndingVariants() throws {
        let (source, data) = try smallSource()
        // The public lists are longer than the line limit, so a separator that is not recognised fails there. Comment lines
        // make the small playlist that long too.
        let padding = String(repeating: "# padding\n", count: M3UPlaylistParser.maximumLineBytes / 8)
        let header = data.prefix(through: try XCTUnwrap(data.firstIndex(of: 0x0A)))
        let long = header + Data(padding.utf8) + data.dropFirst(header.count)
        try checkLineEndingVariants(source, data: Data(long), repeated: Self.smallRepeatedRow)

        // Separators that change from line to line, with no newline at the end.
        let separators = ["\r\n", "\r", "\n", "\u{2028}", "\u{000B}", "\u{000C}", "\u{0085}", "\u{2029}"]
        let lines = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines).components(separatedBy: "\n")
        let mixed = lines.enumerated().map { $1 + ($0 == lines.count - 1 ? "" : separators[$0 % separators.count]) }
        check(try M3UPlaylistParser().parse(Data(mixed.joined().utf8)), against: source, repeated: Self.smallRepeatedRow)
    }

    func testSmallPlaylistReachesTheGuideWithoutCreatingVideoLibraries() async throws {
        let (source, data) = try smallSource()
        try await checkReachesGuide(source, data: data, httpEntries: source.entries + 1)
    }

    // MARK: Full public lists (opt in)

    func testFrozenPublicPlaylistsPreserveEveryRecordAndMetadataField() throws {
        for (source, data) in try frozenSources() {
            try checkEveryRecord(source, data: data)
        }
    }

    func testFrozenPublicPlaylistsAcceptBOMAndLineEndingVariants() throws {
        for (source, data) in try frozenSources() {
            try checkLineEndingVariants(source, data: data)
        }
    }

    /// `repeated` is a row the playlist lists twice: `parse` folds the second into the first and adds its groups,
    /// while the catalogue stream hands both to the index.
    private func checkEveryRecord(_ source: FrozenSource, data: Data, repeated: Repeat? = nil) throws {
        let parser = M3UPlaylistParser(permitsAuthenticationHeaders: true)
        check(try parser.parse(data), against: source, repeated: repeated)
        check(try parser.parse(String(decoding: data, as: UTF8.self)), against: source, repeated: repeated)
        var catalog = source.channels
        if let repeated { catalog.append(repeated.channel) }
        for chunkSize in [1, 7, 4_096, 65_536] {
            var stream = parser.makeCatalogStream()
            var entries: [M3UPlaylistParser.CatalogEntry] = []
            for start in stride(from: 0, to: data.count, by: chunkSize) {
                try stream.append(data.subdata(in: start..<min(start + chunkSize, data.count)))
                entries += stream.takeCatalogEntries()
                XCTAssertLessThanOrEqual(stream.bufferedByteCount, M3UPlaylistParser.maximumLineBytes + 3)
            }
            let result = try stream.finish()
            entries += stream.takeCatalogEntries()
            XCTAssertEqual(stream.byteCount, data.count, source.name)
            XCTAssertEqual(result.entryCount, catalog.count, source.name)
            XCTAssertEqual(result.skippedEntryCount, 0, source.name)
            XCTAssertEqual(result.declaredGuideURLs.map(\.absoluteString), source.guides, source.name)
            XCTAssertTrue(result.channels.isEmpty, "Catalogue mode must not retain a second complete catalogue")
            XCTAssertEqual(entries.count, catalog.count, source.name)
            for (entry, expected) in zip(entries, catalog) {
                check(entry.channel, against: expected, source: source.name)
                XCTAssertEqual(entry.attributes, expected.attributes, "\(source.name): \(expected.name)")
                XCTAssertNil(entry.duration, source.name)
                XCTAssertEqual(entry.hasExplicitName, expected.hasExplicitName ?? true, "\(source.name): \(expected.name)")
            }
        }
    }

    private func checkLineEndingVariants(_ source: FrozenSource, data: Data, repeated: Repeat? = nil) throws {
        let text = String(decoding: data, as: UTF8.self)
        for separator in ["\r\n", "\r", "\u{0085}", "\u{2028}", "\u{2029}"] {
            let variant = "\u{FEFF}" + text.trimmingCharacters(in: .newlines)
                .replacingOccurrences(of: "\n", with: separator)
            check(try M3UPlaylistParser().parse(Data(variant.utf8)), against: source, repeated: repeated)
        }
    }

    func testFrozenPublicPlaylistsReachTheGuideWithoutCreatingVideoLibraries() async throws {
        for (source, data) in try frozenSources() {
            try await checkReachesGuide(source, data: data, httpEntries: source.entries)
        }
    }

    private func checkReachesGuide(_ source: FrozenSource, data: Data, httpEntries: Int) async throws {
        try await check(Source(
            name: source.name, url: "https://fixture.invalid/" + source.file,
            file: source.file, entries: source.entries, httpEntries: httpEntries,
            bytes: data.count, sha256: nil, error: nil
        ), data: data, expectedNames: Set(source.channels.map(\.name)))
    }

    /// Times the full public lists when they are configured, otherwise generated rows of the same size and shape.
    func testPerformanceFrozenPublicPlaylistParsing() async throws {
        try PerformanceProbe.requireEnabled()
        let sources = try Self.fullListsDirectory == nil ? generatedSources() : frozenSources().map { source, data in
            (data: data, entries: source.entries, lastID: source.channels.last?.id)
        }
        let chunks = sources.map { source in
            stride(from: 0, to: source.data.count, by: 16_384).map {
                source.data.subdata(in: $0..<min($0 + 16_384, source.data.count))
            }
        }
        for catalog in [false, true] {
            try await PerformanceProbe.measure(self, scenario: catalog ? "m3u-public-catalog" : "m3u-public-data") {
                var records = 0
                var bytes = 0
                for _ in 0..<10 {
                    for (index, source) in sources.enumerated() {
                        let data = source.data
                        let parser = M3UPlaylistParser(permitsAuthenticationHeaders: true)
                        let result: M3UPlaylistImport
                        var count = 0
                        var lastID: String?
                        if catalog {
                            var stream = parser.makeCatalogStream()
                            for chunk in chunks[index] {
                                try stream.append(chunk)
                                let entries = stream.takeCatalogEntries()
                                count += entries.count
                                lastID = entries.last?.channel.id ?? lastID
                            }
                            result = try stream.finish()
                            let entries = stream.takeCatalogEntries()
                            count += entries.count
                            lastID = entries.last?.channel.id ?? lastID
                        } else {
                            result = try parser.parse(data)
                            count = result.channels.count
                            lastID = result.channels.last?.id
                        }
                        XCTAssertEqual(result.entryCount, source.entries)
                        XCTAssertEqual(result.skippedEntryCount, 0)
                        XCTAssertEqual(count, source.entries)
                        XCTAssertEqual(lastID, source.lastID)
                        records += count
                        bytes += data.count
                    }
                }
                XCTAssertEqual(records, 21_900)
                return ["records": records, "bytes": bytes, "playlists": 50]
            }
        }
    }

    private func generatedSources() -> [(data: Data, entries: Int, lastID: String?)] {
        [464, 705, 590, 255, 176].enumerated().map { list, count in
            var text = "#EXTM3U url-tvg=\"https://fixture.invalid/guide-\(list).xml.gz\"\n"
            var lastID: String?
            for row in 1...count {
                let id = "generated-\(list)-\(row)"
                let name = "Generated Channel \(row)"
                let url = "https://fixture.invalid/live/\(list)/\(row).m3u8"
                text += "#EXTINF:-1 channel-id=\"\(id)\" tvg-id=\"\(id)\" tvg-chno=\"\(row)\" tvg-name=\"\(name)\" "
                    + "tvg-logo=\"https://fixture.invalid/logo/\(list)/\(row).png\" group-title=\"Group \(row % 20)\",\(name)\n\(url)\n"
                lastID = Self.channelID(tvgID: id, name: name, url: url)
            }
            return (data: Data(text.utf8), entries: count, lastID: lastID)
        }
    }

    private static func channelID(tvgID: String, name: String, url: String) -> String {
        "iptv-" + DigestHex.encode(SHA256.hash(data: Data([tvgID, name, url].joined(separator: "\u{1F}").utf8)))
    }

    /// A folder holding `expected.json` and the five captured public lists it describes. They are not in the repository:
    /// `PLOZZ_PUBLIC_PLAYLISTS_DIR` points at a local copy (prefix it with `TEST_RUNNER_` when running through xcodebuild).
    private static var fullListsDirectory: URL? {
        ProcessInfo.processInfo.environment["PLOZZ_PUBLIC_PLAYLISTS_DIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private func frozenSources() throws -> [(FrozenSource, Data)] {
        guard let directory = Self.fullListsDirectory else {
            throw XCTSkip("Set PLOZZ_PUBLIC_PLAYLISTS_DIR to run against the full public lists.")
        }
        let manifest = try JSONDecoder().decode(
            FrozenManifest.self, from: Data(contentsOf: directory.appendingPathComponent("expected.json"))
        )
        XCTAssertEqual(manifest.sources.map(\.name), [
            "plutotv_us", "plex_us", "samsungtvplus_us", "roku_all", "tubi_all"
        ])
        XCTAssertEqual(manifest.sources.map(\.entries), [464, 705, 590, 255, 176])
        return try manifest.sources.map { source in
            let data = try Data(contentsOf: directory.appendingPathComponent(source.file))
            XCTAssertEqual(data.count, source.bytes, source.name)
            XCTAssertEqual(DigestHex.encode(SHA256.hash(data: data)), source.sha256, source.name)
            XCTAssertEqual(source.channels.count, source.entries, source.name)
            return (source, data)
        }
    }

    private func check(_ result: M3UPlaylistImport, against source: FrozenSource, repeated: Repeat? = nil) {
        var channels = source.channels
        if let repeated, channels.indices.contains(repeated.of) {
            channels[repeated.of].tagline = channels[repeated.of].groups.joined(separator: " • ")
            channels[repeated.of].groups = repeated.mergedGroups
        }
        XCTAssertEqual(result.entryCount, source.entries + (repeated == nil ? 0 : 1), source.name)
        XCTAssertEqual(result.skippedEntryCount, repeated == nil ? 0 : 1, source.name)
        XCTAssertEqual(result.declaredGuideURLs.map(\.absoluteString), source.guides, source.name)
        XCTAssertEqual(result.channels.count, channels.count, source.name)
        for (channel, expected) in zip(result.channels, channels) {
            check(channel, against: expected, source: source.name)
        }
    }

    private func check(_ channel: M3UPlaylistChannel, against expected: ExpectedChannel, source: String) {
        let source = "\(source): \(expected.name)"
        XCTAssertEqual(channel.id, expected.id, source)
        XCTAssertEqual(channel.name, expected.name, source)
        XCTAssertEqual(channel.number, expected.number, source)
        XCTAssertEqual(channel.streamURL?.absoluteString, expected.streamURL, source)
        XCTAssertEqual(channel.logoURL?.absoluteString, expected.logoURL, source)
        XCTAssertEqual(channel.guideID, expected.guideID, source)
        XCTAssertEqual(channel.guideName, expected.guideName, source)
        XCTAssertEqual(channel.groups, expected.groups, source)
        XCTAssertEqual(channel.category, expected.groups.first ?? "Other", source)
        XCTAssertEqual(channel.tagline, expected.tagline
            ?? (expected.groups.isEmpty ? "Other" : expected.groups.joined(separator: " • ")), source)
        XCTAssertNil(channel.language, source)
        XCTAssertNil(channel.country, source)
        XCTAssertNil(channel.replayTemplate, source)
        XCTAssertTrue(channel.httpHeaders.isEmpty, source)
    }

    private struct FrozenManifest: Decodable { let sources: [FrozenSource] }
    private struct FrozenSource: Decodable {
        let name: String
        let file: String
        let entries: Int
        let bytes: Int
        let sha256: String
        let guides: [String]
        let channels: [ExpectedChannel]
    }
    private struct ExpectedChannel: Decodable {
        let id: String
        let name: String
        let number: Int
        let streamURL: String
        let logoURL: String?
        let guideID: String?
        let guideName: String?
        var groups: [String]
        let attributes: [String: String]
        /// Nil in `expected.json`, where every row has a title.
        var hasExplicitName: Bool?
        /// Set where the tagline is not simply the groups: a folded repeat adds groups but keeps the first tagline.
        var tagline: String?
    }
    private struct Repeat {
        let of: Int
        let mergedGroups: [String]
        let channel: ExpectedChannel
    }

    // MARK: Small playlist expectations

    // Written by hand from the parser's intended behaviour. The number in each comment is the row in `small.m3u`.
    // Format features and the rows that cover them ("lists" = the feature occurs in the full public lists):
    //   header: url-tvg, x-tvg-url, tvg-url, comma-separated and repeated guide links, .xml and .xml.gz   line 1 (lists)
    //   comment line after the header (line 2), blank line (after 5)                                       (lists)
    //   attribute sets: six attributes 1,2,4,5; three with no tvg-name/number 3                           (lists)
    //   attribute order, repeated spaces and tabs 6; capitalised keys 38
    //   quoting: double 1; single 19; unquoted 20; escaped quote 21; double inside single 18
    //   channel numbers: given 1; empty 2; absent 3; duplicate 30; fractional 31; zero 32; channel-number 33 (2, 3: lists)
    //   ids: long hex pair 2, digits 3, letters and digits 4 (lists); channel-id only 25; none 26; empty tvg-id 27;
    //        same tvg-id on two channels 28, 29; same channel listed twice 1 + last
    //   names: apostrophe 7; curly apostrophe and ellipsis 8; & 9; colon 12; slash 13; parentheses 14; pipe 15;
    //        accented 16; non-Latin 17; double quotes 18; long 42              (lists but 17, 18)
    //   commas: in tvg-name but not the title 10 (lists); in the title 11; in single and escaped quotes 19, 21
    //   title: differs from tvg-name 10 (lists); empty 22; empty without tvg-name 23; padded 24
    //   groups: & 9, comma 11, + 12, leading digit 13, accented 16, non-Latin 17, apostrophe 7, 8 (lists);
    //        empty 35; absent 36; several, padded and repeated 37; #EXTGRP fallback 40, overridden 41
    //   addresses: .m3u8 1; no suffix 4; query 5 (lists); plain http and .ts 6; padded line 24
    //   logos: .png 1 (lists); no suffix 3; empty 34; absent 7; very long line 39 (lists have ~500 characters)
    //   line endings: LF in the file; BOM, CRLF, CR, NEL, U+2028, U+2029, VT, FF and no final newline in the variants
    //   size: a file longer than the 64 KiB line limit, in each line-ending variant                       (lists)

    private static func row(
        _ number: Int, _ name: String, _ groups: [String], _ path: String, _ attributes: [String: String],
        logo: String? = nil, guideID: String? = nil, guideName: String? = nil, explicitName: Bool = true
    ) -> ExpectedChannel {
        let url = path.contains("://") ? path : "https://fixture.invalid/live/" + path
        let tvgID = attributes["tvg-id"]?.trimmingCharacters(in: .whitespaces) ?? ""
        return ExpectedChannel(
            // The id is made from the title the list states, so an untitled row hashes an empty one.
            id: channelID(tvgID: tvgID, name: explicitName ? name : "", url: url), name: name, number: number, streamURL: url,
            logoURL: logo.map { "https://fixture.invalid/logo/" + $0 },
            guideID: guideID ?? (tvgID.isEmpty ? nil : tvgID), guideName: guideName, groups: groups,
            attributes: attributes, hasExplicitName: explicitName
        )
    }

    /// A row carrying the public lists' full attribute set, with the same text in `tvg-name` and the title.
    private static func full(
        _ number: Int, _ id: String, _ chno: String, _ name: String, _ group: String, _ path: String, logo: String
    ) -> ExpectedChannel {
        row(number, name, [group], path, [
            "channel-id": id, "tvg-id": id, "tvg-chno": chno, "tvg-name": name,
            "tvg-logo": "https://fixture.invalid/logo/" + logo, "group-title": group
        ], logo: logo, guideName: name)
    }

    /// A numbered `ch-NN` row whose `tvg-name` is `alias` (the title when not given).
    private static func named(_ n: Int, _ name: String, _ group: String, alias: String? = nil) -> ExpectedChannel {
        row(100 + n, name, [group], "\(n < 10 ? "0" : "")\(n).m3u8", [
            "tvg-id": "ch-\(n < 10 ? "0" : "")\(n)", "tvg-chno": "\(100 + n)", "tvg-name": alias ?? name, "group-title": group
        ], guideName: alias ?? name)
    }

    /// A row with only an id, a number and a group.
    private static func plain(_ number: Int, _ name: String, _ file: Int, _ attributes: [String: String],
                              groups: [String] = ["News"], guideID: String? = nil) -> ExpectedChannel {
        row(number, name, groups, "\(file).m3u8", attributes, guideID: guideID)
    }

    private static let smallChannels: [ExpectedChannel] = [
        full(101, "ch-01", "101", "Alder News", "News", "01.m3u8", logo: "01.png"),                          // 1
        full(2, "0a1b2c3d4e5f-0a1b2c3d4e5f", "", "123Birch!", "Kids", "02.m3u8", logo: "02.png"),              // 2
        row(3, "Cedar Crime 360", ["Fast Test"], "03.m3u8", [                                                  // 3
            "tvg-id": "400000003", "tvg-logo": "https://fixture.invalid/logo/03", "group-title": "Fast Test"
        ], logo: "03"),
        full(1600, "TEST000004", "1600", "4 Dune Street", "Drama", "04", logo: "04.png"),                    // 4
        full(105, "ch-05", "105", "Elm Films", "Movies", "05?X-Plex-Token=fixture-0", logo: "05.png"),        // 5
        full(106, "ch-06", "106", "Fir Reordered", "Movies", "http://fixture.invalid/live/06.ts", logo: "06.png"), // 6
        named(7, "Gale's Kitchen", "Children's TV"),
        named(8, "Hazel’s Trooper’s Tales…", "It’s Anime"),
        named(9, "I&J Crime", "Action & Drama"),
        named(10, "Juniper She Wrote", "Crime", alias: "Juniper, She Wrote"),
        named(11, "Kapok, The Sequel", "Sports, Outdoors"),
        named(12, "LRC: Larch en español", "History + Science"),
        named(13, "Maple 24/7", "3X3 Test"),
        named(14, "Nutmeg (East)", "Auto & Motorsports"),
        named(15, "Oak | Extra", "News"),
        named(16, "Pine Clásicos y Más ñ", "Telenovelas y Películas"),
        named(17, "Рябина 東京 قناة", "Новости"),
        named(18, "The \"Quoted\" Spruce", "Talk"),
        named(19, "Single Quoted", "Comedy", alias: "Single, Quoted"),
        plain(120, "Unquoted Willow", 20, ["tvg-id": "ch-20", "tvg-chno": "120", "group-title": "Movies"], groups: ["Movies"]),
        named(21, "Say Yew", "Talk", alias: "Say \"Yew\", Twice"),
        row(122, "Name From Attribute", ["News"], "22.m3u8",                                                   // 22
            ["tvg-id": "ch-22", "tvg-chno": "122", "tvg-name": "Name From Attribute", "group-title": "News"],
            guideName: "Name From Attribute"),
        row(123, "Channel 23", ["News"], "23.m3u8", ["tvg-id": "ch-23", "tvg-chno": "123", "group-title": "News"], // 23
            explicitName: false),
        row(124, "Padded Title", ["News"], "24.m3u8",                                                          // 24
            ["tvg-id": " ch-24 ", "tvg-chno": "124", "tvg-name": " Padded Alias ", "group-title": " News "],
            guideName: "Padded Alias"),
        plain(125, "Channel Id Only", 25, ["channel-id": "only-25", "tvg-chno": "125", "group-title": "News"], guideID: "only-25"),
        plain(126, "No Identifiers", 26, ["tvg-chno": "126", "group-title": "News"]),
        plain(127, "Empty Guide Id", 27, ["channel-id": "only-27", "tvg-id": "", "tvg-chno": "127", "group-title": "News"],
              guideID: "only-27"),
        plain(128, "Shared Id East", 28, ["tvg-id": "shared", "tvg-chno": "128", "group-title": "News"]),
        plain(129, "Shared Id West", 29, ["tvg-id": "shared", "tvg-chno": "129", "group-title": "News"]),
        plain(101, "Repeated Number", 30, ["tvg-id": "ch-30", "tvg-chno": "101", "group-title": "News"]),
        plain(31, "Fractional Number", 31, ["tvg-id": "ch-31", "tvg-chno": "12.5", "group-title": "News"]),
        plain(32, "Zero Number", 32, ["tvg-id": "ch-32", "tvg-chno": "0", "group-title": "News"]),
        plain(733, "Alternate Number", 33, ["tvg-id": "ch-33", "channel-number": "733", "group-title": "News"]),
        plain(134, "Empty Logo", 34, ["tvg-id": "ch-34", "tvg-chno": "134", "tvg-logo": "", "group-title": "News"]),
        plain(135, "Empty Group", 35, ["tvg-id": "ch-35", "tvg-chno": "135", "group-title": ""], groups: []),
        plain(136, "No Group", 36, ["tvg-id": "ch-36", "tvg-chno": "136"], groups: []),
        plain(137, "Several Groups", 37, ["tvg-id": "ch-37", "tvg-chno": "137", "group-title": "News; Local ;news;"],
              groups: ["News", "Local"]),
        plain(138, "Capital Keys", 38, ["tvg-id": "ch-38", "tvg-chno": "138", "group-title": "News"]),
        full(139, "ch-39", "139", "Long Address", "News", "39.m3u8",                                          // 39
             logo: "39" + String(repeating: "x", count: 400) + ".png"),
        plain(140, "Grouped By Directive", 40, ["tvg-id": "ch-40", "tvg-chno": "140"], groups: ["Fallback Group"]),
        plain(141, "Own Group Wins", 41, ["tvg-id": "ch-41", "tvg-chno": "141", "group-title": "News"]),
        plain(142, "Larkspur Documentary Showcase With A Very Long Running Title East", 42,
              ["tvg-id": "ch-42", "tvg-chno": "142", "group-title": "News"])
    ]

    /// The last row lists the first channel again under a second group.
    private static let smallRepeatedRow: Repeat = {
        var attributes = smallChannels[0].attributes
        attributes["group-title"] = "Local"
        return Repeat(of: 0, mergedGroups: ["News", "Local"], channel: row(
            101, "Alder News", ["Local"], "01.m3u8", attributes, logo: "01.png", guideName: "Alder News"
        ))
    }()

    private func smallSource() throws -> (FrozenSource, Data) {
        let data = try Data(contentsOf: XCTUnwrap(Bundle.module.resourceURL)
            .appendingPathComponent("Fixtures/SmallPlaylist/small.m3u"))
        // One literal digest, computed outside the parser, so the id recipe cannot drift along with the helper above.
        XCTAssertEqual(Self.smallChannels[0].id, "iptv-3ad0b156133c73e21522c59324621936177eb216f925949b524601673f6b5ae8")
        return (FrozenSource(
            name: "small", file: "small.m3u", entries: Self.smallChannels.count, bytes: data.count, sha256: "",
            guides: ["a.xml.gz", "b.xml", "c.xml"].map { "https://fixture.invalid/guide-" + $0 },
            channels: Self.smallChannels
        ), data)
    }

    func testCapturedPublicPlaylistsReachTheGuideWithoutCreatingVideoLibraries() async throws {
        let corpus = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/iptv-playlist-corpus")
        let manifestURL = corpus.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw XCTSkip("Opt in with python3 tools/iptv-playlist-corpus.py; no network is used by this test")
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        XCTAssertFalse(manifest.sources.isEmpty)
        for source in manifest.sources {
            if let error = source.error {
                XCTFail("Public corpus download failed for \(source.name): \(error)")
                continue
            }
            let data = try Data(contentsOf: corpus.appendingPathComponent(source.file))
            XCTAssertEqual(data.count, source.bytes, source.name)
            XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), source.sha256)
            try await check(source, data: data)
        }
    }

    private func check(_ source: Source, data: Data, expectedNames: Set<String>? = nil) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            IPTVFixture.state.reset()
            try? FileManager.default.removeItem(at: root)
        }
        let origin = try XCTUnwrap(URL(string: source.url))
        var parser = M3UPlaylistParser(baseURL: origin, permitsAuthenticationHeaders: true).makeCatalogStream()
        try parser.append(data)
        _ = try parser.finish()
        let entries = parser.takeCatalogEntries()
        XCTAssertEqual(entries.count, source.httpEntries, "\(source.name): unsupported lines must not become channels")
        let expectedNames = expectedNames ?? Set(entries.map(\.channel.name))
        XCTAssertFalse(expectedNames.isEmpty, source.name)
        // A fork may warm guide metadata during enrollment. Keep that request
        // hermetic instead of following a capture's declared production guide.
        IPTVFixture.state.handler = { request in
            if request.url?.path == "/corpus-guide.xml" {
                return (200, ["Content-Type": "application/xml"], Data("<tv/>".utf8))
            }
            return (200, [:], data)
        }
        let credential = try IPTVCredential(
            mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/" + source.file)),
            guideURL: XCTUnwrap(URL(string: "https://provider.test/corpus-guide.xml"))
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: source.name, deviceID: "corpus",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        let provider = try IPTVProvider(
            context: .init(session: session, accountID: source.name, credentialRevision: .init(),
                           localMediaContext: .init(accountID: source.name, profileID: "corpus", profileNamespace: nil)),
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        do {
            let libraries = try await provider.libraries()
            XCTAssertTrue(libraries.isEmpty, "\(source.name) invented VOD libraries: \(libraries.map(\.id))")
            let channels = try await provider.liveTVChannels()
            XCTAssertEqual(Set(channels.map(\.name)), expectedNames, source.name)
            let context = LiveTVAuthorizedServerProvider(
                accountID: source.name, authorizationID: "corpus", kind: .iptv, provider: provider
            )
            var configuration = LiveTVSourcesConfiguration()
            let enrollment = LiveTVServerEnrollmentCoordinator()
            let added = await enrollment.refresh(
                choices: [.init(id: source.name, name: source.name, userName: "IPTV", kind: .iptv)],
                resolver: { $0 == source.name ? context : nil },
                configuration: { configuration }, suppressedAccountIDs: { [] },
                apply: { configuration = $0 }
            )
            XCTAssertEqual(added.count, 1, source.name)
            let imports = LiveTVImportModel(
                configuration: configuration, serverProviderResolver: { $0 == source.name ? context : nil }
            )
            let model = LiveTVModel(channels: [])
            await imports.reload(into: model)
            XCTAssertEqual(imports.catalogPhase, .loaded, source.name)
            XCTAssertNil(imports.serverSources.first?.failure, source.name)
            XCTAssertEqual(model.visibleChannels.count, channels.count, source.name)
            XCTAssertEqual(imports.serverChannelReferences.count, channels.count, source.name)
            print("IPTV_CORPUS name=\(source.name) input=\(try XCTUnwrap(source.entries)) parsed=\(entries.count) channels=\(channels.count) libraries=\(libraries.count)")
        } catch {
            await provider.teardown()
            throw error
        }
        await provider.teardown()
    }

    private struct Manifest: Decodable { let sources: [Source] }
    private struct Source: Decodable {
        let name: String
        let url: String
        let file: String
        let entries: Int?
        let httpEntries: Int?
        let bytes: Int?
        let sha256: String?
        let error: String?
    }
}
