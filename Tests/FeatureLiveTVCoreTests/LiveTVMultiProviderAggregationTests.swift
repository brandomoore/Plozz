import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// Multi-provider aggregation tests exercising the real production Live TV catalog, lineup,
/// Smart Guides tagging, and authorization boundaries with 2 and 3 concurrent providers.
@MainActor
final class LiveTVMultiProviderAggregationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testTwoAndThreeProvidersAggregateIntoSingleProviderAgnosticCatalog() async throws {
        let northtvURL = URL(string: "https://northtv.example.test/playlist.m3u")!
        let northtvGuideURL = URL(string: "https://northtv.example.test/epg.xml")!
        let northtvSource = LiveTVPlaylistSource(
            id: "northtv-m3u",
            name: "NorthTV M3U",
            playlistURL: northtvURL,
            guideURLs: [northtvGuideURL]
        )
        let westtvSource = LiveTVServerSource(id: "westtv-srv", name: "WestTV", accountID: "acct-westtv")
        let plexSource = LiveTVServerSource(id: "plex-dvr", name: "Plex Live TV", accountID: "acct-plex")

        let northtvM3U = """
        #EXTM3U
        #EXTINF:-1 tvg-id="TSN1.ca" group-title="CA| Sports",CA EN: TSN 1 HD
        https://northtv.example.test/live/tsn1.m3u8
        #EXTINF:-1 tvg-id="CBCNews.ca" group-title="CA| News",CA EN: CBC News Network HD
        https://northtv.example.test/live/cbcnews.m3u8
        """
        let northtvXML = makeXMLTV(
            channels: [("TSN1.ca", "TSN 1"), ("CBCNews.ca", "CBC News Network")],
            programmes: [
                ("TSN1.ca", "SportsCentre", now.addingTimeInterval(-600), now.addingTimeInterval(3_000)),
                ("CBCNews.ca", "The National", now.addingTimeInterval(-600), now.addingTimeInterval(3_000))
            ]
        )
        let loader = MultiProviderTestLoader(
            playlists: [northtvURL: northtvM3U],
            guides: [northtvGuideURL: northtvXML]
        )
        let westtvProvider = MultiProviderTestServer(
            channels: [
                ServerLiveTVChannel(
                    id: "1001", name: "CA EN: TSN 1 4K", number: "101",
                    groups: ["CA| SPORTS 4K"], guideID: "TSN1.ca", guideName: "TSN 1", guideCountry: "CA"
                ),
                ServerLiveTVChannel(
                    id: "1002", name: "US: ESPN 4K 60FPS", number: "102",
                    groups: ["US| SPORTS"], guideID: "ESPN.us", guideName: "ESPN", guideCountry: "US"
                )
            ],
            programs: [
                ServerLiveTVProgramme(
                    id: "west-espn-1", channelID: "1002", title: "NBA Countdown",
                    startDate: now.addingTimeInterval(-600), endDate: now.addingTimeInterval(3_000)
                )
            ]
        )
        let plexProvider = MultiProviderTestServer(
            channels: [
                ServerLiveTVChannel(
                    id: "plex-5.1", name: "CA: Global Toronto", number: "5",
                    groups: ["CA| Local"], guideID: "CIII.ca", guideName: "Global Toronto", guideCountry: "CA"
                )
            ],
            programs: [
                ServerLiveTVProgramme(
                    id: "plex-global-1", channelID: "plex-5.1", title: "Global News Hour",
                    startDate: now.addingTimeInterval(-600), endDate: now.addingTimeInterval(3_000)
                )
            ]
        )

        let contexts: [String: LiveTVAuthorizedServerProvider] = [
            "acct-westtv": LiveTVAuthorizedServerProvider(
                accountID: "acct-westtv", authorizationID: "auth-xq", kind: .iptv, provider: westtvProvider
            ),
            "acct-plex": LiveTVAuthorizedServerProvider(
                accountID: "acct-plex", authorizationID: "auth-plex", kind: .plex, provider: plexProvider
            )
        ]

        // Start with 2 providers (NorthTV M3U + WestTV)
        let twoProviderConfig = LiveTVSourcesConfiguration(
            playlists: [northtvSource],
            servers: [westtvSource]
        )
        let imports = LiveTVImportModel(
            configuration: twoProviderConfig,
            loader: loader,
            serverProviderResolver: { contexts[$0] }
        )
        let model = LiveTVModel(now: now, channels: [])
        await imports.reload(into: model)

        XCTAssertEqual(imports.catalogPhase, .loaded)
        XCTAssertEqual(model.channels.count, 4)
        XCTAssertEqual(Set(model.channels.compactMap(\.configuredSourceID)), ["northtv-m3u", "westtv-srv"])

        // Add a 3rd provider (Plex Live TV) into the same provider-agnostic guide
        let threeProviderConfig = LiveTVSourcesConfiguration(
            playlists: [northtvSource],
            servers: [westtvSource, plexSource]
        )
        try imports.applyConfiguration(threeProviderConfig, into: model)
        await imports.reload(into: model)

