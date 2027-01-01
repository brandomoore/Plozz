import Foundation
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVSearchWindowPhraseTests: XCTestCase {
    func testTimeWordsBecomeTheWindowAndLeaveTheSubject() {
        let cases: [(said: String, name: String, window: LiveTVSearchWindow?)] = [
            ("smurfs", "smurfs", nil),
            ("smurfs now", "smurfs", .now),
            ("Smurfs right now", "smurfs", .now),
            ("show channels playing smurfs now", "smurfs", .now),
            ("what channels have the smurfs on right now", "the smurfs", .now),
            ("list all channels that have smurfs", "smurfs", nil),
            ("hockey in the next 2 hours", "hockey", .hours(2)),
            ("hockey over the next few hours", "hockey", .hours(3)),
            ("hockey for the next couple of hours", "hockey", .hours(2)),
            ("find hockey in the next hour", "hockey", .hours(1)),
            ("hockey next 30 hours", "hockey", .hours(24)),
            ("news tonight", "news", .tonight),
            ("find movies on later tonight", "movies", .tonight),
            ("movies tonight", "movies", .tonight),
            ("cooking later today", "cooking", .today),
            ("pokemon any time", "pokemon", .anyTime),
            ("star trek on next", "star trek", .anyTime),
            ("jays game coming up", "jays game", .anyTime),
            ("\"the smurfs\" tonight", "the smurfs", .tonight),
        ]
        for (said, name, window) in cases {
            let phrase = LiveTVSearchPhrase(said)
            XCTAssertEqual(phrase.name, name, said)
            XCTAssertEqual(phrase.window, window, said)
        }
    }

    func testATimeWordAloneOrAfterOnlyWordingIsNotAWindow() {
        for said in ["now", "Today", "tonight", "next hour", "what's on now", "show me now", "what's playing tonight"] {
            let phrase = LiveTVSearchPhrase(said)
            XCTAssertNil(phrase.window, said)
        }
        XCTAssertEqual(LiveTVSearchPhrase("Today").name, "today", "A programme named Today is still found.")
    }

    func testTheWordsAsSaidStayTheLastReading() {
        // "Smurfs Now" may be a title: the search falls back to it when "smurfs" alone finds nothing.
        XCTAssertEqual(LiveTVSearchPhrase("smurfs now").readings, ["smurfs", "smurfs now"])
    }

    func testWindowIntervals() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto")!
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        let evening = at(11, 19, 10)

        XCTAssertEqual(LiveTVSearchWindow.now.interval(at: evening, calendar: calendar), DateInterval(start: evening, end: at(11, 19, 30)))
        // Three hours from the guide's 7:00 start, not from 7:10.
        XCTAssertEqual(LiveTVSearchWindow.standard.interval(at: evening, calendar: calendar), DateInterval(start: evening, end: at(11, 22, 0)))
        XCTAssertEqual(LiveTVSearchWindow.tonight.interval(at: evening, calendar: calendar), DateInterval(start: evening, end: at(12, 0)))
        XCTAssertEqual(LiveTVSearchWindow.tonight.interval(at: at(11, 14), calendar: calendar), DateInterval(start: at(11, 18), end: at(12, 0)))
        XCTAssertEqual(LiveTVSearchWindow.today.interval(at: evening, calendar: calendar), DateInterval(start: evening, end: at(12, 0)))
        XCTAssertEqual(LiveTVSearchWindow.anyTime.interval(at: evening, calendar: calendar).duration, 28 * 86_400)
    }
}

