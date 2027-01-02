import CoreModels
import CoreNetworking
import CryptoKit
import Foundation
@testable import ProviderIPTV
import XCTest

final class IPTVProviderTests: XCTestCase {
    func testChannelIDAliasImprovesGuideMatchingWithoutReplacingSavedItems() throws {
        var identities: [String] = []
        for attributes in ["", "channel-id=\"guide.alias\" logo=\"https://example.test/logo.png\" channel-number=\"42\""] {
            var parser = M3UPlaylistParser().makeCatalogStream()
            try parser.append(Data("#EXTM3U\n#EXTINF:-1 \(attributes),Station\nhttps://example.test/live.ts\n".utf8))
            _ = try parser.finish()
            let record = try XCTUnwrap(parser.takeCatalogEntries().flatMap(IPTVMapping.playlistEntry).first)
            identities.append(record.item.id)
            XCTAssertTrue(record.isLive)
            if !attributes.isEmpty {
                XCTAssertEqual(record.guideID, "guide.alias")
                XCTAssertEqual(record.channelNumber, 42)
                XCTAssertEqual(record.item.posterURL?.absoluteString, "https://example.test/logo.png")
            }
        }
        XCTAssertEqual(identities[0], identities[1])
    }

    func testXtreamMissingNamesUseNativeIdentityWithoutChangingNamedEntries() throws {
        for (library, field, prefix) in [
            ("live", "stream_id", "live"), ("movies", "stream_id", "movie"),
            ("series", "series_id", "series")
        ] {
            for name: IPTVValue? in [nil, .null, .text("")] {
                var value: IPTVObject = [field: .number(123), "category_id": .text("7")]
                value["name"] = name
                let record = try IPTVMapping.listEntry(value, library: library, categories: ["7": "Fixture"])
                XCTAssertEqual(record.item.id, "\(prefix):123")
                XCTAssertEqual(record.streamID, "123")
                XCTAssertEqual(record.item.title, "123")
                XCTAssertEqual(record.item.tags, ["Fixture"])
                XCTAssertEqual(record.isLive, library == "live")
            }
            let named = try IPTVMapping.listEntry(
                [field: .text("00123"), "name": .text("  Provider title  ")], library: library
            )
            XCTAssertEqual(named.item.title, "  Provider title  ")
            XCTAssertEqual(named.streamID, "00123")
            for identifier: IPTVValue? in [nil, .null, .text(""), .text("invalid")] {
                var value: IPTVObject = ["name": .text("")]
                value[field] = identifier
                XCTAssertThrowsError(try IPTVMapping.listEntry(value, library: library)) {
                    XCTAssertEqual($0 as? IPTVError, .malformed)
                }
            }
        }
    }

    func testXtreamChannelNumberMapsPositiveIntegersForLiveEntriesOnly() throws {
        for (raw, expected) in [
            (IPTVValue.number(4), 4),
            (.text("42"), 42),
            (.text(" 101 "), 101),
            (.text("007"), 7),
            (.number(0), nil),
            (.text("0"), nil),
            (.number(-3), nil),
            (.text("-3"), nil),
            (.number(4.5), nil),
            (.text("4.5"), nil),
            (.text("+4"), nil),
            (.boolean(true), nil),
            (.boolean(false), nil),
            (.null, nil),
            (.text(""), nil),
            (.text("   "), nil),
            (.text("abc"), nil),
            (.number(1e30), nil)
        ] as [(IPTVValue, Int?)] {
            let live = try IPTVMapping.listEntry(
                ["stream_id": .number(10), "name": .text("News"), "num": raw], library: "live"
            )
            XCTAssertEqual(live.channelNumber, expected)
        }
        let missing = try IPTVMapping.listEntry(["stream_id": .number(10), "name": .text("News")], library: "live")
        XCTAssertNil(missing.channelNumber)
        let movie = try IPTVMapping.listEntry(
            ["stream_id": .number(20), "name": .text("Movie"), "num": .number(4)], library: "movies"
        )
        XCTAssertNil(movie.channelNumber)
        let series = try IPTVMapping.listEntry(
            ["series_id": .number(30), "name": .text("Series"), "num": .number(4)], library: "series"
        )
        XCTAssertNil(series.channelNumber)
    }

