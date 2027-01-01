import XCTest
@testable import FeatureLiveTVCore

final class LiveTVSearchPhraseTests: XCTestCase {
    func testRequestWordingResolvesToTheNameBeingSearched() {
        let cases: [(said: String, name: String)] = [
            ("find channels with pokemon", "pokemon"),
            ("Find channels with Pokémon", "pokemon"),
            ("find channels matching pokemon", "pokemon"),
            ("find channels containing pokemon", "pokemon"),
            ("find channels that contain pokemon", "pokemon"),
            ("find channels that match pokemon", "pokemon"),
            ("find channels called cbc halifax", "cbc halifax"),
            ("find channels named cbc halifax", "cbc halifax"),
            ("find channels with the name cbc halifax", "cbc halifax"),
            ("find channels with pokemon in the name", "pokemon"),
            ("find shows with pokemon in the title", "pokemon"),
            ("find anything matching pokemon", "pokemon"),
            ("search for anything containing pokemon", "pokemon"),
            ("find matching pokemon", "pokemon"),
            ("search containing cbc", "cbc"),
            ("show me everything about cooking", "cooking"),
            ("Search for Pokémon.", "pokemon"),
            ("search pokemon", "pokemon"),
            ("show me pokemon", "pokemon"),
            ("Show me all the Pokémon shows", "pokemon"),
            ("channels about pokemon", "pokemon"),
            ("any channels about food", "food"),
            ("find pokemon channels", "pokemon"),
            ("look for shows featuring pokemon", "pokemon"),
            ("find shows that have pokemon", "pokemon"),
            ("show channels pokemon", "pokemon"),
            ("I want to watch pokemon", "pokemon"),
            ("I’m looking for pokemon", "pokemon"),
            ("find movies with tom hanks", "tom hanks"),
            ("find tv shows about cooking", "cooking"),
            ("which channels have pokemon", "pokemon"),
            ("what channels are showing pokemon", "pokemon"),
            ("what's on cbc halifax", "cbc halifax"),
            ("is there anything with pokemon", "pokemon"),
            ("do you have pokemon channels", "pokemon"),
            ("can you find channels with pokemon please", "pokemon"),
            ("Please search for pokemon", "pokemon"),
            ("find \"Channel with Pokemon\"", "channel with pokemon"),
            ("find “cbc halifax channel”", "cbc halifax channel"),
            ("pokemon", "pokemon"),
        ]
        for (said, name) in cases {
            XCTAssertEqual(LiveTVSearchPhrase.nameText(from: said), name, said)
        }
    }

    /// Wording that could also be part of a name is read both ways, the name as said first.
    func testAmbiguousWordingIsReadMostSpecificFirst() {
        let cases: [(said: String, readings: [String])] = [
            ("find cbc halifax channel", ["cbc halifax channel", "cbc halifax", "find cbc halifax channel"]),
            ("find the cbc halifax channel", ["cbc halifax channel", "cbc halifax", "find the cbc halifax channel"]),
            ("cbc halifax station", ["cbc halifax station", "cbc halifax"]),
            ("find Disney Channel", ["disney channel", "disney", "find disney channel"]),
            ("find channel cbc halifax", ["channel cbc halifax", "cbc halifax", "find channel cbc halifax"]),
            ("Show Boat", ["boat", "show boat"]),
            ("play cbc halifax", ["cbc halifax", "play cbc halifax"]),
            ("pokemon channels", ["pokemon", "pokemon channels"]),
            ("find \"cbc halifax\"", ["cbc halifax"]),
            ("Food Network", ["food network"]),
        ]
        for (said, readings) in cases {
            XCTAssertEqual(LiveTVSearchPhrase(said).readings, readings, said)
        }
        let phrase = LiveTVSearchPhrase("find cbc halifax channel")
        XCTAssertEqual(phrase.firstReading { $0 == "cbc halifax" }, "cbc halifax")
        XCTAssertEqual(phrase.firstReading { _ in false }, "cbc halifax channel")
    }

    func testNamesThatLookLikeWordingAreSearchedAsWritten() {
        let cases: [(said: String, name: String)] = [
            ("Food Network", "food network"),
            ("Game of Thrones", "game of thrones"),
            ("The Tonight Show", "the tonight show"),
            ("The Office", "the office"),
            ("Disney Channel", "disney channel"),
            ("find Disney Channel", "disney channel"),
            ("Channel 4", "channel 4"),
            ("CBC TV", "cbc tv"),
            ("channels", "channels"),
            ("find", "find"),
            ("show me", "show me"),
        ]
        for (said, name) in cases {
            XCTAssertEqual(LiveTVSearchPhrase.nameText(from: said), name, said)
        }
    }

