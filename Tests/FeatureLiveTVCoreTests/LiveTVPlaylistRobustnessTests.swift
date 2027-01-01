import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// Lists that differ from the ones the reader grew up on. Each case once hid, renamed or misfiled a real channel.
final class LiveTVPlaylistRobustnessTests: XCTestCase {
    private func row(_ name: String, group: String? = nil, id: String? = nil, guideName: String? = nil, country: String? = nil) -> LiveTVChannel {
        LiveTVChannel(
            id: "\(group ?? "")/\(name)", number: 1, name: name, category: group ?? "Other", symbol: "tv", accent: 0, source: .iptv, tagline: "",
            guideID: id, guideName: guideName, country: country, groups: group.map { [$0] })
    }

    private func read(_ rows: [LiveTVChannel]) -> [String] {
        var classifier = LiveTVLineupClassifier()
        return LiveTVCountryConvention.normalizing(rows).map { row in
            switch classifier.placement(of: row) {
            case .country(let code): code
            case .region(let id): id
            case .group: "-"
            case .adult: "adult"
            }
        }
    }

    private func isHidden(_ name: String, group: String, now: Date = Date(), timeZone: TimeZone = .current) -> Bool {
        LiveTVPlaceholder.isPlaceholder(name: name, groups: [group], eventGroups: [group], now: now, timeZone: timeZone)
    }

    // MARK: Countries

    func testACodeMeansWhatTheListSaysItMeans() {
        XCTAssertEqual(read([row("PR: Isla TV", id: "IslaTV.pr"), row("SR: Kust TV"), row("BH: Gulf One")]), ["PR", "SR", "BH"])
        XCTAssertEqual(
            read([row("MC: Riviera Info", id: "RivieraInfo.mc"), row("CR: Canal Tico", id: "CanalTico.cr"), row("AF: Kabul One", id: "KabulOne.af")]),
            ["MC", "CR", "AF"])
        XCTAssertEqual(read([row("SR: Kanal 1", group: "SR| SERBIA"), row("SR: Kanal 2", group: "4K| SPORT")]), ["RS", "RS"])
        XCTAssertEqual(read([row("BH: Kanal 1", group: "BH| BOSNIA")]), ["BA"])
        // One row whose guide id repeats the code is Argentine; three make it the list's habit.
        XCTAssertEqual(read([row("AR: Canal Sur", id: "CanalSur.ar"), row("AR: Layali")]), ["AR", "region.arabic"])
        let argentine = (0..<3).map { row("AR: Canal \($0)", id: "Canal\($0).ar") } + [row("AR: Canal Norte"), row("Gol", group: "AR| DEPORTES")]
        XCTAssertEqual(read(argentine), ["AR", "AR", "AR", "AR", "AR"])
        let arabic = (0..<6).map { row("AR: Qanat \($0)", id: "Qanat\($0).qa") } + [row("AR: Layali", group: "AR| GENERAL")]
        XCTAssertEqual(read(arabic).last, "region.arabic")
    }

    func testCountriesInOtherLanguages() {
        let groups = [
            ("Deutschland", "DE"), ("ESPAÑA | Deportes", "ES"), ("Polska", "PL"), ("Österreich HD", "AT"), ("Россия", "RU"), ("Ελλάδα", "GR"),
            ("Royaume-Uni", "GB"), ("Estados Unidos", "US"), ("مصر", "EG"), ("السعودية", "SA"), ("日本", "JP")
        ]
        for (group, code) in groups { XCTAssertEqual(read([row("Channel One", group: group)]), [code], group) }
        XCTAssertEqual(read([row("Channel One", group: "US-Sports")]), ["US"], "a hyphen still separates a code from its label")
        XCTAssertEqual(read([row("Channel One", group: "de| Nachrichten")]), ["DE"])
        XCTAssertEqual(read([row("Channel One", group: "Sport", country: "Deutschland")]), ["DE"])
    }

    func testTheProvidersOwnCountryIsNotOverruled() {
        let rows = (0..<8).map { row("[US] WestTV \($0)", group: "USA", country: "US") } + [row("[ES] WestTV Noticias", group: "USA", country: "US")]
        XCTAssertEqual(Set(read(rows)), ["US"])
        XCTAssertEqual(read([row("WestTV", group: "Canada", country: "United States"), row("NorthTV", group: "Canada", country: "USA")]), ["US", "US"])
        for value in ["--", "INT", "ZZ"] { XCTAssertEqual(read([row("NorthTV", group: "United Kingdom", country: value)]), ["GB"], value) }
    }

