#if DEBUG
import Foundation
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVGuideMatcherTests: XCTestCase {
    func testMatchesOnlyUniqueDisplayNamesAndTechnicalResolutionSuffixes() {
        let channels = [
            channel(id: "one", name: "ACC Network (720p)", guideID: "ACCNetwork.us@SD"),
            channel(id: "two", name: "Movies! (480p)", guideID: "Movies.us@SD"),
        ]
        let result = LiveTVGuideMatcher().match(
            channels: channels,
            guideChannels: [
                "ACC.Network.us2": ["ACC Network"],
                "Movies!.us2": ["Movies!"],
            ]
        )
        XCTAssertEqual(result["ACC.Network.us2"]?.map(\.id), ["one"])
        XCTAssertEqual(result["Movies!.us2"]?.map(\.id), ["two"])
    }

    func testRejectsAmbiguousNamesDifferentRegionsAffiliatesAndTimeShifts() {
        let channels = [
            channel(id: "a", name: "Comet", guideID: "Comet.us@SD"),
            channel(id: "b", name: "Comet", guideID: "Comet.us@West"),
            channel(id: "c", name: "KABC 7", guideID: "KABC.us"),
            channel(id: "d", name: "HBO", guideID: "HBO.us@East"),
            channel(id: "e", name: "News +1", guideID: "News.us@+1"),
            channel(id: "f", name: "Haunt TV", guideID: "HauntTV.ca@SD"),
        ]
        let result = LiveTVGuideMatcher().match(
            channels: channels,
            guideChannels: [
                "Comet.us2": ["Comet"],
                "WABC.New.York.us2": ["KABC 7"],
                "HBO.us2": ["HBO"],
                "News.us2": ["News +1"],
                "Haunt.TV.us2": ["Haunt TV"],
            ]
        )
        XCTAssertTrue(result.isEmpty)
    }
    func testVerifiedProviderAliasesRemainExactAndConservative() {
        let channels = [
            channel(
                id: "english",
                name: "3ABN English",
                guideID: "3ABNEnglish.us@SD"
            ),
            channel(
                id: "proclaim",
                name: "3ABN Proclaim! Network",
                guideID: "3ABNProclaimNetwork.us@SD"
            ),
        ]
        let result = LiveTVGuideMatcher(aliasSet: .iptvOrgToEPGShareUS2Version1).match(
            channels: channels,
            guideChannels: [
                "3ABN.us2": ["3ABN"],
                "3ABN.Proclaim.Network.us2": ["3ABN Proclaim Network"],
                "3ABN.Radio.Network.us2": ["3ABN Radio Network"],
            ]
        )
        XCTAssertEqual(result["3ABN.us2"]?.map(\.id), ["english"])
        XCTAssertEqual(result["3ABN.Proclaim.Network.us2"]?.map(\.id), ["proclaim"])
        XCTAssertNil(result["3ABN.Radio.Network.us2"])
    }

    func testStreamVariantsWithOneExactIDShareTheGuide() {
        let channels = [
            channel(id: "one", name: "Station SD", guideID: "station"),
            channel(id: "two", name: "Station HD", guideID: "station")
        ]
        let matches = LiveTVGuideMatcher().match(channels: channels, guideChannels: ["station": ["Station"]])
        XCTAssertEqual(Set(matches["station"]?.map(\.id) ?? []), ["one", "two"])
    }

    func testGuideAliasesCannotArbitrarilyChooseBetweenDifferentStations() {
        let channels = [
            channel(id: "one", name: "News", guideID: "a"),
            channel(id: "two", name: "Noticias", guideID: "b")
        ]
        XCTAssertTrue(LiveTVGuideMatcher().match(
            channels: channels, guideChannels: ["station": ["News", "Noticias"]]
        ).isEmpty)
    }

    func testPlutoNativeIDBeatsNamesAndDoesNotGuessWhenIDIsMissing() {
        let id = "62ba60f059624e000781c436"
        let channels = [
            channel(id: "exact", name: "Renamed stream", guideID: "Replay.us@SD",
                    streamURL: "https://jmp2.uk/plu-\(id).m3u8"),
            channel(id: "different-region", name: "Replay", guideID: "Replay.us@HD",
                    streamURL: "https://jmp2.uk/plu-000000000000000000000000.m3u8"),
            channel(id: "lookalike-host", name: "Replay", guideID: "Replay.us@FHD",
                    streamURL: "https://jmp2.uk.example.com/plu-\(id).m3u8")
        ]
        let result = LiveTVGuideMatcher(provider: .pluto).matching(
            channels: channels, guideChannels: [id: ["Replay"]]
        )
        XCTAssertEqual(result.channelsByGuideID[id]?.map(\.id), ["exact"])
        XCTAssertEqual(result.assignments["exact"]?.method, .nativeID)
        XCTAssertEqual(result.assignments.count, 1)
    }

    func testProviderNamesDoNotCrossProvidersOrGuessUnknownStreamOrigins() {
        let channels = [
            channel(id: "plex", name: "Movies (720p) [Not 24/7]", guideID: "Movies.us@SD",
                    streamURL: "https://example-movies-plex.amagi.tv/playlist.m3u8"),
            channel(id: "samsung", name: "Movies", guideID: "Movies.us@HD",
                    streamURL: "https://example-movies-samsungus.amagi.tv/playlist.m3u8"),
            channel(id: "unknown", name: "Movies", guideID: "Movies.us@FHD")
        ]
        let guide = ["station": ["Movies"]]
        let result = LiveTVGuideMatcher(provider: .plex).matching(channels: channels, guideChannels: guide)
        XCTAssertTrue(result.assignments.isEmpty)
        XCTAssertTrue(LiveTVGuideMatcher(provider: .samsung).match(channels: channels, guideChannels: guide).isEmpty)
        XCTAssertTrue(LiveTVGuideMatcher().match(channels: channels, guideChannels: guide).isEmpty)
    }

    func testUSGuideRejectsExplicitForeignSamsungFeedsEvenWithUSPlaylistIDs() {
        let hosts = [
            "station-samsungau.amagi.tv", "station-samsunguk.amagi.tv",
            "station-1-nl.samsung.wurl.tv", "station-samsung-ca.amagi.tv",
            "station-samsungmx.amagi.tv"
        ]
        let channels = hosts.enumerated().map { index, host in
            channel(id: "\(index)", name: "Station", guideID: "Station.us",
                    streamURL: "https://\(host)/playlist.m3u8")
        }
        XCTAssertTrue(LiveTVGuideMatcher(provider: .samsung).match(
            channels: channels, guideChannels: ["Station.us": ["Station"]]
        ).isEmpty)
    }

    func testAccountGuideGivesEveryChannelCarryingAnIDItsListingsWhateverElseIsRequested() {
        let copies = [
            channel(id: "hd", name: "UK: Sky Cinema Premiere HD", guideID: "premiere.uk"),
            channel(id: "4k", name: "UK: Sky Cinema Premiere 4K", guideID: "premiere.uk"),
            channel(id: "backup", name: "VIP | Premiere (backup)", guideID: "premiere.uk"),
            channel(id: "other", name: "Other", guideID: "missing.uk")
        ]
        let guide = ["premiere.uk": ["Sky Cinema Premiere"]]
        let matcher = LiveTVGuideMatcher()
        XCTAssertTrue(
            matcher.match(channels: copies, guideChannels: guide).isEmpty,
            "A playlist paired with another guide keeps the stricter rule"
        )
        let together = matcher.match(channels: copies, guideChannels: guide, trustsGuideIDs: true)
        XCTAssertEqual(together["premiere.uk"]?.map(\.id), ["hd", "4k", "backup"])
        XCTAssertNil(together["missing.uk"])

        let cased = [channel(id: "a", name: "A", guideID: " Premiere.UK "), channel(id: "b", name: "B", guideID: "DAVE.uk")]
        let folded = matcher.match(
            channels: cased, guideChannels: ["premiere.uk": [], "Dave.uk": [], "dave.UK": []], trustsGuideIDs: true
        )
        XCTAssertEqual(folded["premiere.uk"]?.map(\.id), ["a"], "Case and stray spaces do not hide listings")
        XCTAssertEqual(folded["Dave.uk"]?.map(\.id), ["b"])
        XCTAssertEqual(folded["dave.UK"]?.map(\.id), ["b"])
        let own = matcher.matching(
            channels: [channel(id: "c", name: "C", guideID: "Dave.uk")],
            guideChannels: ["Dave.uk": [], "dave.UK": []], trustsGuideIDs: true
        )
        XCTAssertEqual(own.assignments["c"]?.guideChannelID, "Dave.uk")
        for copy in copies.prefix(3) {
            let alone = matcher.match(channels: [copy], guideChannels: guide, trustsGuideIDs: true)
            XCTAssertEqual(alone["premiere.uk"]?.map(\.id), [copy.id])
        }
    }

    func testExplicitGuideIDCanIdentifyAStreamWithUnknownDistributor() {
        let channels = [channel(id: "one", name: "Different name", guideID: "provider-native")]
        let result = LiveTVGuideMatcher(provider: .plex).matching(
            channels: channels, guideChannels: ["provider-native": ["Guide name"]]
        )
        XCTAssertEqual(result.assignments["one"]?.method, .exactID)
    }

    func testSameNamedChannelWithoutGuideIDBlocksPlaylistNameMatch() {
        let guided = channel(id: "guided", name: "ACC Network", guideID: "ACCNetwork.us@SD")
        let unguided = LiveTVChannel(
            id: "unguided", number: 2, name: "ACC Network", category: "Test", symbol: "tv",
            accent: 0, source: .iptv, tagline: "", guideID: nil
        )
        let matcher = LiveTVGuideMatcher()
        let stations = ["ACC.Network.us2": ["ACC Network"]]
        XCTAssertFalse(matcher.match(channels: [guided], guideChannels: stations).isEmpty)
        XCTAssertTrue(matcher.match(channels: [guided, unguided], guideChannels: stations).isEmpty)
    }

    func testBroadcastStationIDMatchesAcrossNetworkAndStationNamespaces() {
        let result = LiveTVGuideMatcher().matching(channels: [
            channel(id: "toronto", name: "Network CBLT-DT (720p)", guideID: "Network.ca@CBLTDT"),
            channel(id: "regina-fr", name: "French network CBKFT-DT", guideID: "FrenchNetwork.ca@CBKFT-DT"),
            channel(id: "los-angeles", name: "Network KTLA", guideID: "Network.us@KTLA")
        ], guideChannels: [
            "CBLTDT.ca@SD": ["Network (CBLT) Toronto"],
            "CBKFTDT.ca@SD": ["French network (CBKFT) Regina"],
            "CBKTDT.ca@SD": ["English network Regina"],
            "KTLA.us@HD": ["Los Angeles"]
        ])
        XCTAssertEqual(result.assignments["toronto"]?.guideChannelID, "CBLTDT.ca@SD")
        XCTAssertEqual(result.assignments["regina-fr"]?.guideChannelID, "CBKFTDT.ca@SD")
        XCTAssertEqual(result.assignments["los-angeles"]?.guideChannelID, "KTLA.us@HD")
        XCTAssertTrue(result.assignments.values.allSatisfy { $0.method == .nativeID })
    }

    func testStationFallbackNeedsCorroborationNotJustACallSignShapedWord() {
        for (title, id, station) in [
            ("Network CBUT-DT", "Network.ca@CBLTDT", "CBLTDT.ca@SD"),
            ("Network Kids", "Network.us@Kids", "Kids.us@SD"),
            ("CBLT-DT", "CBLTDT.ca@HD", "CBLTDT.ca@SD"),
            ("Network CBLT-DT +4", "Network.ca@CBLTDT", "CBLTDT.ca@SD")
        ] {
            XCTAssertTrue(LiveTVGuideMatcher().match(
                channels: [channel(id: "one", name: title, guideID: id)],
                guideChannels: [station: ["Regional station"]]
            ).isEmpty, title)
        }
    }

    func testBroadcastStationLookupDoesNotCrossCountriesOrAffiliates() {
        let channels = [channel(id: "one", name: "Network", guideID: "Network.ca@CBLTDT")]
        for guideID in ["CBLTDT.us@SD", "CBUTDT.ca@SD", "Network.ca@SD", "CBLTDT2.ca@SD"] {
            XCTAssertTrue(LiveTVGuideMatcher().match(
                channels: channels, guideChannels: [guideID: ["Network"]]
            ).isEmpty, guideID)
        }
    }

    func testBroadcastStationLookupRejectsUnknownFeedQualifiersAndTimeShifts() {
        let guide = ["CBLTDT.ca@SD": ["Toronto"]]
        for suffix in ["West", "French", "FR", "CA", "US", "Backup", "+1"] {
            XCTAssertTrue(LiveTVGuideMatcher().match(channels: [
                channel(id: "one", name: "Toronto", guideID: "CBLTDT.ca@\(suffix)")
            ], guideChannels: guide).isEmpty, suffix)
        }
        for name in ["Network +1", "Network West", "Network Pacific"] {
            XCTAssertTrue(LiveTVGuideMatcher().match(channels: [
                channel(id: "one", name: name, guideID: "Network.ca@CBLTDT")
            ], guideChannels: guide).isEmpty, name)
        }
    }

    func testBroadcastStationLookupRejectsAmbiguousGuideAndPlaylistIdentities() {
        let channel = channel(id: "one", name: "Toronto", guideID: "Network.ca@CBLTDT")
        XCTAssertTrue(LiveTVGuideMatcher().match(channels: [channel], guideChannels: [
            "CBLTDT.ca@SD": ["Toronto SD"], "CBLTDT.ca@HD": ["Toronto HD"]
        ]).isEmpty)
        let conflicting = self.channel(id: "two", name: "Vancouver", guideID: "Network.ca@CBLTDT")
        XCTAssertTrue(LiveTVGuideMatcher().match(channels: [channel, conflicting], guideChannels: [
            "CBLTDT.ca@SD": ["Toronto"]
        ]).isEmpty)
        XCTAssertTrue(LiveTVGuideMatcher().match(channels: [
            self.channel(id: "conflicting-id", name: "Network", guideID: "CBLTDT.ca@CBUTDT")
        ], guideChannels: ["CBUTDT.ca@SD": ["Network"]]).isEmpty)
    }

    func testBroadcastStationLookupPreservesProviderAndAccountBoundaries() {
        let channels = [channel(id: "one", name: "Network", guideID: "Network.ca@CBLTDT")]
        let guide = ["CBLTDT.ca@SD": ["Toronto"]]
        XCTAssertTrue(LiveTVGuideMatcher(provider: .plex).match(channels: channels, guideChannels: guide).isEmpty)
        XCTAssertTrue(LiveTVGuideMatcher().match(channels: channels, guideChannels: guide, trustsGuideIDs: true).isEmpty)
        let pluto = channel(id: "pluto", name: "Network", guideID: "Network.ca@CBLTDT",
                            streamURL: "https://pluto.tv/channel/0123456789abcdef01234567/live.m3u8")
        XCTAssertTrue(LiveTVGuideMatcher().match(channels: [pluto], guideChannels: guide).isEmpty)
    }

    func testBroadcastStationLookupDoesNotReplaceExactIDsOrUserMappings() {
        let channels = [channel(id: "one", name: "Toronto", guideID: "Network.ca@CBLTDT")]
        let guide = ["Network.ca@CBLTDT": ["Toronto"], "CBLTDT.ca@SD": ["Toronto SD"], "chosen": ["Chosen"]]
        XCTAssertEqual(LiveTVGuideMatcher().matching(channels: channels, guideChannels: guide)
            .assignments["one"]?.method, .exactID)
        let override = LiveTVGuideMatcher().matching(channels: channels, guideChannels: guide, overrides: ["one": "chosen"])
        XCTAssertEqual(override.assignments["one"], LiveTVGuideMatch(guideChannelID: "chosen", method: .userConfirmed))
    }

    func testNameMemoDoesNotWipeDuringMaximumLineupAndStaysBounded() {
        let memo = LiveTVGuideMatcher.NormalizedNames()
        var computed = 0
        func make(_ input: String) -> String { computed += 1; return input.lowercased() }
        for i in 0..<100_000 { _ = memo.value(for: "Channel \(i)", make: make) }
        for i in 0..<100_000 { _ = memo.value(for: "Channel \(i)", make: make) }
        XCTAssertEqual(computed, 100_000)
        for i in 100_000..<200_001 { _ = memo.value(for: "Channel \(i)", make: make) }
        _ = memo.value(for: "Channel 0", make: make)
        XCTAssertEqual(computed, 200_001, "The full memo never discards earlier entries")
        _ = memo.value(for: "Channel 200000", make: make)
        XCTAssertEqual(computed, 200_002, "New entries are not retained beyond the bound")
    }

    func testBundledStationIdentityUsesExactIDUniqueNamesAndRejectsAmbiguity() {
        func station(_ id: String, _ name: String, _ alt: [String] = [], feeds: [String] = [],
                     callSigns: [String] = []) -> IPTVOrgStationDirectory.Station {
            .init(id: id, country: "US", name: name, altNames: alt, feeds: feeds, callSigns: callSigns, guides: [:])
        }
        let directory = IPTVOrgStationDirectory(stations: [
            station("ExampleNews.us", "Example News", ["XN News"], feeds: ["East", "West"]),
            station("Other.us", "Shared Name"), station("Third.us", "Shared Name"),
            station("ExampleNews.ca", "Example News")
        ])
        let exact = channel(id: "exact", name: "renamed", guideID: "ExampleNews.us@West")
        XCTAssertEqual(directory.stationID(for: exact)?.rawValue, "ExampleNews.us@West")
        XCTAssertEqual(directory.stationID(for: channel(id: "east", name: "Example News East", guideID: "ExampleNews.us@East"))?.rawValue,
                       "ExampleNews.us@East")
        let named = channel(id: "named", name: "US: XN News HD", guideID: "unrelated", groups: ["US| Test"])
        XCTAssertEqual(directory.stationID(for: named)?.channelID, "ExampleNews.us")
        XCTAssertNil(directory.stationID(for: channel(id: "ambiguous", name: "Shared Name", guideID: "", groups: ["US| Test"])))
        XCTAssertNil(directory.stationID(for: channel(id: "wrong-country", name: "Example News", guideID: "", groups: ["GB| Test"])))
        XCTAssertNil(directory.stationID(for: channel(id: "bad-feed", name: "renamed", guideID: "ExampleNews.us@+1")))
        let conflict = IPTVOrgStationDirectory(stations: [
            station("First.us", "First", callSigns: ["KABC"]), station("Second.us", "Second", callSigns: ["KABC"])
        ])
        XCTAssertNil(conflict.stationID(for: channel(id: "call-sign-conflict", name: "US: (KABC)", guideID: "",
                                                      groups: ["US| Test"])))
    }

    func testIPTVOrgGuideMappingAndMethodLabel() {
        let mapping = IPTVOrgStationDirectory.GuideMapping(feed: "*", provider: .plex, guideID: "plex-id")
        let station = IPTVOrgStationDirectory.Station(
            id: "ExampleNews.us", country: "US", name: "Example News", altNames: [], feeds: [],
            callSigns: [], guides: ["plex": [mapping]]
        )
        let directory = IPTVOrgStationDirectory(stations: [station])
        let row = channel(id: "row", name: "Example News", guideID: "ExampleNews.us")
        let matched = LiveTVGuideMatcher(provider: .plex, stationDirectory: directory).matching(
            channels: [row], guideChannels: ["plex-id": ["Guide label differs"]], trustsGuideIDs: true
        )
        XCTAssertEqual(matched.assignments["row"]?.guideChannelID, "plex-id")
        XCTAssertEqual(matched.assignments["row"]?.method.sourceLabel, "iptv-org")
        XCTAssertNil(IPTVOrgStationID("ESPN2.HD.us2"))
    }

    /// The snapshot reads a station by its iptv-org alternative name only after every existing rule, never binds a
    /// West row to the base station, and never takes a row whose own guide id the id safeguards refused.
    func testBundledIdentityFillsOnlyRowsTheMatcherLeftAndKeepsItsSafeguards() {
        func station(_ id: String, _ name: String, _ alt: [String] = [], feeds: [String] = []) -> IPTVOrgStationDirectory.Station {
            .init(id: id, country: "CA", name: name, altNames: alt, feeds: feeds, callSigns: [], guides: [:])
        }
        let directory = IPTVOrgStationDirectory(stations: [
            station("Crave2.ca", "Crave 2", ["TMN 2"]), station("Showcase.ca", "Showcase", feeds: ["East"]),
            station("SportsnetOne.ca", "Sportsnet One")
        ])
        let guide: [String: [String]] = ["Crave2.ca": ["Crave 2"], "Showcase.ca": ["Showcase"], "SportsnetOne.ca": ["Sportsnet One"]]
        let rows = [
            channel(id: "alt", name: "CA: TMN 2", guideID: "", groups: ["CA| MOVIES"]),
            channel(id: "west", name: "CA: SHOWCASE WEST", guideID: "", groups: ["CA| GENERAL"]),
            channel(id: "refused", name: "CA: SPORTSNET 360", guideID: "SportsnetOne.ca", groups: ["CA| SPORTS"])
        ]
        let matched = LiveTVGuideMatcher(stationDirectory: directory).matching(
            channels: rows, guideChannels: guide, trustsGuideIDs: true
        ).assignments
        XCTAssertEqual(matched["alt"]?.guideChannelID, "Crave2.ca")
        XCTAssertEqual(matched["alt"]?.method, .iptvOrg)
        XCTAssertNil(matched["west"], "a West feed never reads the base station")
        XCTAssertNotEqual(matched["refused"]?.method, .iptvOrg, "a refused own id stays refused")
    }

    func testStemOnlyGuideIDMatchesUniqueGenericNonArtFeedInTrustedMatching() {
        let guide: [String: [String]] = [
            "QuasarTV.us@SD": ["Quasar TV"],
            "Nebula.us@Art": ["Nebula"],
            "Orion.us@West": ["Orion West"],
            "Lyra.us@SD": ["Lyra"]
        ]
        let rows = [
            channel(id: "quasar", name: "US: Broadcast Feed A", guideID: "quasartv.us"),
            channel(id: "nebula", name: "US: Broadcast Feed B", guideID: "Nebula.us"),
            channel(id: "orion", name: "US: Broadcast Feed C", guideID: "Orion.us"),
            channel(id: "sibling", name: "US: Lyra 2 HD", guideID: "Lyra.us")
        ]
        let matched = LiveTVGuideMatcher().matching(channels: rows, guideChannels: guide, trustsGuideIDs: true).assignments
        XCTAssertEqual(matched["quasar"]?.guideChannelID, "QuasarTV.us@SD")
        XCTAssertEqual(matched["quasar"]?.method, .idCase)
        XCTAssertNil(matched["nebula"], "@Art feeds never serve programme listings")
        XCTAssertNil(matched["orion"], "time-shifted @West feed never matches a non-shifted row")
        XCTAssertNil(matched["sibling"], "sibling safeguard still blocks mismatched number")
    }

    func testUKYorkshireLincolnshirePhraseRewritesHandleAmpersandAndSpace() {
        let index = LiveTVGuideStationIndex(guideChannels: [
            "AcmeOne.uk@YorkshireLincolnshire": ["Acme One Yorkshire & Lincolnshire"]
        ])
        XCTAssertEqual(index.resolve(name: "UK: ACME ONE YK LI", country: "GB"), "AcmeOne.uk@YorkshireLincolnshire")
        XCTAssertEqual(index.resolve(name: "UK: ACME ONE Yk&Li", country: "GB"), "AcmeOne.uk@YorkshireLincolnshire")
    }

    func testHasPrefixConflictBinarySearchHandlesExactPrefixAndNeighbors() {
        let keys = ["alpha", "bravo", "sparktv", "sparktvlightandlove", "zebra"]
        XCTAssertTrue(LiveTVGuideMatcher.hasPrefixConflict(title: "sparktv", in: keys))
        XCTAssertFalse(LiveTVGuideMatcher.hasPrefixConflict(title: "sparktvlightandlove", in: keys))
        XCTAssertFalse(LiveTVGuideMatcher.hasPrefixConflict(title: "alpha", in: keys))
        XCTAssertFalse(LiveTVGuideMatcher.hasPrefixConflict(title: "brav", in: ["alpha", "charlie"]))
        XCTAssertTrue(LiveTVGuideMatcher.hasPrefixConflict(title: "brav", in: ["alpha", "bravo"]))
        XCTAssertFalse(LiveTVGuideMatcher.hasPrefixConflict(title: "spark", in: []))
        XCTAssertFalse(LiveTVGuideMatcher.hasPrefixConflict(title: "zebra", in: keys))
    }

    func testChannelIconsParallelChunkingMatchesPrefixConflictsAndGlobalFallback() throws {
        let sparkUK = try XCTUnwrap(URL(string: "https://fixture.test/spark-uk.png"))
        let sparkUSLight = try XCTUnwrap(URL(string: "https://fixture.test/spark-us-light.png"))
        let uniqueGB = try XCTUnwrap(URL(string: "https://fixture.test/aurora-uk.png"))
        let names: [String: [String]] = [
            "SparkTV.uk": ["Spark TV"],
            "SparkTVLight.us": ["Spark TV Light & Love"],
            "AuroraCinema.uk": ["Aurora Cinema"]
        ]
        let icons: [String: URL] = [
            "SparkTV.uk": sparkUK,
            "SparkTVLight.us": sparkUSLight,
            "AuroraCinema.uk": uniqueGB
        ]
        // >4,096 rows exercises the parallel Pass 1 & Pass 2 path deterministically.
        var channels: [LiveTVChannel] = (0..<4_200).map { i in
            LiveTVChannel(
                id: "ch-\(i)", number: i + 1, name: "US: Unmatched Filler \(i)", category: "US",
                symbol: "tv.fill", accent: 0, source: .iptv, tagline: "",
                streamURL: URL(string: "https://example.com/\(i).m3u8"), country: "US", groups: ["US| General"]
            )
        }
        channels.append(LiveTVChannel(
            id: "us-spark", number: 5000, name: "US: Spark TV", category: "US",
            symbol: "tv.fill", accent: 0, source: .iptv, tagline: "",
            streamURL: URL(string: "https://example.com/us-spark.m3u8"), country: "US", groups: ["US| General"]
        ))
        channels.append(LiveTVChannel(
            id: "us-aurora", number: 5001, name: "US: Aurora Cinema", category: "US",
            symbol: "tv.fill", accent: 0, source: .iptv, tagline: "",
            streamURL: URL(string: "https://example.com/us-aurora.m3u8"), country: "US", groups: ["US| General"]
        ))
        channels.append(LiveTVChannel(
            id: "gb-spark", number: 5002, name: "UK: Spark TV", category: "UK",
            symbol: "tv.fill", accent: 0, source: .iptv, tagline: "",
            streamURL: URL(string: "https://example.com/gb-spark.m3u8"), country: "GB", groups: ["UK| General"]
        ))
        let result = try LiveTVGuideMatcher().channelIcons(
            channels: channels, names: names, icons: icons, trustsGuideIDs: true
        )
        XCTAssertEqual(result["gb-spark"], sparkUK)
        XCTAssertNil(result["us-spark"], "US prefix conflict (Spark TV Light & Love) blocks UK Spark TV fallback")
        XCTAssertEqual(result["us-aurora"], uniqueGB, "Unambiguous non-conflicting global title matches")
    }

    private func channel(
        id: String,
        name: String,
        guideID: String,
        streamURL: String? = nil,
        groups: [String] = []
    ) -> LiveTVChannel {
        LiveTVChannel(
            id: id,
            number: 1,
            name: name,
            category: "Test",
            symbol: "tv.fill",
            accent: 0,
            source: .iptv,
            tagline: "Test",
            streamURL: URL(string: streamURL ?? "https://example.com/\(id).m3u8"),
            guideID: guideID,
            groups: groups
        )
    }
}
#endif