        XCTAssertEqual(model.channels.count, 5)
        XCTAssertEqual(
            Set(model.channels.compactMap(\.configuredSourceID)),
            ["northtv-m3u", "westtv-srv", "plex-dvr"]
        )
        XCTAssertEqual(Set(model.channels.map(\.source)), [.iptv, .plex])
        // Every channel across all 3 providers appears in the unified guide rows.
        XCTAssertEqual(model.visibleChannels.count, 5)
    }

    func testIdenticalNativeChannelIDsAcrossProvidersDoNotCollide() async throws {
        let firstURL = URL(string: "https://northtv.example.test/list.m3u")!
        let secondURL = URL(string: "https://other.example.test/list.m3u")!
        let m3u = """
        #EXTM3U
        #EXTINF:-1 tvg-id="shared-id" group-title="US| News",US: CNN HD
        https://stream.example.test/live/1.m3u8
        """
        let loader = MultiProviderTestLoader(playlists: [firstURL: m3u, secondURL: m3u])
        let firstServer = MultiProviderTestServer(channels: [
            ServerLiveTVChannel(id: "42", name: "US: CNN FHD", groups: ["US| NEWS"])
        ])
        let secondServer = MultiProviderTestServer(channels: [
            ServerLiveTVChannel(id: "42", name: "US: CNN 4K", groups: ["US| NEWS"])
        ])
        let contexts: [String: LiveTVAuthorizedServerProvider] = [
            "acct-a": .init(accountID: "acct-a", authorizationID: "a", kind: .iptv, provider: firstServer),
            "acct-b": .init(accountID: "acct-b", authorizationID: "b", kind: .iptv, provider: secondServer)
        ]

        let imports = LiveTVImportModel(
            configuration: LiveTVSourcesConfiguration(
                playlists: [
                    .init(id: "pl-1", name: "Playlist One", playlistURL: firstURL),
                    .init(id: "pl-2", name: "Playlist Two", playlistURL: secondURL)
                ],
                servers: [
                    .init(id: "srv-1", name: "Server One", accountID: "acct-a"),
                    .init(id: "srv-2", name: "Server Two", accountID: "acct-b")
                ]
            ),
            loader: loader,
            serverProviderResolver: { contexts[$0] }
        )
        let model = LiveTVModel(now: now, channels: [])
        await imports.reload(into: model)

        XCTAssertEqual(model.channels.count, 4)
        XCTAssertEqual(Set(model.channels.map(\.id)).count, 4, "Each source must namespace its channel IDs independently.")
    }

    func testLineupFilterMergesInventoriesAcrossMultipleProviders() async throws {
        let northtvURL = URL(string: "https://northtv.example.test/list.m3u")!
        let northtvM3U = """
        #EXTM3U
        #EXTINF:-1 group-title="CA| Sports",CA EN: TSN 1 HD
        https://northtv.example.test/1.m3u8
        #EXTINF:-1 group-title="DE| Germany",DE: Das Erste HD
        https://northtv.example.test/2.m3u8
        #EXTINF:-1 group-title="CA| Sports",#### CANADA SPORTS ####
        https://northtv.example.test/placeholder.m3u8
        """
        let westtvProvider = MultiProviderTestServer(channels: [
            ServerLiveTVChannel(id: "1", name: "US: ESPN 4K", groups: ["US| SPORTS"]),
            ServerLiveTVChannel(id: "2", name: "UK: BBC One HD", groups: ["UK| ENTERTAINMENT"]),
            ServerLiveTVChannel(id: "3", name: "FR: TF1 HD", groups: ["FR| FRANCE"])
        ])
        let context = LiveTVAuthorizedServerProvider(
            accountID: "acct-xq", authorizationID: "auth-xq", kind: .iptv, provider: westtvProvider
        )
        let lineupState = LiveTVLineupState.canadaUSAndUK()
        let imports = LiveTVImportModel(
            configuration: LiveTVSourcesConfiguration(
                playlists: [.init(id: "northtv", name: "NorthTV", playlistURL: northtvURL)],
                servers: [.init(id: "westtv", name: "WestTV", accountID: "acct-xq")]
            ),
            loader: MultiProviderTestLoader(playlists: [northtvURL: northtvM3U]),
            serverProviderResolver: { $0 == "acct-xq" ? context : nil }
        )
        imports.lineupState = lineupState
        let model = LiveTVModel(now: now, channels: [])
        await imports.reload(into: model)

        // Standard lineup keeps CA, US, GB and filters out DE, FR, and placeholders across both providers.
        XCTAssertEqual(model.channels.count, 3)
        XCTAssertEqual(lineupState.inventory.codeCounts["CA"], 1)
        XCTAssertEqual(lineupState.inventory.codeCounts["US"], 1)
        XCTAssertEqual(lineupState.inventory.codeCounts["GB"], 1)
        XCTAssertEqual(lineupState.inventory.codeCounts["DE"], 1)
        XCTAssertEqual(lineupState.inventory.codeCounts["FR"], 1)
        XCTAssertEqual(lineupState.inventory.total, 5, "Placeholders are dropped before counting; both providers merge into one inventory.")
    }

    func testSmartGuidesTagChannelsAcrossProvidersAgnostically() {
        let northtvTSN = LiveTVChannel(
            id: "northtv-tsn1", number: 1, name: "CA EN: TSN 1 HD", category: "CA| Sports",
            symbol: "tv", accent: 0, source: .iptv, tagline: "",
            configuredSourceID: "northtv", groups: ["CA| Sports"]
        )
        let westtvESPN = LiveTVChannel(
            id: "west-espn", number: 2, name: "US: ESPN 4K 60FPS", category: "US| SPORTS 4K",
            symbol: "tv", accent: 1, source: .iptv, tagline: "",
            configuredSourceID: "westtv", groups: ["US| SPORTS 4K"]
        )
        let plexNews = LiveTVChannel(
            id: "plex-cbc", number: 3, name: "CA: CBC News Network", category: "CA| News",
            symbol: "tv", accent: 2, source: .plex, tagline: "",
            configuredSourceID: "plex", groups: ["CA| News"]
        )

        let model = LiveTVModel(now: now, channels: [northtvTSN, westtvESPN, plexNews])
        let tagIndex = LiveTVChannelTagIndex.build(channels: model.channels)
        let sportsID = LiveTVFilterTagCatalog.tagID("Sports")
        let canadaID = LiveTVFilterTagCatalog.tagID("Canada")
        let ultraHDID = LiveTVFilterTagCatalog.tagID("4K")

        let sportsPositions = tagIndex.positions(matching: [sportsID], channels: model.channels, live: .init())
        XCTAssertEqual(
            Set(sportsPositions.map { model.channels[$0].id }),
            ["northtv-tsn1", "west-espn"],
            "Smart Guides must surface Sports channels across NorthTV and WestTV in one view."
        )
        let canadaPositions = tagIndex.positions(matching: [canadaID], channels: model.channels, live: .init())
        XCTAssertEqual(
            Set(canadaPositions.map { model.channels[$0].id }),
            ["northtv-tsn1", "plex-cbc"],
            "Smart Guides must surface Canadian channels across IPTV and Plex together."
        )
        let uhdPositions = tagIndex.positions(matching: [ultraHDID], channels: model.channels, live: .init())
        XCTAssertEqual(uhdPositions.map { model.channels[$0].id }, ["west-espn"])
    }

    func testDisablingOrRevokingOneProviderPreservesOtherProvidersAndFavorites() async throws {
        let northtvURL = URL(string: "https://northtv.example.test/list.m3u")!
        let northtvM3U = """
        #EXTM3U
        #EXTINF:-1 group-title="CA| Sports",CA EN: TSN 1 HD
        https://northtv.example.test/1.m3u8
        """
        let westtvProvider = MultiProviderTestServer(channels: [
            ServerLiveTVChannel(id: "1", name: "US: ESPN 4K", groups: ["US| SPORTS"])
        ])
        var westtvAuthorized = true
        let westtvContext = LiveTVAuthorizedServerProvider(
            accountID: "acct-xq", authorizationID: "auth-xq", kind: .iptv, provider: westtvProvider
        )

        let imports = LiveTVImportModel(
            configuration: LiveTVSourcesConfiguration(
                playlists: [.init(id: "northtv", name: "NorthTV", playlistURL: northtvURL)],
                servers: [.init(id: "westtv", name: "WestTV", accountID: "acct-xq")]
            ),
            loader: MultiProviderTestLoader(playlists: [northtvURL: northtvM3U]),
            serverProviderResolver: { id in
                guard id == "acct-xq", westtvAuthorized else { return nil }
                return westtvContext
            }
        )
        let model = LiveTVModel(now: now, channels: [])
        await imports.reload(into: model)
        XCTAssertEqual(model.channels.count, 2)

        let northtvChannelID = try XCTUnwrap(model.channels.first { $0.configuredSourceID == "northtv" }?.id)
        model.toggleFavorite(northtvChannelID)
        XCTAssertTrue(model.favoriteIDs.contains(northtvChannelID))

        // Revoke WestTV authorization; NorthTV channel and its favorite must survive untouched.
        westtvAuthorized = false
        try imports.setServerProviderResolver({ _ in nil }, into: model)

        XCTAssertEqual(model.channels.map(\.id), [northtvChannelID])
        XCTAssertTrue(model.favoriteIDs.contains(northtvChannelID))
        XCTAssertEqual(imports.serverSources.first?.failure, .accountUnavailable)
    }

    func testOneProviderFailureIsolatesOtherProviders() async throws {
        let northtvURL = URL(string: "https://northtv.example.test/list.m3u")!
        let westtvProvider = MultiProviderTestServer(channels: [
            ServerLiveTVChannel(id: "1", name: "CA EN: TSN 1 4K", groups: ["CA| SPORTS"])
        ])
        let westtvContext = LiveTVAuthorizedServerProvider(
            accountID: "acct-xq", authorizationID: "auth-xq", kind: .iptv, provider: westtvProvider
        )

        // NorthTV fails to download; WestTV still succeeds and populates the guide.
        let imports = LiveTVImportModel(
            configuration: LiveTVSourcesConfiguration(
                playlists: [.init(id: "northtv", name: "NorthTV", playlistURL: northtvURL)],
                servers: [.init(id: "westtv", name: "WestTV", accountID: "acct-xq")]
            ),
            loader: MultiProviderTestLoader(playlists: [:]),
            serverProviderResolver: { $0 == "acct-xq" ? westtvContext : nil }
        )
        let model = LiveTVModel(now: now, channels: [])
        await imports.reload(into: model)

        XCTAssertEqual(imports.playlistSources.first?.phase, .failed)
        XCTAssertEqual(imports.serverSources.first?.phase, .loaded)
        XCTAssertEqual(model.channels.count, 1)
        XCTAssertEqual(model.channels.first?.configuredSourceID, "westtv")
    }

    func testBaselineWithoutDeduplicationKeepsDuplicateRowsAndDoesNotShareEPG() async throws {
        // Documents the pre-deduplication baseline: NorthTV M3U (with EPG) and WestTV (4K, no EPG)
        // both carry TSN 1, producing two separate rows where the 4K row has no listings.
        let northtvURL = URL(string: "https://northtv.example.test/list.m3u")!
        let northtvGuideURL = URL(string: "https://northtv.example.test/epg.xml")!
        let northtvM3U = """
        #EXTM3U
        #EXTINF:-1 tvg-id="TSN1.ca" group-title="CA| Sports",CA EN: TSN 1 HD
        https://northtv.example.test/tsn1.m3u8
        """
        let northtvXML = makeXMLTV(
            channels: [("TSN1.ca", "TSN 1")],
            programmes: [("TSN1.ca", "Hockey Night", now.addingTimeInterval(-600), now.addingTimeInterval(3_000))]
        )
        let westtvProvider = MultiProviderTestServer(
            availability: .init(status: .available, channelCount: 1, supportsGuide: false),
            channels: [
                ServerLiveTVChannel(
                    id: "west-1", name: "CA EN: TSN 1 4K", groups: ["CA| SPORTS"],
                    guideID: "TSN1.ca", guideName: "TSN 1", guideCountry: "CA"
                )
            ],
            programs: []
        )
        let context = LiveTVAuthorizedServerProvider(
            accountID: "acct-xq", authorizationID: "auth-xq", kind: .iptv, provider: westtvProvider
        )
        let imports = LiveTVImportModel(
            configuration: LiveTVSourcesConfiguration(
                playlists: [.init(id: "northtv", name: "NorthTV", playlistURL: northtvURL, guideURLs: [northtvGuideURL])],
                servers: [.init(id: "westtv", name: "WestTV", accountID: "acct-xq")]
            ),
            loader: MultiProviderTestLoader(playlists: [northtvURL: northtvM3U], guides: [northtvGuideURL: northtvXML]),
            serverProviderResolver: { $0 == "acct-xq" ? context : nil }
        )
        let model = LiveTVModel(now: now, channels: [])
        await imports.reload(into: model)

        XCTAssertEqual(model.channels.count, 2, "Baseline keeps both rows until multi-provider deduplication is wired into the catalog.")
        let northtvRow = try XCTUnwrap(model.channels.first { $0.configuredSourceID == "northtv" })
        let westtvRow = try XCTUnwrap(model.channels.first { $0.configuredSourceID == "westtv" })
        XCTAssertEqual(model.programs(for: northtvRow.id, from: now, hours: 3).map(\.title), ["Hockey Night"])
        XCTAssertTrue(
            model.programs(for: westtvRow.id, from: now, hours: 3).isEmpty,
            "With deduplication off, each provider row keeps only its own EPG."
        )

        // Turning deduplication ON collapses both into one logical row with WestTV 4K primary
        // and NorthTV's EPG schedule shared onto the merged row!
        model.deduplicateChannels = true
        XCTAssertEqual(model.channels.count, 1)
        let mergedRow = try XCTUnwrap(model.channels.first)
        XCTAssertEqual(mergedRow.configuredSourceID, "westtv", "4K stream must win primary playback.")
        XCTAssertEqual(model.backingChannels(for: mergedRow.id).count, 2)
        XCTAssertEqual(
            model.programs(for: mergedRow.id, from: now, hours: 3).map(\.title),
            ["Hockey Night"],
            "Merged 4K row must automatically display the matched peer provider's EPG listings."
        )

        // Toggling deduplication back OFF cleanly restores both individual rows.
        model.deduplicateChannels = false
        XCTAssertEqual(model.channels.count, 2)
    }

    private func largeLineup(_ station: String) -> [LiveTVChannel] {
        (1...400).flatMap { index in
            ["a", "b"].map { source in
                LiveTVChannel(
                    id: "\(source)-\(index)", number: index, name: source == "a" ? "US: \(station) \(index) HD" : "US| \(station) \(index)",
                    category: "US| General", symbol: "tv", accent: 0, source: .iptv, tagline: "",
                    configuredSourceID: source, groups: ["US| General"]
                )
            }
        }
    }

    func testLargeLineupIsMatchedInTheBackgroundAndKeepsItsGroupsMeanwhile() async throws {
        let lineup = largeLineup("BACKGROUND")
        XCTAssertGreaterThan(lineup.count, LiveTVModel.synchronousDeduplicationLimit)
        let model = LiveTVModel(now: now, channels: lineup)
        model.deduplicateChannels = true
        XCTAssertEqual(model.channels.count, 800, "Nothing is matched on the main actor.")
        await model.waitForDeduplication()
        XCTAssertEqual(model.channels.count, 400)

        // Renaming a row shows the new name at once and leaves it in its group.
        let renamed = try XCTUnwrap(model.channels.first)
        XCTAssertTrue(model.renameChannel(renamed.id, to: "My Own Name"))
        XCTAssertEqual(model.channels.count, 400)
        XCTAssertEqual(model.channel(id: renamed.id)?.name, "My Own Name")
        await model.waitForDeduplication()
        XCTAssertEqual(model.channels.count, 400)

        // A lineup that shrinks drops the removed rows from their groups immediately.
        try model.replaceChannels(lineup.filter { $0.configuredSourceID == "b" })
        XCTAssertEqual(Set(model.channels.compactMap(\.configuredSourceID)), ["b"])
        await model.waitForDeduplication()
        XCTAssertEqual(model.channels.count, 400)
    }

    /// Focus on a channel that is combined into another one goes to that one, so each old ID must lead to a listed row.
    func testACombinedChannelLeadsToTheRowItIsListedAs() async throws {
        let lineup = largeLineup("FOCUS")
        let model = LiveTVModel(now: now, channels: lineup)
        model.deduplicateChannels = true
        XCTAssertEqual(model.guideRow(for: "a-7")?.channelID, "a-7")
        XCTAssertEqual(model.guideRow(for: "b-7")?.channelID, "b-7")
        await model.waitForDeduplication()

        let listed = model.listedChannelID(for: "a-7")
        XCTAssertEqual(model.listedChannelID(for: "b-7"), listed)
        XCTAssertTrue(model.visibleChannels.contains { $0.id == listed })
        XCTAssertEqual(model.guideRow(for: "a-7")?.channelID, listed)
        XCTAssertEqual(model.guideRow(for: "b-7")?.channelID, listed)
        XCTAssertEqual(model.listedChannelID(for: "missing"), "missing")
        XCTAssertEqual(model.listingChannelIDs(for: listed).first, listed)
        XCTAssertEqual(Set(model.listingChannelIDs(for: listed)), ["a-7", "b-7"])
        XCTAssertEqual(model.listingChannelIDs(for: "missing"), ["missing"])
        XCTAssertNil(model.guideRow(for: "missing"))

        model.deduplicateChannels = false
        XCTAssertEqual(model.guideRow(for: "b-7")?.channelID, "b-7")
    }

    func testChangeDuringBackgroundMatchingIsMatchedAgain() async throws {
        let lineup = largeLineup("CHANGED")
        let model = LiveTVModel(now: now, channels: lineup)
        model.deduplicateChannels = true
        try model.replaceChannels(Array(lineup.prefix(600)))
        await model.waitForDeduplication()
        XCTAssertEqual(model.channels.count, 300)

        model.providerPriority = ["b", "a"]
        model.deduplicateChannels = false
        await model.waitForDeduplication()
        XCTAssertEqual(model.channels.count, 600, "A result that arrives after the setting is turned off is ignored.")
    }

    func testPreparedLargeLineupPublishesBeforeItIsMatched() async throws {
        let model = LiveTVModel(now: now, channels: [])
        model.deduplicateChannels = true
        let lineup = Array(largeLineup("PREPARED").reversed())
        await model.prepareCatalog(channels: lineup)
        try model.replaceChannels(lineup)
        XCTAssertEqual(model.preparedInstallCount, 1)
        XCTAssertEqual(model.channels.count, 800, "Publishing does not wait for matching.")
        await model.waitForDeduplication()
        XCTAssertEqual(model.channels.count, 400)

        // A reopened guide has a new model; the same lineup is already matched.
        let reopened = LiveTVModel(now: now, channels: [])
        reopened.deduplicateChannels = true
        await reopened.prepareCatalog(channels: lineup)
        try reopened.replaceChannels(lineup)
        XCTAssertEqual(reopened.channels.count, 400)
    }

    func testReopenedGuidePublishesTheFinishedMatchWithoutPreparation() async throws {
        let lineup = largeLineup("REOPENED")
        let model = LiveTVModel(now: now, channels: lineup)
        model.deduplicateChannels = true
        await model.waitForDeduplication()
        let passes = await LiveTVModel.deduplicationPassCount

        let reopened = LiveTVModel(now: now, channels: [])
        reopened.deduplicateChannels = true
        try reopened.replaceChannels(lineup)
        XCTAssertEqual(reopened.channels.count, 400)
        await reopened.waitForDeduplication()
        let passesAfter = await LiveTVModel.deduplicationPassCount
        XCTAssertEqual(passesAfter, passes)
    }

    func testGuideClosedBeforeItsMatchStartsIsNotMatched() async throws {
        let passes = await LiveTVModel.deduplicationPassCount
        let open = LiveTVModel(now: now, channels: largeLineup("STILL OPEN"))
        weak var closedModel: LiveTVModel?
        open.deduplicateChannels = true
        do {
            let closed = LiveTVModel(now: now, channels: largeLineup("CLOSED"))
            closed.deduplicateChannels = true
            closedModel = closed
        }
        XCTAssertNil(closedModel, "A waiting match must not keep a closed guide alive.")
        await open.waitForDeduplication()
        XCTAssertEqual(open.channels.count, 400)
        // A later match waits its turn behind anything the closed guide left.
        let next = LiveTVModel(now: now, channels: largeLineup("NEXT"))
        next.deduplicateChannels = true
        await next.waitForDeduplication()
        let passesAfter = await LiveTVModel.deduplicationPassCount
        XCTAssertEqual(passesAfter, passes + 2)
    }

    func testGuideClosedWhilePreparingItsLineupKeepsNothingFromThePreparation() async throws {
        let lineup = largeLineup("ABANDONED")
        let model = LiveTVModel(now: now, channels: [])
        model.deduplicateChannels = true
        let preparation = Task { await model.prepareCatalog(channels: lineup) }
        preparation.cancel()
        await preparation.value
        try model.replaceChannels(lineup)
        XCTAssertEqual(model.preparedInstallCount, 0)
        XCTAssertEqual(model.channels.count, 800)
        await model.waitForDeduplication()
        XCTAssertEqual(model.channels.count, 400)
    }

    func testSavedRowsAreNotMatchedUntilTheLineupIsComplete() async throws {
        let rows = Array(largeLineup("SAVED").prefix(100))
        let model = LiveTVModel(now: now, channels: [])
        model.deduplicateChannels = true
        try model.replaceCatalog(channels: rows, programs: [], isCompleteLineup: false)
        XCTAssertEqual(model.channels.count, 100)
        try model.replaceCatalog(channels: rows, programs: [])
        XCTAssertEqual(model.channels.count, 50, "The same rows are matched once they are the complete lineup.")
    }

    func testModelDeduplicationPreservesFavoritesAcrossCollapsedBackingChannels() async throws {
        let northtvRow = LiveTVChannel(
            id: "north-tsn1", number: 1, name: "CA EN: TSN 1 HD", category: "CA| Sports",
            symbol: "tv", accent: 0, source: .iptv, tagline: "",
            guideID: "TSN1.ca", configuredSourceID: "northtv", groups: ["CA| Sports"]
        )
        let westtvRow = LiveTVChannel(
            id: "west-tsn1", number: 2, name: "CA EN: TSN 1 4K", category: "CA| 4K",
            symbol: "tv", accent: 1, source: .iptv, tagline: "",
            guideID: "TSN1.ca", configuredSourceID: "westtv", groups: ["CA| 4K"]
        )
        let model = LiveTVModel(now: now, channels: [northtvRow, westtvRow])
        // User favorited the NorthTV HD channel before turning deduplication ON.
        model.toggleFavorite("north-tsn1")
        XCTAssertTrue(model.favoriteIDs.contains("north-tsn1"))

        model.deduplicateChannels = true
        XCTAssertEqual(model.channels.count, 1)
        let primaryID = try XCTUnwrap(model.channels.first?.id)
        XCTAssertEqual(primaryID, "west-tsn1")
        XCTAssertTrue(
            model.favoriteIDs.contains(primaryID),
            "Favoriting any backing source must mark the merged logical channel as a favorite."
        )
        XCTAssertTrue(
            model.unavailableFavorites.isEmpty,
            "A favorited channel collapsed into a higher-quality duplicate must not appear as unavailable."
        )

        // Unfavoriting the merged row clears the favorite across all backing IDs.
        model.toggleFavorite(primaryID)
        XCTAssertFalse(model.favoriteIDs.contains(primaryID))
        XCTAssertFalse(model.favoriteIDs.contains("north-tsn1"))
    }

    func testPlaybackCoordinatorFailsOverToAlternateProviderWhenPrimaryFails() async throws {
        let failingProvider = MultiProviderTestServer(
            channels: [
                ServerLiveTVChannel(
                    id: "west-1", name: "CA EN: TSN 1 4K", groups: ["CA| SPORTS"],
                    guideID: "TSN1.ca", guideName: "TSN 1", guideCountry: "CA"
                )
            ],
            openError: .noCompatibleStream
        )
        let workingLease = try MultiProviderTestLease(url: URL(string: "https://northtv.example.test/live/tsn1.m3u8")!)
        let workingProvider = MultiProviderTestServer(
            channels: [
                ServerLiveTVChannel(
                    id: "north-1", name: "CA EN: TSN 1 HD", groups: ["CA| Sports"],
                    guideID: "TSN1.ca", guideName: "TSN 1", guideCountry: "CA"
                )
            ],
            lease: workingLease
        )

        let contexts: [String: LiveTVAuthorizedServerProvider] = [
            "acct-xq": .init(accountID: "acct-xq", authorizationID: "auth-xq", kind: .iptv, provider: failingProvider),
            "acct-ph": .init(accountID: "acct-ph", authorizationID: "auth-ph", kind: .iptv, provider: workingProvider)
        ]
        let config = LiveTVSourcesConfiguration(servers: [
            .init(id: "westtv", name: "WestTV", accountID: "acct-xq"),
            .init(id: "northtv", name: "NorthTV", accountID: "acct-ph")
        ])
        let imports = LiveTVImportModel(
            configuration: config,
            serverProviderResolver: { contexts[$0] }
        )
        let model = LiveTVModel(now: now, channels: [])
        model.deduplicateChannels = true
        await imports.reload(into: model)

        XCTAssertEqual(model.channels.count, 1)
        let merged = try XCTUnwrap(model.channels.first)
        XCTAssertEqual(merged.configuredSourceID, "westtv")
        let backing = model.backingChannels(for: merged.id)
        XCTAssertEqual(backing.count, 2)
        let northtvBacking = try XCTUnwrap(backing.first { $0.configuredSourceID == "northtv" })

        let preview = LiveTVPreviewController(model: model, followsFocus: false)
        let preparation = LiveTVPlaybackPreparation(serverProviderResolver: { contexts[$0] })
        let coordinator = LiveTVPlaybackCoordinator(
            model: model,
            preview: preview,
            preparation: preparation,
            reference: { imports.serverChannelReferences[$0] },
            isAuthorized: { channel, ref in
                LiveTVPlaybackCatalogAuthorization.allows(
                    channel, reference: ref, model: model, imports: imports, configuration: config
                )
            }
        )

        let succeeded = await coordinator.watch(merged.id).value
        XCTAssertTrue(succeeded, "Coordinator must seamlessly fail over to the healthy NorthTV alternate when WestTV fails.")
        XCTAssertEqual(coordinator.activeBackingChannelID, northtvBacking.id)
        XCTAssertEqual(preparation.current?.channel.id, northtvBacking.id)
        XCTAssertEqual(model.playingChannelID, merged.id)
        XCTAssertNil(coordinator.watchFailure)

        // Explicit source selection can also request a specific backing channel directly.
        coordinator.stop()
        let explicitSucceeded = await coordinator.watch(merged.id, preferredBackingChannelID: northtvBacking.id).value
        XCTAssertTrue(explicitSucceeded)
        XCTAssertEqual(coordinator.activeBackingChannelID, northtvBacking.id)
        coordinator.stop()
    }

    func testCombinedChannelTakesTheLowestNumberAndItsLabel() throws {
        func row(_ id: String, _ source: String, _ name: String, _ number: Int, label: String? = nil) -> LiveTVChannel {
            LiveTVChannel(
                id: id, number: number, name: name, category: "CA| SPORTS", symbol: "tv", accent: 0, source: .iptv,
                tagline: "", streamURL: URL(string: "https://\(source).example.test/\(id).m3u8"),
                playlistSourceID: source, providerNumber: label)
        }
        let model = LiveTVModel(now: now, channels: [])
        model.deduplicateChannels = true
        model.providerPriority = ["westtv", "northtv"]
        try model.replaceChannels([
            row("other", "northtv", "CA EN: TSN 2 HD", 9),
            row("west", "westtv", "CA EN: TSN 1 HD", 13_805, label: "138.5"),
            row("north", "northtv", "CA EN: TSN 1 HD", 5, label: "5.1"),
        ])
        let merged = try XCTUnwrap(model.visibleChannels.first)
        XCTAssertEqual(merged.id, "west", "The preferred source still plays, whichever number is shown")
        XCTAssertEqual(merged.number, 5)
        XCTAssertEqual(merged.displayNumber, "5.1")
        XCTAssertEqual(model.visibleChannels.map(\.id), ["west", "other"])

        // Equal numbers: the preferred source's label.
        try model.replaceChannels([
            row("north", "northtv", "CA EN: TSN 1 HD", 5, label: "5.1"),
            row("west", "westtv", "CA EN: TSN 1 HD", 5, label: "5.2"),
        ])
        XCTAssertEqual(model.visibleChannels.map(\.displayNumber), ["5.2"])

        model.deduplicateChannels = false
        XCTAssertEqual(Set(model.visibleChannels.map(\.displayNumber)), ["5.1", "5.2"])
    }

    func testCombinedChannelKeepsItsReplayAndNeverReplaysFromAnotherSource() async throws {
        let replay = try XCTUnwrap(LiveTVReplayAvailability(retentionDays: 3))
        func row(_ id: String, _ source: String, replay: LiveTVReplayAvailability?) -> LiveTVChannel {
            LiveTVChannel(
                id: id, number: 1, name: "CA EN: TSN 1 HD", category: "CA| SPORTS", symbol: "tv", accent: 0, source: .iptv,
                tagline: "", streamURL: URL(string: "https://\(source).example.test/live.m3u8"), guideID: "TSN1.ca",
                playlistSourceID: source, replayAvailability: replay, providerNumber: "1.2")
        }
        let model = LiveTVModel(now: now, channels: [])
        model.deduplicateChannels = true
        model.providerPriority = ["westtv", "northtv"]
        try model.replaceChannels([row("west", "westtv", replay: replay), row("north", "northtv", replay: nil)])
        let merged = try XCTUnwrap(model.channels.first)
        XCTAssertEqual(model.channels.count, 1)
        XCTAssertEqual(model.backingChannels(for: merged.id).count, 2)
        XCTAssertEqual(merged.id, "west")
        XCTAssertEqual(merged.replayAvailability, replay)
        XCTAssertEqual(merged.providerNumber, "1.2")

        // The recording's own source refuses it. The other source could play live, but not this programme.
        var asked: [String] = []
        let preparation = LiveTVPlaybackPreparation(
            serverProviderResolver: { _ in nil },
            playlistReplayResolver: { channel, _, _ in
                asked.append(channel.id)
                throw LiveTVPlaybackPreparationError.channelUnavailable
            })
        let coordinator = LiveTVPlaybackCoordinator(
            model: model, preview: LiveTVPreviewController(model: model, followsFocus: false), preparation: preparation,
            reference: { _ in nil }, isAuthorized: { _, _ in true })
        let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 7_200).rounded(.down))
        let program = LiveTVProgram(
            id: "p", channelID: merged.id, title: "Match", subtitle: "", start: start, end: start.addingTimeInterval(3_600))
        XCTAssertTrue(merged.canReplay(program, at: Date()))
        let played = await coordinator.watch(merged.id, archiveProgram: program).value
        XCTAssertFalse(played)
        XCTAssertEqual(asked, [merged.id])
        XCTAssertNil(preparation.current)
        XCTAssertEqual(coordinator.watchFailure?.error, .channelUnavailable)
        coordinator.stop()
    }

    // MARK: - Helpers

    private func makeXMLTV(
        channels: [(id: String, name: String)],
        programmes: [(channelID: String, title: String, start: Date, end: Date)]
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss Z"
        var lines = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<tv>"]
        for channel in channels {
            lines.append("  <channel id=\"\(channel.id)\"><display-name>\(channel.name)</display-name></channel>")
        }
        for programme in programmes {
            let start = formatter.string(from: programme.start)
            let end = formatter.string(from: programme.end)
            lines.append("  <programme start=\"\(start)\" stop=\"\(end)\" channel=\"\(programme.channelID)\"><title>\(programme.title)</title></programme>")
        }
        lines.append("</tv>")
        return lines.joined(separator: "\n")
    }
}

