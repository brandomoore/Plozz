import CoreModels
@testable import FeatureLiveTVCore
import XCTest

final class LiveTVChannelCardContentTests: XCTestCase {
    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private let locale = Locale(identifier: "en_US")
    private let now = Date(timeIntervalSince1970: 1_765_720_800) // 14 Dec 2025, 14:00 UTC

    private func channel(
        _ name: String, number: Int = 101, tags: [IPTVChannelTag] = [], eventSlot: LiveTVEventSlot? = nil, loopTitle: String? = nil
    ) -> LiveTVChannel {
        LiveTVChannel(
            id: name, number: number, name: name, category: "", symbol: "tv", accent: 0, source: .iptv, tagline: "",
            tags: tags, eventSlot: eventSlot, loopTitle: loopTitle)
    }

    private func content(_ channel: LiveTVChannel, measured: LiveChannelResolutionLabel? = nil) -> LiveTVChannelCardContent {
        LiveTVChannelCardContent(channel: channel, measured: measured, now: now, calendar: utc, locale: locale)
    }

    func testAnOrdinaryChannelNamesItselfWithItsQualityAndCountryAndNothingElse() {
        let card = content(channel("E!", tags: [.country("CA"), .hd, .language("EN")]))
        XCTAssertEqual(card.title, "E!")
        XCTAssertNil(card.subtitle, "No guide: nothing is said about what's on")
        XCTAssertEqual(card.badges, ["HD", "CA"], "Quality then country; the language isn't a card badge")
        XCTAssertEqual(card.number, 101)
    }

    func testAMeasuredResolutionReplacesTheNamesClaim() {
        let card = content(channel("TSN 1", tags: [.fhd, .country("CA")]), measured: LiveChannelResolutionLabel(height: 720))
        XCTAssertEqual(card.badges, [LiveChannelResolutionLabel(height: 720).text, "CA"])
    }

    func testAnEventNamesTheEventItsServiceAndItsStart() {
        let start = now.addingTimeInterval(5 * 3_600) // 19:00 the same day
        let slot = LiveTVEventSlot(state: .active(title: "Maple Leafs vs Canadiens", start: start))
        let card = content(channel("Maple Leafs vs Canadiens @ 7:00 PM :NHL 01", tags: [.fhd], eventSlot: slot))
        XCTAssertEqual(card.title, "Maple Leafs vs Canadiens")
        // The time format separates "PM" with a narrow no-break space.
        XCTAssertEqual(card.subtitle?.replacingOccurrences(of: "\u{202F}", with: " "), "NHL 01 · 7:00 PM")
        XCTAssertEqual(card.badges, ["FHD"])
    }

    func testAnIdleEventSlotIsJustItsChannel() {
        let card = content(channel("NHL 01", eventSlot: LiveTVEventSlot(state: .idle)))
        XCTAssertEqual(card.title, "NHL 01")
        XCTAssertNil(card.subtitle)
    }

    func testA247ChannelNamesItsShowAndSaysSo() {
        let card = content(channel("24/7: Seinfeld", tags: [.hd, .country("US")], loopTitle: "Seinfeld"))
        XCTAssertEqual(card.title, "Seinfeld")
        XCTAssertNil(card.subtitle)
        XCTAssertEqual(card.badges, ["24/7", "HD", "US"])
    }
}