    func testPlaylistDigestsPreserveLegacyIdentity() throws {
        for text in ["", "Leading zeros", "雪\u{1F}https://example.test/video", String(repeating: "x", count: 1_024)] {
            XCTAssertEqual(
                IPTVMapping.digest(text),
                SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
            )
        }
        let result = try M3UPlaylistParser().parse("""
        #EXTM3U
        #EXTINF:-1 tvg-id="station",Café
        https://example.test/video
        """)
        let digestInput = "station\u{1F}Café\u{1F}https://example.test/video"
        let digest = SHA256.hash(data: Data(digestInput.utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(result.channels.first?.id, "iptv-" + digest)
    }

    func testReusableEpisodePatternPreservesNamesAndAttributePrecedence() throws {
        for (name, title, season, episode) in [
            ("Example S02E03", "Example", 2, 3),
            ("Example.s001_e0023.Title", "Example", 1, 23),
            ("雪の物語 S123 E1234", "雪の物語", 123, 1_234),
            ("Example-s03-e04", "Example", 3, 4)
        ] {
            var parser = M3UPlaylistParser().makeCatalogStream()
            try parser.append(Data("#EXTINF:-1,\(name)\nhttps://example.test/video\n".utf8))
            _ = try parser.finish()
            let records = parser.takeCatalogEntries().flatMap(IPTVMapping.playlistEntry)
            XCTAssertEqual(records.map(\.item.kind), [.series, .season, .episode], name)
            XCTAssertEqual(records.first?.item.title, title, name)
            XCTAssertEqual(records.last?.item.seasonNumber, season, name)
            XCTAssertEqual(records.last?.item.episodeNumber, episode, name)
        }
        var parser = M3UPlaylistParser().makeCatalogStream()
        try parser.append(Data("""
        #EXTINF:-1 series-name="Metadata title" season-number="7" episode-number="9",Display S01E02
        https://example.test/one
        #EXTINF:-1,Ordinary live channel
        https://example.test/two
        #EXTINF:-1,Not an episode S01E02extra
        https://example.test/three

        """.utf8))
        _ = try parser.finish()
        let records = parser.takeCatalogEntries().flatMap(IPTVMapping.playlistEntry)
        XCTAssertEqual(records.map(\.item.kind), [.series, .season, .episode, .video, .video])
        XCTAssertEqual(records.first?.item.title, "Metadata title")
        XCTAssertEqual(records[2].item.seasonNumber, 7)
        XCTAssertEqual(records[2].item.episodeNumber, 9)
    }

    func testArrayStreamingAcrossEveryByteBoundary() throws {
        let input = Data(#"[{"name":"quote \" and } [","id":1},{"name":"雪","id":"2"}]"#.utf8)
        for size in 1...input.count {
            var parser = IPTVJSONArrayStream()
            var values: [Data] = []
            for start in stride(from: 0, to: input.count, by: size) {
                try parser.append(input.subdata(in: start..<min(start + size, input.count))) { values.append($0) }
            }
            try parser.finish()
            XCTAssertEqual(values.count, 2)
            XCTAssertEqual(try JSONDecoder().decode(IPTVObject.self, from: values[1]).text("name"), "雪")
        }
    }

    func testArrayStreamRejectsTruncationTrailingDataAndTrailingComma() throws {
        for input in [#"[{"id":1}"#, #"[{"id":1},]"#, #"[{"id":1}] false"#, #"[{"id":1}{"id":2}]"#] {
            XCTAssertThrowsError(try {
                var parser = IPTVJSONArrayStream()
                try parser.append(Data(input.utf8)) { _ in }
                try parser.finish()
            }())
        }
    }

    func testCatalogStreamDoesNotRejectOrAccumulateMoreThanOneHundredThousandEntries() throws {
        var parser = M3UPlaylistParser().makeCatalogStream()
        try parser.append(Data("#EXTM3U\n".utf8))
        let entry = Data("#EXTINF:-1,Channel\nhttps://provider.example/live/1.ts\n".utf8)
        var count = 0
        for _ in 0...M3UPlaylistParser.maximumEntries {
            try parser.append(entry)
            let entries = parser.takeCatalogEntries()
            XCTAssertLessThanOrEqual(entries.count, 1)
            count += entries.count
        }
        let result = try parser.finish()
        XCTAssertEqual(count, 100_001)
        XCTAssertEqual(result.entryCount, count)
        XCTAssertTrue(result.channels.isEmpty)
    }

    func testPlaylistMapsLiveMoviesAndEpisodesSeparately() throws {
        var parser = M3UPlaylistParser().makeCatalogStream()
        try parser.append(Data("""
        #EXTM3U
        #EXTINF:-1 tvg-id="news",News
        https://provider.example/live/u/p/1.ts
        #EXTINF:-1,Movie
        https://provider.example/movie/u/p/2.mkv
        #EXTINF:-1,Series S02E03
        https://provider.example/series/u/p/3.mp4

        """.utf8))
        _ = try parser.finish()
        let records = parser.takeCatalogEntries().flatMap(IPTVMapping.playlistEntry)
        XCTAssertEqual(records.map(\.item.kind), [.video, .movie, .series, .season, .episode])
        XCTAssertEqual(records.filter(\.isLive).count, 1)
        XCTAssertEqual(records.last?.item.seasonNumber, 2)
        XCTAssertEqual(records.last?.item.episodeNumber, 3)
        XCTAssertEqual(records.last?.item.seriesID, records[2].item.id)
    }

    func testCatalogStreamExceedsLegacyByteLimitWithBoundedLineStorage() throws {
        var parser = M3UPlaylistParser().makeCatalogStream()
        try parser.append(Data("#EXTM3U\n".utf8))
        let comment = Data(("#" + String(repeating: "x", count: 65_534) + "\n").utf8)
        while parser.byteCount <= M3UPlaylistParser.maximumBytes {
            try parser.append(comment)
            XCTAssertLessThanOrEqual(parser.bufferedByteCount, M3UPlaylistParser.maximumLineBytes + 3)
            XCTAssertTrue(parser.takeCatalogEntries().isEmpty)
        }

        try parser.append(Data("#EXTINF:-1,News\nhttps://provider.example/live/news.ts\n".utf8))
        let result = try parser.finish()
        XCTAssertEqual(result.entryCount, 1)
        XCTAssertEqual(parser.takeCatalogEntries().count, 1)
        XCTAssertGreaterThan(parser.byteCount, 128 * 1_024 * 1_024)
    }

    func testChannelFileExtensionsDoNotCreateMoviesAndExplicitLiveTypeWins() throws {
        var parser = M3UPlaylistParser().makeCatalogStream()
        try parser.append(Data("""
        #EXTM3U
        #EXTINF:-1 tvg-name="News24 City" group-title="Italy",News24 City
        https://dc3.telesveva.com:4433/news24.mp4
        #EXTINF:-1 tvg-name="Tv Uno" group-title="Italy",Tv Uno
        http://ftp.tiscali.it/francescovernata/TVUNO/monoscopioTvUNOint-1.wmv
        #EXTINF:120 tvg-type="live",Channel S01E01
        https://provider.example/movie/channel.mkv
        #EXTINF:-1 tvg-type="movie",Explicit film
        https://provider.example/film.m3u8
        #EXTINF:3600,Finite video
        https://provider.example/video

        """.utf8))
        _ = try parser.finish()
        let records = parser.takeCatalogEntries().flatMap(IPTVMapping.playlistEntry)
        XCTAssertEqual(records.map(\.item.kind), [.video, .video, .video, .movie, .movie])
        XCTAssertEqual(records.map(\.isLive), [true, true, true, false, false])
        XCTAssertEqual(records.prefix(2).map(\.item.tags), [["Italy"], ["Italy"]])
    }

    func testCatalogAcceptsOversizedOptionalHeaderWithoutRetainingIt() throws {
        var parser = M3UPlaylistParser().makeCatalogStream()
        try parser.append(Data(("#EXTM3U " + String(repeating: "x", count: 70_000)
            + "\n#EXTINF:-1,News\nhttps://provider.example/live/news.ts\n").utf8))
        XCTAssertEqual(try parser.finish().entryCount, 1)
        XCTAssertEqual(parser.takeCatalogEntries().count, 1)
    }

    func testBracketedPlaceholdersAreNotResolvedAgainstThePlaylistOrigin() throws {
        let input = """
        #EXTM3U
        #EXTINF:-1,Unavailable
        [NO PUBLIC STREAM]
        #EXTINF:-1,Relative
        ../channel.m3u8
        #EXTINF:-1,Encoded filename
        %5BChannel%5D.m3u8
        #EXTINF:-1,IPv6
        https://[::1]/channel.m3u8
        #EXTINF:-1,Unsupported
        rtsp://provider.example/channel
        #EXTINF:-1,Missing address
        |User-Agent=Fixture

        """
        let parser = M3UPlaylistParser(baseURL: URL(string: "https://provider.example/lists/channels.m3u8"))
        let legacy = try parser.parse(input)
        XCTAssertEqual(legacy.channels.map(\.name), ["Relative", "Encoded filename", "IPv6"])
        XCTAssertEqual(legacy.skippedEntryCount, 3)
        var stream = parser.makeCatalogStream()
        try stream.append(Data(input.utf8))
        let result = try stream.finish()
        XCTAssertEqual(stream.takeCatalogEntries().map(\.channel.name), ["Relative", "Encoded filename", "IPv6"])
        XCTAssertEqual(result.skippedEntryCount, 3)
    }

    func testRedirectsRemoveHeadersAndRejectCopiedSecretsAndDowngrades() throws {
        let origin = try XCTUnwrap(URL(string: "https://provider.example/list?password=fixture-secret"))
        var original = URLRequest(url: origin)
        original.setValue("Bearer fixture-token", forHTTPHeaderField: "Authorization")
        original.setValue("session=fixture-cookie", forHTTPHeaderField: "Cookie")
        original.setValue("private", forHTTPHeaderField: "X-Provider-Key")
        var redirected = original
        redirected.url = URL(string: "https://cdn.example/video?signature=new-cdn-grant")
        redirected.setValue("bytes=10-", forHTTPHeaderField: "Range")
        let safe = try XCTUnwrap(IPTVRedirectPolicy.request(redirected, previous: origin, original: original))
        XCTAssertNil(safe.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(safe.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(safe.value(forHTTPHeaderField: "X-Provider-Key"))
        XCTAssertEqual(safe.value(forHTTPHeaderField: "Range"), "bytes=10-")
        for destination in [
            "http://provider.example/video", "https://cdn.example/fixture-secret",
            "https://cdn.example/fixture-token"
        ] {
            redirected.url = URL(string: destination)
            XCTAssertNil(IPTVRedirectPolicy.request(redirected, previous: origin, original: original))
        }
        redirected.url = URL(string: "https://cdn.example/movie/user/xtream-password/10.mp4")
        XCTAssertNil(IPTVRedirectPolicy.request(
            redirected, previous: origin, original: original, sensitiveValues: ["xtream-password"]
        ))
    }

    func testGuideRedirectAllowsOnlyStandardSameHostHTTPSUpgradeWithURLCredentials() throws {
        let origin = try XCTUnwrap(URL(string: "http://provider.example/guide?token=fixture-secret"))
        var original = URLRequest(url: origin)
        original.setValue("Bearer fixture-token", forHTTPHeaderField: "Authorization")
        original.setValue("session=fixture-cookie", forHTTPHeaderField: "Cookie")
        original.setValue("private", forHTTPHeaderField: "X-Guide-Key")
        var next = original
        next.url = URL(string: "https://provider.example/guide.xml?token=fixture-secret")
        let upgraded = try XCTUnwrap(IPTVRedirectPolicy.request(
            next, previous: origin, original: original, scope: .guide
        ))
        XCTAssertEqual(upgraded.url, next.url)
        for header in ["Authorization", "Cookie", "X-Guide-Key"] {
            XCTAssertNil(upgraded.value(forHTTPHeaderField: header))
        }
        XCTAssertNil(IPTVRedirectPolicy.request(next, previous: origin, original: original),
                     "Account authentication/catalogue redirect policy is unchanged")
        let secure = try XCTUnwrap(upgraded.url)
        next.url = URL(string: "https://provider.example/final.xml?token=fixture-secret")
        XCTAssertNotNil(IPTVRedirectPolicy.request(next, previous: secure, original: original, scope: .guide))
        for destination in [
            "https://other.example/guide?token=fixture-secret",
            "https://provider.example:8443/guide?token=fixture-secret",
            "http://provider.example/guide?token=fixture-secret"
        ] {
            next.url = URL(string: destination)
            XCTAssertNil(IPTVRedirectPolicy.request(next, previous: secure, original: original, scope: .guide))
        }
        var nonstandard = original
        nonstandard.url = URL(string: "http://provider.example:8080/guide?token=fixture-secret")
        next.url = secure
        XCTAssertNil(IPTVRedirectPolicy.request(
            next, previous: nonstandard.url, original: nonstandard, scope: .guide
        ))
        XCTAssertNil(IPTVRedirectPolicy.request(
            next, previous: URL(string: "https://other.example/return"), original: original, scope: .guide
        ), "A redirect through another host must not inherit the same-host upgrade exception")
    }

    func testGuideRedirectDiagnosticsContainOnlyBoundedReasons() throws {
        let original = URLRequest(url: try XCTUnwrap(URL(string: "https://provider.example/guide?token=fixture-secret")))
        for (destination, reason) in [
            ("http://provider.example/guide", "downgrade"),
            ("https://other.example/fixture-secret", "credentials"),
            ("file:///private/guide.xml", "invalidDestination")
        ] {
            let diagnostic = IPTVGuideDiagnostics.Request()
            let next = URLRequest(url: try XCTUnwrap(URL(string: destination)))
            XCTAssertNil(IPTVRedirectPolicy.request(
                next, previous: original.url, original: original, scope: .guide, diagnostic: diagnostic
            ))
            let summary = diagnostic.summary(rows: nil, error: LiveTVSourceImportError.redirectBlocked)
            XCTAssertTrue(summary.contains("redirects=1 redirectBlocked=\(reason)"))
            for value in ["provider.example", "other.example", "fixture-secret", "/private/"] {
                XCTAssertFalse(summary.contains(value))
            }
        }
    }

    func testDiscardedImportDoesNotReplaceVisibleRecordsForAnotherConnection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.example/list")))
        let url = root.appendingPathComponent("catalog.sqlite")
        let first = try IPTVCatalog(url: url, key: credential.catalogKey)
        let second = try IPTVCatalog(url: url, key: credential.catalogKey)
        try first.insert(IPTVRecord(item: MediaItem(id: "movie:old", title: "Original", kind: .movie, libraryID: "movies")))
        try first.beginImport()
        try first.insert(IPTVRecord(item: MediaItem(id: "movie:new", title: "Replacement", kind: .movie, libraryID: "movies")), into: .incoming)
        XCTAssertEqual(try second.count(where: "1 = 1"), 1)
        XCTAssertEqual(try second.record("movie:old").item.title, "Original")
        try second.beginImport()
        try second.insert(IPTVRecord(item: MediaItem(id: "live:1", title: "News", kind: .video, libraryID: "live")), into: .incoming)
        try second.commitImport(library: "live", scope: "live")
        first.discardImport()
        second.discardImport()
        XCTAssertEqual(try first.count(where: "1 = 1"), 2)
        XCTAssertThrowsError(try first.record("movie:new"))
    }

    func testBatchedImportKeepsReadersAtomicAndHandlesReplacedStagingRows() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.example/list")))
        let url = root.appendingPathComponent("catalog.sqlite")
        let writer = try IPTVCatalog(url: url, key: credential.catalogKey)
        let reader = try IPTVCatalog(url: url, key: credential.catalogKey)
        try writer.insert(IPTVRecord(item: MediaItem(id: "old", title: "Original", kind: .movie, libraryID: "movies")))
        try writer.insert(IPTVRecord(item: MediaItem(id: "live", title: "Retained", kind: .video, libraryID: "live")))
        try writer.setState("movies", "old")
        try writer.beginImport()
        defer { writer.discardImport() }
        for index in 0..<10_005 {
            try writer.insert(IPTVRecord(
                item: MediaItem(id: "movie:\(index)", title: "Movie \(index)", kind: .movie, libraryID: "movies")
            ), into: .incoming)
        }
        for index in 0..<7 {
            try writer.insert(IPTVRecord(
                item: MediaItem(id: "movie:\(index)", title: "Replacement \(index)", kind: .movie, libraryID: "movies")
            ), into: .incoming)
        }
        var checkpoints: [Int] = []
        XCTAssertThrowsError(try writer.commitImport(library: "movies", scope: "movies") { count in
            checkpoints.append(count)
            if count > 0 { throw CancellationError() }
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(checkpoints, [0, 500])
        XCTAssertEqual(try reader.count(where: "1 = 1"), 2)
        XCTAssertEqual(try reader.state("movies"), "old")
        XCTAssertEqual(try reader.record("old").item.title, "Original")

        checkpoints = []
        try writer.commitImport(library: "movies", scope: "movies") { count in
            checkpoints.append(count)
            XCTAssertEqual(try reader.count(where: "1 = 1"), 2)
            XCTAssertEqual(try reader.state("movies"), "old")
            XCTAssertEqual(try reader.record("old").item.title, "Original")
        }
        XCTAssertEqual(checkpoints, Array(stride(from: 0, through: 10_000, by: 500)) + [10_005])
        XCTAssertEqual(try reader.count(where: "library = ?", values: ["movies"]), 10_005)
        XCTAssertEqual(try reader.record("movie:0").item.title, "Replacement 0")
        XCTAssertEqual(try reader.record("movie:10004").item.title, "Movie 10004")
        XCTAssertEqual(try reader.record("live").item.title, "Retained")
        XCTAssertThrowsError(try reader.record("old"))
        XCTAssertNotEqual(try reader.state("movies"), "old")

        try writer.commitImport(library: nil, scope: "playlist") { _ in
            XCTAssertEqual(try reader.count(where: "1 = 1"), 10_006)
            XCTAssertEqual(try reader.record("live").item.title, "Retained")
            try reader.execute("SELECT id FROM entries INDEXED BY catalogue_name")
        }
        XCTAssertEqual(try reader.count(where: "1 = 1"), 10_005)
        XCTAssertThrowsError(try reader.record("live"))
        writer.discardImport()
        try writer.beginImport()
        try writer.commitImport(library: nil, scope: "playlist")
        XCTAssertEqual(try reader.count(where: "1 = 1"), 0)
    }

    func testCancellationBetweenCommitBatchesRestoresThePreviousCatalog() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.example/list")))
        let result = try await Task.detached {
            let catalog = try IPTVCatalog(url: root.appendingPathComponent("catalog.sqlite"), key: credential.catalogKey)
            try catalog.insert(IPTVRecord(item: MediaItem(id: "old", title: "Original", kind: .movie, libraryID: "movies")))
            try catalog.setState("playlist", "old")
            try catalog.beginImport()
            defer { catalog.discardImport() }
            for index in 0..<10_005 {
                try catalog.insert(IPTVRecord(
                    item: MediaItem(id: "\(index)", title: "Movie", kind: .movie, libraryID: "movies")
                ), into: .incoming)
            }
            var checkpoints: [Int] = []
            do {
                try catalog.commitImport(library: nil, scope: "playlist") { count in
                    checkpoints.append(count)
                    if count > 0 { withUnsafeCurrentTask { $0?.cancel() } }
                }
                XCTFail("Cancellation must roll back the replacement before publication")
            } catch is CancellationError {
                XCTAssertEqual(checkpoints, [0, 500])
            }
            return (try catalog.count(where: "1 = 1"), try catalog.state("playlist"))
        }.value
        XCTAssertEqual(result.0, 1)
        XCTAssertEqual(result.1, "old")
    }

    func testCredentialMovesUserInfoIntoHeaderAndKeepsItOutOfDescription() throws {
        let credential = try IPTVCredential(
            mode: .playlist, address: XCTUnwrap(URL(string: "https://viewer:private-pass@provider.example/list.m3u"))
        )
        XCTAssertNil(credential.address.user)
        XCTAssertNil(credential.address.password)
        XCTAssertEqual(credential.headers["Authorization"], "Basic " + Data("viewer:private-pass".utf8).base64EncodedString())
        XCTAssertFalse(credential.description.contains("private-pass"))
        XCTAssertEqual(credential, try IPTVCredential.decode(credential.encoded()))
        XCTAssertTrue(try credential.headers(for: XCTUnwrap(URL(string: "https://cdn.example/stream"))).isEmpty)
        XCTAssertTrue(try credential.headers(for: XCTUnwrap(URL(string: "http://provider.example/stream"))).isEmpty)
    }

    func testCredentialRejectsInjectedAndHopByHopHeaders() throws {
        for headers in [["Cookie": "a=b\r\nInjected: yes"], ["Host": "foreign.example"], ["X-Key": "one", "x-key": "two"]] {
            XCTAssertThrowsError(try IPTVCredential(
                mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.example/list")), headers: headers
            ))
        }
    }

    func testCatalogPersistsSealedDeliveryAndReturnsStablePages() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.example/list")))
        let url = root.appendingPathComponent("catalog.sqlite")
        do {
            let catalog = try IPTVCatalog(url: url, key: credential.catalogKey)
            for index in 0..<101 {
                try catalog.insert(IPTVRecord(
                    item: MediaItem(id: "movie:\(index)", title: String(format: "%03d", index), kind: .movie, libraryID: "movies"),
                    streamURL: XCTUnwrap(URL(string: "https://provider.example/movie/private-password/\(index).mp4"))
                ))
            }
            XCTAssertEqual(try catalog.records(where: "library = ?", values: ["movies"], start: 60, limit: 30).count, 30)
            XCTAssertEqual(try catalog.count(where: "library = ?", values: ["movies"]), 101)
        }
        let bytes = try Data(contentsOf: url)
        XCTAssertNil(bytes.range(of: Data("private-password".utf8)))
        let restored = try IPTVCatalog(url: url, key: credential.catalogKey)
        XCTAssertEqual(try restored.record("movie:4").streamURL?.lastPathComponent, "4.mp4")
    }

    func testM3UHeaderAuthenticationIsOptInAndPreservedByCatalogParser() throws {
        let input = """
        #EXTM3U
        #EXTINF:-1,Private
        https://provider.example/live/1.ts|Authorization=Bearer%20fixture&Cookie=session%3Dfixture&X-Provider-Key=fixture

        """
        var parser = M3UPlaylistParser(permitsAuthenticationHeaders: true).makeCatalogStream()
        try parser.append(Data(input.utf8))
        _ = try parser.finish()
        let entry = try XCTUnwrap(parser.takeCatalogEntries().first)
        XCTAssertEqual(entry.channel.httpHeaders["Authorization"], "Bearer fixture")
        XCTAssertEqual(entry.channel.httpHeaders["Cookie"], "session=fixture")
        XCTAssertEqual(entry.channel.httpHeaders["X-Provider-Key"], "fixture")
        XCTAssertTrue(try M3UPlaylistParser().parse(input).channels[0].httpHeaders.isEmpty)
    }
}