private actor MultiProviderTestLoader: LiveTVSourceLoading {
    private let playlists: [URL: String]
    private let guides: [URL: String]

    init(playlists: [URL: String] = [:], guides: [URL: String] = [:]) {
        self.playlists = playlists
        self.guides = guides
    }

    func loadPlaylist(from url: URL) async throws -> LiveTVPlaylistImport {
        guard let body = playlists[url] else { throw LiveTVSourceImportError.downloadFailed }
        return try LiveTVPlaylistParser(baseURL: url).parse(body)
    }

    func loadGuide(
        from url: URL, channels: [LiveTVChannel], now: Date
    ) async throws -> LiveTVGuideImport {
        guard let body = guides[url] else { throw LiveTVSourceImportError.downloadFailed }
        return try LiveTVXMLTVParser(provider: LiveTVGuideSource.provider(for: url))
            .parseXML(data: Data(body.utf8), channels: channels, now: now)
    }
}

private struct MultiProviderTestLease: LiveTVStreamLease {
    let playbackSource: PlaybackSource

    init(url: URL) throws {
        self.playbackSource = .publicURL(try SecretFreeURLSource(url: url))
    }

    func report(_ update: LiveTVPlaybackUpdate) async {}
    func close() async {}
}

private struct MultiProviderTestServer: ServerLiveTVProviding {
    let availability: ServerLiveTVAvailability
    let channels: [ServerLiveTVChannel]
    let programs: [ServerLiveTVProgramme]
    let openError: ServerLiveTVError?
    let lease: (any LiveTVStreamLease)?

    init(
        availability: ServerLiveTVAvailability? = nil,
        channels: [ServerLiveTVChannel],
        programs: [ServerLiveTVProgramme] = [],
        openError: ServerLiveTVError? = nil,
        lease: (any LiveTVStreamLease)? = nil
    ) {
        self.availability = availability ?? ServerLiveTVAvailability(
            status: channels.isEmpty ? .noChannels : .available,
            channelCount: channels.count,
            supportsGuide: !programs.isEmpty
        )
        self.channels = channels
        self.programs = programs
        self.openError = openError
        self.lease = lease
    }

    func liveTVAvailability() async throws -> ServerLiveTVAvailability { availability }
    func liveTVChannels() async throws -> [ServerLiveTVChannel] { channels }
    func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] {
        let wanted = Set(channelIDs)
        return programs.filter { wanted.contains($0.channelID) && $0.startDate < to && $0.endDate > from }
    }

    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease {
        if let openError { throw openError }
        if let lease { return lease }
        throw ServerLiveTVError.unsupportedPlaybackMode
    }
}