final class LiveTVSearchGuideTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testChannelsAiringAMatchInTheWindowOnNowFirstThenByStart() {
        let window = DateInterval(start: now, duration: 3 * 3_600)
        let programs = [
            program("late", channel: "c-late", title: "The Smurfs", start: 7_200),
            program("soon", channel: "c-soon", title: "Smurfs", start: 1_800),
            program("now", channel: "c-now", title: "The Smurfs", start: -600),
            program("soon-2", channel: "c-now", title: "The Smurfs", start: 3_000),
            program("outside", channel: "c-out", title: "The Smurfs", start: 4 * 3_600),
            program("ended", channel: "c-ended", title: "The Smurfs", start: -7_200),
            program("detail", channel: "c-detail", title: "Cartoons", start: 0, description: "Featuring the Smurfs"),
            program("other", channel: "c-other", title: "Hockey", start: 0),
        ]
        let guide = LiveTVSearchGuide(programs: programs, query: "smurfs", window: .standard, interval: window, now: now)
        XCTAssertTrue(guide.isComplete)
        XCTAssertEqual(guide.channelIDs, ["c-now", "c-soon", "c-late"])
        XCTAssertEqual(guide.programIDs(on: "c-now"), ["now", "soon-2"])
        XCTAssertEqual(guide.programIDs(on: "c-detail"), [], "A mention in the details never lists a channel.")
    }

    func testChannelsStartingTogetherFollowTheLineup() {
        let window = DateInterval(start: now, duration: 3 * 3_600)
        let programs = ["c", "a", "b"].map { program("p-\($0)", channel: $0, title: "Smurfs", start: -60) }
            + [program("later", channel: "z", title: "Smurfs", start: 600)]
        let guide = LiveTVSearchGuide(programs: programs, query: "smurfs", window: .standard, interval: window, now: now)
        XCTAssertEqual(guide.channelIDs, ["c", "a", "b", "z"])
        let lineup = ["z": 0, "a": 1, "b": 2, "c": 3]
        XCTAssertEqual(guide.ordered(byLineup: { lineup[$0] }), ["a", "b", "c", "z"], "On now first, whatever the lineup.")
    }

    func testNowWindowListsOnlyWhatAirsBeforeTheNextHalfHour() {
        let interval = LiveTVSearchWindow.now.interval(at: now)
        let programs = [
            program("on", channel: "a", title: "Smurfs", start: -300),
            program("starting", channel: "b", title: "Smurfs", start: interval.duration - 60),
            program("next-slot", channel: "c", title: "Smurfs", start: interval.duration + 60),
        ]
        let guide = LiveTVSearchGuide(programs: programs, query: "smurfs now", window: .now, interval: interval, now: now)
        XCTAssertEqual(guide.channelIDs, ["a", "b"])
    }

    func testPendingGuideListsNothingYet() {
        let guide = LiveTVSearchGuide(pending: "smurfs", window: .now, interval: DateInterval(start: now, duration: 60))
        XCTAssertFalse(guide.isComplete)
        XCTAssertTrue(guide.channelIDs.isEmpty)
    }

    @MainActor
    func testTheGuideListsAiringChannelsThenNameMatchesAndRestoresTheLineup() {
        let model = LiveTVModel(channels: [
            channel("a", 1, "Alpha"), channel("b", 2, "Smurf TV"), channel("c", 3, "Cartoons"), channel("d", 4, "Delta"),
        ])
        let ordinary = model.guideRowIDs
        model.query = "smurfs"
        let interval = DateInterval(start: now, duration: 3 * 3_600)
        model.setSearchGuide(LiveTVSearchGuide(
            programs: [program("p1", channel: "c", title: "The Smurfs", start: -60), program("p2", channel: "b", title: "Smurfs", start: 600)],
            query: "smurfs", window: .standard, interval: interval, now: now))
        XCTAssertEqual(model.guideRowIDs, [
            LiveTVGuideRowID(channelID: "c", section: .airing), LiveTVGuideRowID(channelID: "b", section: .airing),
        ], "A channel airing a match is listed once, above any name match.")
        XCTAssertEqual(model.searchGuideProgramIDs(on: "c"), ["p1"])

        model.setScanHiddenChannelIDs(["c"])
        XCTAssertEqual(model.guideRowIDs.map(\.channelID), ["b"], "A hidden channel never shows, even airing a match.")
        model.setScanHiddenChannelIDs([])

        model.query = ""
        model.setSearchGuide(nil)
        XCTAssertEqual(model.guideRowIDs, ordinary)
        XCTAssertTrue(model.searchGuideProgramIDs(on: "c").isEmpty)
    }

    private func channel(_ id: String, _ number: Int, _ name: String) -> LiveTVChannel {
        .init(id: id, number: number, name: name, category: "Kids", symbol: "tv", accent: 0, source: .iptv, tagline: "",
              configuredSourceID: "s")
    }

    private func program(
        _ id: String, channel: String, title: String, start: TimeInterval, description: String? = nil
    ) -> LiveTVProgram {
        .init(
            id: id, channelID: channel, title: title, subtitle: "",
            start: now.addingTimeInterval(start), end: now.addingTimeInterval(start + 1_800),
            details: description.map { LiveTVProgramDetails(description: $0) })
    }
}
