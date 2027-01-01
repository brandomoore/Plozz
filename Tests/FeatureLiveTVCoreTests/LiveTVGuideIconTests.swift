#if DEBUG
import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVGuideIconTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_767_225_600)

    // MARK: Parser

    func testChannelIconIsReadByTheSavedAndIndexedReaders() throws {
        let xml = Data("""
        <tv>
          <channel id="a"><display-name>A</display-name><icon src="https://img.example/a.png"/></channel>
          <channel id="b"><display-name>B</display-name></channel>
        </tv>
        """.utf8)
        for guide in [
            try LiveTVXMLTVParser().parseXML(data: xml, channels: [], now: now),
            try LiveTVXMLTVParser().parseIndexed(data: xml, channels: [], now: now, sink: { _ in })
        ] {
            XCTAssertEqual(guide.guideIcons, ["a": try XCTUnwrap(URL(string: "https://img.example/a.png"))])
            XCTAssertEqual(guide.guideChannelCount, 2)
        }
    }

    func testInvalidChannelIconsAreRejectedAndALaterValidIconIsUsed() throws {
        let tooLong = "https://img.example/" + String(repeating: "x", count: 4_080)
        let xml = Data("""
        <tv>
          <channel id="scheme"><icon src="ftp://img.example/a.png"/><icon src="file:///a.png"/></channel>
          <channel id="user"><icon src="https://user:pass@img.example/a.png"/></channel>
          <channel id="password"><icon src="https://:pass@img.example/a.png"/></channel>
          <channel id="long"><icon src="\(tooLong)"/></channel>
          <channel id="empty"><icon src=""/><icon/></channel>
          <channel id="later"><icon src="javascript:alert(1)"/><icon src="http://img.example/later.png"/></channel>
        </tv>
        """.utf8)
        XCTAssertGreaterThan(tooLong.count, 4_096)
        let guide = try LiveTVXMLTVParser().parseXML(data: xml, channels: [], now: now)
        XCTAssertEqual(guide.guideIcons, ["later": try XCTUnwrap(URL(string: "http://img.example/later.png"))])
        XCTAssertEqual(guide.guideChannelCount, 6)
    }

    func testFirstValidIconWinsAcrossMultipleIconsAndRepeatedDeclarations() throws {
        let xml = Data("""
        <tv>
          <channel id="a"><icon src="https://img.example/first.png"/><icon src="https://img.example/second.png"/></channel>
          <channel id="a"><display-name>A again</display-name><icon src="https://img.example/third.png"/></channel>
          <channel id="b"><display-name>B</display-name></channel>
          <channel id="b"><icon src="https://img.example/b.png"/></channel>
        </tv>
        """.utf8)
        let guide = try LiveTVXMLTVParser().parseXML(data: xml, channels: [], now: now)
        XCTAssertEqual(guide.guideIcons["a"]?.absoluteString, "https://img.example/first.png")
        XCTAssertEqual(guide.guideIcons["b"]?.absoluteString, "https://img.example/b.png")
        XCTAssertEqual(guide.guideChannels["a"], ["A again"])
    }

    func testProgrammeIconStillFeedsProgrammeArtworkNotTheChannelIcon() throws {
        let xml = Data("""
        <tv>
          <channel id="g"><display-name>G</display-name><icon src="https://img.example/channel.png"/></channel>
          <programme channel="g" start="20260101000000 +0000" stop="20260101010000 +0000">
            <title>Show</title><icon src="https://img.example/show.png"/>
          </programme>
        </tv>
        """.utf8)
        let guide = try LiveTVXMLTVParser().parseXML(
            data: xml, channels: [channel(id: "app", guideID: "g")], now: now
        )
        XCTAssertEqual(guide.programs.first?.details?.artworkURL?.absoluteString, "https://img.example/show.png")
        XCTAssertEqual(guide.guideIcons["g"]?.absoluteString, "https://img.example/channel.png")
    }

    func testProgrammeOnlyIconsNeverBecomeChannelIcons() throws {
        let xml = Data("""
        <tv><programme channel="g" start="20260101000000 +0000" stop="20260101010000 +0000">
        <title>Show</title><icon src="https://img.example/show.png"/></programme></tv>
        """.utf8)
        let guide = try LiveTVXMLTVParser().parseXML(data: xml, channels: [], now: now)
        XCTAssertTrue(guide.guideIcons.isEmpty)
    }

    func testIconBytesCountTowardTheRetainedTextLimit() throws {
        let address = "https://img.example/" + String(repeating: "i", count: 4_000)
        let count = LiveTVXMLTVParser.maximumRetainedTextBytes / address.utf8.count + 2
        var xml = "<tv>"
        for index in 0..<count { xml += "<channel id=\"c\(index)\"><icon src=\"\(address)\"/></channel>" }
        xml += "</tv>"
        XCTAssertLessThan(count, LiveTVXMLTVParser.maximumGuideChannels)
        XCTAssertThrowsError(try LiveTVXMLTVParser().parseXML(data: Data(xml.utf8), channels: [], now: now)) {
            XCTAssertEqual($0 as? LiveTVSourceImportError, .guideTooLarge)
        }
        // The same channels without icons stay well inside the limit.
        let plain = "<tv>" + (0..<count).map { "<channel id=\"c\($0)\"/>" }.joined() + "</tv>"
        XCTAssertEqual(
            try LiveTVXMLTVParser().parseXML(data: Data(plain.utf8), channels: [], now: now).guideChannelCount, count
        )
    }

    func testAGuideIconKeepsTheChannelsReplayAndProviderNumber() throws {
        let row = LiveTVChannel(
            id: "app", number: 7, name: "Channel", category: "News", symbol: "tv", accent: 0, source: .iptv, tagline: "",
            replayAvailability: try XCTUnwrap(LiveTVReplayAvailability(retentionDays: 3)), providerNumber: "7.1"
        )
        let icon = try XCTUnwrap(URL(string: "https://img.example/g.png"))
        let guide = LiveTVGuideImport(
            programs: [], matchedChannelCount: 1, guideChannelCount: 1, programCount: 0,
            coverageStart: nil, coverageEnd: nil,
            matches: ["app": LiveTVGuideMatch(guideChannelID: "g", method: .exactID)], guideIcons: ["g": icon]
        )
        let result = try XCTUnwrap(LiveTVGuideMatcher.channels([row], withGuideIconsFrom: { _ in guide }).first)
        XCTAssertEqual(result.guideLogoURL, icon)
        XCTAssertEqual(result.replayAvailability, row.replayAvailability)
        XCTAssertEqual(result.providerNumber, "7.1")
    }

    // MARK: Cache

    func testGuideIconsSurviveCacheRoundTripAndReopen() async throws {
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        let guideURL = try XCTUnwrap(URL(string: "https://example.test/icons.xml"))
        let xml = Data("""
        <tv><channel id="g1"><display-name>One</display-name><icon src="https://img.example/one.png"/></channel></tv>
        """.utf8)
        let imported = try await fixture.cache.importGuide(
            data: xml, sourceID: "guide", channels: [channel(id: "app", guideID: "g1")],
            provider: nil, now: now, sourceURL: guideURL
        )
        XCTAssertEqual(imported.guideIcons["g1"]?.absoluteString, "https://img.example/one.png")
        let reopened = fixture.reopen()
        let restored = try await reopened.guide(sourceID: "guide", sourceURL: guideURL)
        XCTAssertEqual(restored?.guideIcons, imported.guideIcons)
        XCTAssertEqual(restored?.matches["app"]?.guideChannelID, "g1")
    }

    func testGuideImportDecodesCachesWrittenBeforeChannelIcons() throws {
        let guide = LiveTVGuideImport(
            programs: [], matchedChannelCount: 1, guideChannelCount: 1, programCount: 0,
            coverageStart: nil, coverageEnd: nil, guideChannels: ["g": ["G"]],
            guideIcons: ["g": try XCTUnwrap(URL(string: "https://img.example/g.png"))]
        )
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(guide)) as? [String: Any]
        )
        XCTAssertNotNil(object.removeValue(forKey: "guideIcons"))
        let old = try JSONDecoder().decode(
            LiveTVGuideImport.self, from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertTrue(old.guideIcons.isEmpty)
        XCTAssertEqual(old.guideChannels, ["g": ["G"]])
        let current = try JSONDecoder().decode(LiveTVGuideImport.self, from: JSONEncoder().encode(guide))
        XCTAssertEqual(current.guideIcons, guide.guideIcons)
    }

    func testChannelDecodesCachesWrittenBeforeGuideLogos() throws {
        let value = channel(id: "app", guideID: "g", guideLogoURL: URL(string: "https://img.example/g.png"))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        XCTAssertNotNil(object.removeValue(forKey: "guideLogoURL"))
        let old = try JSONDecoder().decode(
            LiveTVChannel.self, from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertNil(old.guideLogoURL)
        XCTAssertEqual(old.id, "app")
        let current = try JSONDecoder().decode(LiveTVChannel.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(current.guideLogoURL, value.guideLogoURL)
    }

    // MARK: Matching

    func testMatchedChannelsGainTheirGuideIconWithoutChangingTheMatch() throws {
        let xml = Data("""
        <tv>
          <channel id="g1"><display-name>One</display-name><icon src="https://img.example/one.png"/></channel>
          <channel id="g2"><display-name>Two</display-name></channel>
        </tv>
        """.utf8)
        let channels = [
            channel(id: "one", guideID: "g1", logoURL: URL(string: "https://playlist.example/one.png")),
            channel(id: "two", guideID: "g2"),
            channel(id: "none", guideID: "missing")
        ]
        let guide = try LiveTVXMLTVParser().parseXML(data: xml, channels: channels, now: now)
        XCTAssertEqual(Set(guide.matches.keys), ["one", "two"])
        let result = LiveTVGuideMatcher.channels(channels) { _ in guide }
        XCTAssertEqual(result.map(\.id), ["one", "two", "none"])
        XCTAssertEqual(result[0].guideLogoURL?.absoluteString, "https://img.example/one.png")
        XCTAssertEqual(result[0].logoURL?.absoluteString, "https://playlist.example/one.png")
        XCTAssertNil(result[1].guideLogoURL)
        XCTAssertNil(result[2].guideLogoURL)
        XCTAssertEqual(result[0].playlistSourceID, channels[0].playlistSourceID)
        XCTAssertEqual(LiveTVGuideMatcher.channels(channels) { _ in nil }, channels)
    }

    func testTwoCharacterArtworkKeysMatchUnambiguousBrandsAndRejectAmbiguousCodes() throws {
        let btIcon = try XCTUnwrap(URL(string: "https://img.example/bt.png"))
        let f1Icon = try XCTUnwrap(URL(string: "https://img.example/f1.png"))
        let otherIcon = try XCTUnwrap(URL(string: "https://img.example/other.png"))
        let names: [String: [String]] = [
            "BreakfastTelevision.ca@Art": ["BT", "Breakfast Television"],
            "Formula1.us@Art": ["F1"],
            "CodeCA.ca@Art": ["CA"],
            "CodeHD.ca@Art": ["HD"],
            "DupOne.ca@Art": ["FX"],
            "DupTwo.ca@Art": ["FX"]
        ]
        let icons: [String: URL] = [
            "BreakfastTelevision.ca@Art": btIcon,
            "Formula1.us@Art": f1Icon,
            "CodeCA.ca@Art": otherIcon,
            "CodeHD.ca@Art": otherIcon,
            "DupOne.ca@Art": btIcon,
            "DupTwo.ca@Art": f1Icon
        ]
        let rows: [LiveTVChannel] = [
            LiveTVChannel(id: "bt", number: 1, name: "CA EN: BT HD", category: "CA| VARIETY EN", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "CA", groups: ["CA| VARIETY EN"]),
            LiveTVChannel(id: "f1", number: 2, name: "TV: F1 ᴿᴬᵂ", category: "US| TV", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "US", groups: ["US| TV"]),
            LiveTVChannel(id: "code-ca", number: 3, name: "CA EN: CA", category: "CA| VARIETY EN", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "CA", groups: ["CA| VARIETY EN"]),
            LiveTVChannel(id: "code-hd", number: 4, name: "CA EN: HD", category: "CA| VARIETY EN", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "CA", groups: ["CA| VARIETY EN"]),
            LiveTVChannel(id: "dup-fx", number: 5, name: "CA EN: FX HD", category: "CA| VARIETY EN", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "CA", groups: ["CA| VARIETY EN"])
        ]
        let matched = try LiveTVGuideMatcher().channelIcons(channels: rows, names: names, icons: icons, trustsGuideIDs: false)
        XCTAssertEqual(matched["bt"], btIcon)
        XCTAssertEqual(matched["f1"], f1Icon)
        XCTAssertNil(matched["code-ca"])
        XCTAssertNil(matched["code-hd"])
        XCTAssertNil(matched["dup-fx"])
    }

    func testHQCountryRemappedFeedServesHQArtworkWithoutOverridingDomesticIcon() throws {
        let exportIcon = try XCTUnwrap(URL(string: "https://img.example/export.png"))
        let caIcon = try XCTUnwrap(URL(string: "https://img.example/ca.png"))
        let domesticIcon = try XCTUnwrap(URL(string: "https://img.example/domestic.png"))
        let names: [String: [String]] = [
            "ZorroOne.us@UK": ["Zorro One"],
            "ZorroOne.ca@SD": ["Zorro One"],
            "ZorroTwo.us@UK": ["Zorro Two"],
            "ZorroTwo.us@SD": ["Zorro Two"]
        ]
        let icons: [String: URL] = [
            "ZorroOne.us@UK": exportIcon,
            "ZorroOne.ca@SD": caIcon,
            "ZorroTwo.us@UK": exportIcon,
            "ZorroTwo.us@SD": domesticIcon
        ]
        let rows = [
            LiveTVChannel(id: "one", number: 1, name: "US: Zorro One HD", category: "US| TV", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "US", groups: ["US| TV"]),
            LiveTVChannel(id: "two", number: 2, name: "US: Zorro Two HD", category: "US| TV", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "US", groups: ["US| TV"])
        ]
        let matched = try LiveTVGuideMatcher().channelIcons(channels: rows, names: names, icons: icons, trustsGuideIDs: false)
        XCTAssertEqual(matched["one"], exportIcon, "HQ country resolves even when globalTitles has two URLs")
        XCTAssertEqual(matched["two"], domesticIcon, "domestic icon wins untouched")
    }

    func testStemOnlyGuideIDMatchesUniqueArtFeedForArtworkOnly() throws {
        let artIcon = try XCTUnwrap(URL(string: "https://img.example/art.png"))
        let sdIcon = try XCTUnwrap(URL(string: "https://img.example/sd.png"))
        let names: [String: [String]] = [
            "QuasarTV.us@Art": ["Quasar TV"],
            "Ambiguous.us@Art": ["Ambiguous"],
            "Ambiguous.us@SD": ["Ambiguous"]
        ]
        let icons: [String: URL] = [
            "QuasarTV.us@Art": artIcon,
            "Ambiguous.us@Art": artIcon,
            "Ambiguous.us@SD": sdIcon
        ]
        let rows = [
            LiveTVChannel(id: "quasar", number: 1, name: "US: Different Label", category: "US| TV", symbol: "tv", accent: 0, source: .iptv, tagline: "", guideID: "quasartv.us", country: "US"),
            LiveTVChannel(id: "ambig", number: 2, name: "US: Other Label", category: "US| TV", symbol: "tv", accent: 0, source: .iptv, tagline: "", guideID: "Ambiguous.us", country: "US")
        ]
        XCTAssertNil(LiveTVGuideMatcher().matching(channels: rows, guideChannels: names, trustsGuideIDs: true).assignments["quasar"],
                     "programmes are never inferred from @Art")
        let trustedMatched = try LiveTVGuideMatcher().channelIcons(channels: rows, names: names, icons: icons, trustsGuideIDs: true)
        XCTAssertEqual(trustedMatched["quasar"], artIcon)
        XCTAssertEqual(trustedMatched["ambig"], sdIcon, "non-@Art unique programme match supplies its own icon")
        let untrustedMatched = try LiveTVGuideMatcher().channelIcons(channels: rows, names: names, icons: icons, trustsGuideIDs: false)
        XCTAssertEqual(untrustedMatched["quasar"], artIcon)
        XCTAssertNil(untrustedMatched["ambig"], "two icons sharing one base ID stay ambiguous without a programme match")
    }

    func testCrossCountryExactTitleFallbackRequiresLengthAndUniqueness() throws {
        let oneIcon = try XCTUnwrap(URL(string: "https://img.example/onetv.png"))
        let altIcon = try XCTUnwrap(URL(string: "https://img.example/alt.png"))
        let shortIcon = try XCTUnwrap(URL(string: "https://img.example/short.png"))
        let names: [String: [String]] = [
            "VelvetTV.ca@SD": ["Velvet TV"],
            "CobaltOne.ca@SD": ["Cobalt TV"],
            "CobaltTwo.de@SD": ["Cobalt TV"],
            "Zed.ca@SD": ["Zed"]
        ]
        let icons: [String: URL] = [
            "VelvetTV.ca@SD": oneIcon,
            "CobaltOne.ca@SD": oneIcon,
            "CobaltTwo.de@SD": altIcon,
            "Zed.ca@SD": shortIcon
        ]
        let rows = [
            LiveTVChannel(id: "velvet", number: 1, name: "AT&T: VELVET TV", category: "US| TV", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "US", groups: ["US| TV"]),
            LiveTVChannel(id: "cobalt", number: 2, name: "US: COBALT TV", category: "US| TV", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "US", groups: ["US| TV"]),
            LiveTVChannel(id: "zed", number: 3, name: "US: ZED", category: "US| TV", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "US", groups: ["US| TV"])
        ]
        let matched = try LiveTVGuideMatcher().channelIcons(channels: rows, names: names, icons: icons, trustsGuideIDs: false)
        XCTAssertEqual(matched["velvet"], oneIcon)
        XCTAssertNil(matched["cobalt"], "two different global icons stay ambiguous")
        XCTAssertNil(matched["zed"], "keys shorter than 4 characters never match cross-country")
        XCTAssertNil(LiveTVGuideMatcher().matching(channels: rows, guideChannels: names, trustsGuideIDs: true).assignments["velvet"],
                     "cross-country artwork fallback never affects programme matching")
    }

    func testCrossCountryExactTitleFallbackRejectsShortAndGenericCollapsedBrands() throws {
        let foreignHard = try XCTUnwrap(URL(string: "https://img.example/hard.png"))
        let foreignOne = try XCTUnwrap(URL(string: "https://img.example/one.png"))
        let foreignNow = try XCTUnwrap(URL(string: "https://img.example/now.png"))
        let foreignHarbor = try XCTUnwrap(URL(string: "https://img.example/harbor.png"))
        let names: [String: [String]] = [
            "AdultBox.ca@SD": ["Bold"],
            "OneWell.ca@SD": ["One TV"],
            "NowAsia.hk@SD": ["Now TV"],
            "HarborCinema.ca@SD": ["Harbor Cinema"]
        ]
        let icons: [String: URL] = [
            "AdultBox.ca@SD": foreignHard,
            "OneWell.ca@SD": foreignOne,
            "NowAsia.hk@SD": foreignNow,
            "HarborCinema.ca@SD": foreignHarbor
        ]
        let rows = [
            LiveTVChannel(id: "hard", number: 1, name: "24/7: BOLD", category: "US| 24/7 COMEDY", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "US", groups: ["US| 24/7 COMEDY"]),
            LiveTVChannel(id: "one", number: 2, name: "AT&T: ONE TV", category: "US| TV", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "US", groups: ["US| TV"]),
            LiveTVChannel(id: "now", number: 3, name: "AT&T: NOW TV", category: "US| TV", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "US", groups: ["US| TV"]),
            LiveTVChannel(id: "harbor", number: 4, name: "US: HARBOR CINEMA", category: "US| TV", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "US", groups: ["US| TV"])
        ]
        let matched = try LiveTVGuideMatcher().channelIcons(channels: rows, names: names, icons: icons, trustsGuideIDs: false)
        XCTAssertNil(matched["hard"], "4-char single word must not cross-match a foreign station")
        XCTAssertNil(matched["one"], "generic collapsed brand 'one' must not cross-match")
        XCTAssertNil(matched["now"], "generic collapsed brand 'now' must not cross-match")
        XCTAssertEqual(matched["harbor"], foreignHarbor, "distinct multi-word title still matches cross-country")
    }

    func testCrossCountryExactTitleFallbackRejectsWhenDestinationHasSubBrandPrefix() throws {
        let foreignFlare = try XCTUnwrap(URL(string: "https://img.example/flare-uk.png"))
        let usFlareSub = try XCTUnwrap(URL(string: "https://img.example/flare-us-sub.png"))
        let foreignHarbor = try XCTUnwrap(URL(string: "https://img.example/harbor-ca.png"))
        let names: [String: [String]] = [
            "FlareTV.uk@SD": ["Flare TV"],
            "FlareTVLight.us@SD": ["Flare TV Light & Love"],
            "HarborCinema.ca@SD": ["Harbor Cinema"]
        ]
        let icons: [String: URL] = [
            "FlareTV.uk@SD": foreignFlare,
            "FlareTVLight.us@SD": usFlareSub,
            "HarborCinema.ca@SD": foreignHarbor
        ]
        let rows = [
            LiveTVChannel(id: "flare", number: 1, name: "RK: FLARE TV", category: "US| ROKU", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "US", groups: ["US| ROKU"]),
            LiveTVChannel(id: "harbor", number: 2, name: "US: HARBOR CINEMA", category: "US| TV", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "US", groups: ["US| TV"])
        ]
        let matched = try LiveTVGuideMatcher().channelIcons(channels: rows, names: names, icons: icons, trustsGuideIDs: false)
        XCTAssertNil(matched["flare"], "must not cross-match foreign Flare TV when US already has Flare TV sub-brands")
        XCTAssertEqual(matched["harbor"], foreignHarbor, "unaffected cross-country title still matches")
    }

    func testUKRegionalPlusOneFallbackStripsRegionalDescriptor() throws {
        let plus1Icon = try XCTUnwrap(URL(string: "https://img.example/beacon4-plus1.png"))
        let names: [String: [String]] = [
            "Beacon4.uk@UKPlus1": ["Beacon 4 +1"],
            "Beacon4.uk@SD": ["Beacon 4"]
        ]
        let icons: [String: URL] = [
            "Beacon4.uk@UKPlus1": plus1Icon,
            "Beacon4.uk@SD": try XCTUnwrap(URL(string: "https://img.example/beacon4.png"))
        ]
        let rows = [
            LiveTVChannel(id: "regional-plus1", number: 1, name: "UK: BEACON 4 SOUTH & EAST +1", category: "UK| GENERAL", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "GB", groups: ["UK| GENERAL"]),
            LiveTVChannel(id: "regional-base", number: 2, name: "UK: BEACON 4 SOUTH & EAST", category: "UK| GENERAL", symbol: "tv", accent: 0, source: .iptv, tagline: "", country: "GB", groups: ["UK| GENERAL"])
        ]
        let matched = try LiveTVGuideMatcher().channelIcons(channels: rows, names: names, icons: icons, trustsGuideIDs: false)
        XCTAssertEqual(matched["regional-plus1"], plus1Icon)
        XCTAssertNil(matched["regional-base"], "non-+1 row does not use the +1 fallback")
    }

    // MARK: Choice

    func testWithoutAModelAPlaylistChannelDrawsItsNameNotTheProviderLogoOrAnUnmeasuredIcon() throws {
        let guide = try XCTUnwrap(URL(string: "https://guide.example/a.png"))
        let playlist = try XCTUnwrap(URL(string: "https://playlist.example/a.png"))
        XCTAssertNil(channel(id: "a", guideID: "g", guideLogoURL: guide).displayedLogoURL)
        let both = channel(id: "a", guideID: "g", logoURL: playlist, guideLogoURL: guide)
        XCTAssertNil(both.displayedLogoURL)
        XCTAssertNil(both.playerItem(program: nil).logoURL)
    }

    // MARK: Helpers

    private func channel(
        id: String, guideID: String?, logoURL: URL? = nil, guideLogoURL: URL? = nil
    ) -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: 1, name: id, category: "Test", symbol: "tv.fill", accent: 0,
            source: .iptv, tagline: "Test", logoURL: logoURL,
            streamURL: URL(string: "https://example.com/live.m3u8"), guideID: guideID,
            guideLogoURL: guideLogoURL
        )
    }
}
#endif