    func testEndingsThatAreNotCountries() {
        for ending in ["FM", "AM"] {
            let radio = ["Classic", "Capital", "Smooth", "Jazz", "Heart", "Magic", "Kiss", "Harbour"].map { row("\($0) \(ending)", group: "Radio") }
            XCTAssertEqual(LiveTVCountryConvention.normalizing(radio), radio)
        }
        let words = (0..<8).map { row("Channel \($0) ID") }
        XCTAssertEqual(LiveTVCountryConvention.normalizing(words), words)
        let cities = ["Atlanta", "Savannah", "Macon", "Augusta", "Columbus", "Athens", "Albany", "Valdosta"]
        let locals = cities.map { row("Local \($0) GA", id: $0 == "Valdosta" ? nil : "\($0).us") }
        XCTAssertEqual(LiveTVCountryConvention.normalizing(locals), locals)
        let unmarked = cities.map { row("Local \($0) GA") }
        XCTAssertEqual(LiveTVCountryConvention.normalizing(unmarked), unmarked)
    }

    func testAGroupOfSeveralCountriesPicksNone() {
        XCTAssertEqual(read([row("Home", group: "ASIA| INDIA & PAKISTAN")]), ["region.asia"])
        XCTAssertEqual(read([row("Home", group: "USA & Canada", id: "Home.ca"), row("Away", group: "USA & Canada")]), ["CA", "-"])
    }

    func testAForeignEditionStaysInTheLineupOfItsGroup() {
        let rows = (0..<12).map { row("Sports \($0) HD UK", group: "Live: United Kingdom") } + [row("Harbour Sports 1 HD IE", group: "Live: United Kingdom")]
        let result = LiveTVLineupFilter.apply(LiveTVLineup(placeIDs: ["GB"]), to: LiveTVCountryConvention.normalizing(rows))
        XCTAssertEqual(result.kept.count, 13)
        XCTAssertEqual(result.kept.last?.country, "IE")
    }

    func testAStateInBracketsStaysInAnAmericanName() {
        let rows = ["CA", "GA"].map { row("Community News (\($0))", country: "US") }
        var parser = LiveTVChannelLabelParser(channels: rows)
        XCTAssertEqual(rows.map { parser.read($0).name }, rows.map(\.name))
    }

    func testAdultGroupsInAnyLanguageAndOrdinaryWords() {
        for group in ["Adult", "For Adults", "XXX", "+18", "18+ VIP", "Adultos", "ADULTES", "Erwachsene", "Для взрослых", "YETİŞKİN"] {
            XCTAssertEqual(read([row("Channel", group: group)]), ["adult"], group)
        }
        for group in ["Adult Swim", "Adult Contemporary", "Young Adult"] { XCTAssertEqual(read([row("Channel", group: group)]), ["-"], group) }
    }

    // MARK: What is a channel

    func testOrdinaryChannelsInEventGroups() {
        for name in ["US: GRIDIRON NETWORK HD", "US: GRIDIRON REDZONE", "HOOPS: ATLANTA HERONS SD", "US: 24/7 CARTOON ATTIC", "SE: NORDSPORT ᴴᴰ ⁵⁰ᶠᵖˢ"] {
            XCTAssertFalse(isHidden(name, group: "US| GRIDIRON PPV"), name)
            XCTAssertFalse(LiveTVEventSlotClassifier.isEventSlot(name: name, groups: ["US| GRIDIRON PPV"]), name)
        }
        for name in [":WestTV+  109", "WestTV Play 3 (D)", "GRIDIRON 02: WEST2", "WestTV | Event 1", "WestTV+ :", "- NO EVENT STREAMING -", "GRIDIRON  |  4K -"] {
            XCTAssertTrue(isHidden(name, group: "US| GRIDIRON PPV"), name)
        }
        for name in ["Harbour Sport 1", "Radio Harbour"] { XCTAssertFalse(isHidden(name, group: "Sports & Events"), name) }
        XCTAssertTrue(isHidden("Harbour 1", group: "Live Events"))
    }

    func testADecoratedChannelIsNotASectionTitle() {
        XCTAssertFalse(row("★ Harbour Sports News ★", group: "Sports").isSectionMarker)
        for (title, group) in [("★ Sports ★", "UK Sports"), ("▬ Norway [NO] ▬", "Live: Norway"), ("★★★ Harbour Sports ★★★", "Sports")] {
            XCTAssertTrue(row(title, group: group).isSectionMarker, title)
        }
    }

    func testCaptionedChannelsAreNotClosed() {
        XCTAssertFalse(LiveTVDiscontinuedChannel.isDiscontinuedChannelName("Community Channel Closed Captions"))
        XCTAssertTrue(LiveTVDiscontinuedChannel.isDiscontinuedChannelName("Channel Closed"))
    }