    func testDictationIsNormalisedBeforeReading() {
        let cases: [(said: String, name: String)] = [
            ("When do the Jay's play", "when do the jay's play"),
            ("Jay’s", "jay's"),
            ("U.S. news", "u.s. news"),
            ("Show US News", "us news"),
            ("show us the news", "news"),
            ("four K", "4k"),
            ("Dr. Who?", "dr. who"),
            ("Channel 4.5!", "channel 4.5"),
            ("A&E", "a&e"),
            ("  ", ""),
            ("#####", "#####"),
        ]
        for (said, name) in cases {
            XCTAssertEqual(LiveTVSearchPhrase.nameText(from: said), name, said)
        }
    }

    func testSearchedTextMatchesProgrammesTheOriginalWordingWouldMiss() {
        let title = "Pokémon Horizons: The Series"
        XCTAssertFalse(LiveTVProgramSearchMatcher("find channels with pokemon").matches(title))
        XCTAssertTrue(LiveTVProgramSearchMatcher(LiveTVSearchPhrase.nameText(from: "find channels with pokemon")).matches(title))
        XCTAssertTrue(LiveTVProgramSearchMatcher(LiveTVSearchPhrase.nameText(from: "Blue Jay's")).matches("Toronto Blue Jays Baseball"))
        XCTAssertTrue(LiveTVProgramSearchMatcher(LiveTVSearchPhrase.nameText(from: "Grey’s")).matches("Grey's Anatomy"))
    }
}

@MainActor
final class LiveTVSearchPhraseChannelTests: XCTestCase {
    func testDictatedRequestListsTheChannelItNames() {
        let channels = [
            LiveTVChannel(
                id: "pokemon", number: 1, name: "Pokémon TV", category: "Kids", symbol: "tv", accent: 0,
                source: .iptv, tagline: ""
            ),
            LiveTVChannel(
                id: "news", number: 2, name: "Channel News", category: "News", symbol: "tv", accent: 0,
                source: .iptv, tagline: ""
            ),
        ]
        let model = LiveTVModel(now: Date(timeIntervalSince1970: 1_767_225_600), channels: channels)
        model.query = "find channels with pokemon"
        XCTAssertEqual(model.visibleChannels.map(\.id), ["pokemon"])
        model.query = "Search for Pokémon."
        XCTAssertEqual(model.visibleChannels.map(\.id), ["pokemon"])
        model.query = "Channel News"
        XCTAssertEqual(model.visibleChannels.map(\.id), ["news"], "A name holding a wording noun is searched as written.")
        model.query = "find channels matching pokemon"
        XCTAssertEqual(model.visibleChannels.map(\.id), ["pokemon"])
    }

    /// "find cbc halifax channel" lists CBC Halifax; "find Disney Channel" lists only the channel of that name.
    func testSpokenChannelNameFallsBackToTheNameWithoutItsNoun() {
        func channel(_ id: String, _ name: String, _ number: Int) -> LiveTVChannel {
            LiveTVChannel(
                id: id, number: number, name: name, category: "General", symbol: "tv", accent: 0, source: .iptv, tagline: ""
            )
        }
        let model = LiveTVModel(now: Date(timeIntervalSince1970: 1_767_225_600), channels: [
            channel("halifax", "CBC Halifax HD", 1), channel("toronto", "CBC Toronto", 2),
            channel("disney", "Disney Channel", 3), channel("junior", "Disney Junior", 4),
        ])
        model.query = "find cbc halifax channel"
        XCTAssertEqual(model.visibleChannels.map(\.id), ["halifax"])
        model.query = "find the CBC Halifax channel please"
        XCTAssertEqual(model.visibleChannels.map(\.id), ["halifax"])
        model.query = "find Disney Channel"
        XCTAssertEqual(model.visibleChannels.map(\.id), ["disney"], "The exact name wins over the shorter reading.")
        model.query = "find disney channels"
        XCTAssertEqual(model.visibleChannels.map(\.id), ["disney", "junior"])
        model.query = "find channels called purple"
        XCTAssertEqual(model.visibleChannels.map(\.id), [])
    }
}