    func testAGuideNameKeepsASharedID() {
        let versions = ["English", "Français", "Deutsch"].map { row($0, id: "84291", guideName: "Harbour International") }
        XCTAssertEqual(LiveTVCountryConvention.normalizing(versions).map(\.guideID), ["84291", "84291", "84291"])
    }

    func testEventsLastUntilTheirStatedEnd() throws {
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-06-20T14:00:00Z"))
        func isOver(_ name: String) -> Bool { isHidden(name, group: "Live Events", now: now, timeZone: utc) }
        XCTAssertFalse(isOver("Endurance Race | Day 1 start:2026-06-20 09:00:00 stop:2026-06-20 21:00:00"))
        XCTAssertTrue(isOver("Sprint Race | Heat start:2026-06-20 12:30:00 stop:2026-06-20 13:00:00"))
        XCTAssertTrue(isOver("Endurance Race | Day 1 start:2026-06-20 09:00:00"))
        XCTAssertFalse(isOver("Endurance Race | start:2026-06-20 09:00:00 stop:2026-06-20 21:00:00"))
        XCTAssertTrue(isOver("Event 7 | start:2026-06-20 09:00:00 stop:2026-06-20 21:00:00"))
        // A stamp without seconds is the same stamp.
        XCTAssertTrue(isHidden("Cup Final (2026-06-18 19:30)", group: "General", now: now, timeZone: utc))
        let slot = LiveTVEventSlotClassifier.classify(
            name: "Race | Day 1 start:2026-06-20 09:00:00 stop:2026-06-20 21:00:00", groups: ["Live Events"], timeZone: utc, reference: now)
        XCTAssertEqual(slot?.title, "Day 1")
        XCTAssertEqual(slot?.end, now.addingTimeInterval(7 * 3_600))
    }

    /// Stamps in a zone the names give are read in it before anything is dropped.
    func testTonightsGamesSurviveInAnotherTimeZone() throws {
        let zone = try XCTUnwrap(["America/New_York", "Asia/Tokyo"].compactMap(TimeZone.init(identifier:)).first {
            $0.secondsFromGMT() != TimeZone.current.secondsFromGMT()
        })
        guard zone.identifier == "America/New_York", TimeZone.current.secondsFromGMT() > zone.secondsFromGMT() else {
            throw XCTSkip("only a viewer east of the provider would have lost these")
        }
        let start = Date().addingTimeInterval(-3_600)
        let stamp = DateFormatter(), clock = DateFormatter()
        for format in [stamp, clock] { format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = zone }
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"; clock.dateFormat = "h:mm a"
        let rows = (0..<6).map { row("Herons \($0) vs Bears \(clock.string(from: start)) ET (\(stamp.string(from: start)))", group: "Events") }
        XCTAssertEqual(LiveTVLineupFilter.apply(.canadaUSAndUK, to: rows).kept.count, 6)
    }

    // MARK: Files

    func testLiveStreamsInGenreFolders() throws {
        let text = """
            #EXTM3U
            #EXTINF:-1,Cinema One
            https://cdn.example/movie/cinema-one/index.m3u8
            #EXTINF:-1 tvg-type="" type="live",Drama
            https://cdn.example/series/u/p/12.mkv
            #EXTINF:-1,Film
            https://cdn.example/movie/u/p/12.mkv
            #EXTINF:-1,Episode
            https://cdn.example/series/u/p/13
            #EXTINF:-1 group-title=Children's tvg-id=Kids.uk,Kids World
            https://cdn.example/14.m3u8
            #EXTINF:-1 group-title='Films, Series' tvg-name="A, B",Quoted
            https://cdn.example/15.m3u8
            """
        let channels = try LiveTVPlaylistParser().parse(text).channels
        XCTAssertEqual(channels.map(\.name), ["Cinema One", "Drama", "Kids World", "Quoted"])
        XCTAssertEqual(channels.map(\.category).suffix(2), ["Children's", "Films, Series"])
    }

    func testAFilmAfterAFullListDoesNotRejectIt() throws {
        var text = "#EXTM3U\n"
        for index in 0..<LiveTVPlaylistParser.maximumEntries { text += "#EXTINF:-1,C\(index)\nhttp://a.example/live/\(index)\n" }
        let full = text + "#EXTINF:-1 tvg-type=\"movie\",Film\nhttp://a.example/f.mp4\n"
        XCTAssertEqual(try LiveTVPlaylistParser().parse(full).channels.count, LiveTVPlaylistParser.maximumEntries)
        XCTAssertThrowsError(try LiveTVPlaylistParser().parse(text + "#EXTINF:-1,One More\nhttp://a.example/live/x\n"))
    }
}
