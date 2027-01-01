import Foundation
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVLinkTests: XCTestCase {
    func testEveryLinkSurvivesItsURL() {
        let links: [LiveTVLink] = [
            .open, .search("find channels with hockey & more?"), .watch(channelID: "iptv:tsn/1"),
            .smartGuide(id: "6F1C-guide"), .myChannels
        ]
        for link in links {
            XCTAssertEqual(LiveTVLink(url: link.url), link, link.url.absoluteString)
        }
    }

    func testParsesHandWrittenLinks() {
        XCTAssertEqual(LiveTVLink(url: URL(string: "plozz://livetv")!), .open)
        XCTAssertEqual(LiveTVLink(url: URL(string: "PLOZZ://LiveTV/Search?q=the%20rookie")!), .search("the rookie"))
        XCTAssertEqual(LiveTVLink(url: URL(string: "plozz://livetv/search?q=%20%20pokemon%20")!), .search("pokemon"))
        XCTAssertEqual(LiveTVLink(url: URL(string: "plozz://livetv/my-channels")!), .myChannels)
    }

    func testRejectsLinksThatNameNothing() {
        for text in [
            "plozz://item/123", "https://livetv/search?q=x", "plozz://livetv/search", "plozz://livetv/search?q=%20",
            "plozz://livetv/search?q=a&q=b", "plozz://livetv/watch", "plozz://livetv/smart-guide?name=x",
            "plozz://livetv/record?channel=1", "plozz://livetv/watch/extra?channel=1"
        ] {
            XCTAssertNil(LiveTVLink(url: URL(string: text)!), text)
        }
    }

    func testLongSearchTextIsCut() {
        let long = String(repeating: "a", count: 5_000)
        guard case let .search(query)? = LiveTVLink(url: LiveTVLink.search(long).url) else { return XCTFail() }
        XCTAssertEqual(query.count, LiveTVLink.maximumTextLength)
    }

    func testLogNameNeverCarriesTheSearchOrIdentifier() {
        XCTAssertEqual(LiveTVLink.search("secret show").logName, "search")
        XCTAssertEqual(LiveTVLink.watch(channelID: "private-id").logName, "watch")
    }
}

final class LiveTVSiriSnapshotTests: XCTestCase {
    private let channels: [LiveTVSiriSnapshot.Item] = [
        .init(id: "1", name: "CBC Halifax"), .init(id: "2", name: "CBC News Network"), .init(id: "3", name: "TSN 1"),
        .init(id: "4", name: "Télé-Québec"), .init(id: "5", name: "Disney Channel"), .init(id: "6", name: "CBC")
    ]

    func testExactNameFirstThenPrefixThenWords() {
        XCTAssertEqual(LiveTVSiriSnapshot.matching("cbc", in: channels).map(\.id), ["6", "1", "2"])
        XCTAssertEqual(LiveTVSiriSnapshot.matching("find the cbc halifax channel", in: channels).map(\.id), ["1"])
        XCTAssertEqual(LiveTVSiriSnapshot.matching("halifax", in: channels).map(\.id), ["1"])
    }

    func testFoldsAccentsAndKeepsChannelInAName() {
        XCTAssertEqual(LiveTVSiriSnapshot.matching("tele quebec", in: channels).map(\.id), ["4"])
        XCTAssertEqual(LiveTVSiriSnapshot.matching("disney channel", in: channels).map(\.id), ["5"])
        XCTAssertEqual(LiveTVSiriSnapshot.matching("tsn", in: channels).map(\.id), ["3"])
        XCTAssertTrue(LiveTVSiriSnapshot.matching("hockey", in: channels).isEmpty)
    }

    func testBuildsFavouritesFirstOnceAndCapped() {
        let lineup = (0..<500).map { (id: "c\($0)", name: "Channel \($0)") } + [(id: "c3", name: "Duplicate"), (id: "x", name: "  ")]
        let snapshot = LiveTVSiriSnapshot(
            channels: lineup, favoriteIDs: ["c42", "c7"], smartGuides: [(id: "g", name: "Sports"), (id: "e", name: "")]
        )
        XCTAssertEqual(snapshot.channels.prefix(2).map(\.id), ["c7", "c42"])
        XCTAssertEqual(snapshot.channels.count, LiveTVSiriSnapshot.maximumChannels)
        XCTAssertEqual(Set(snapshot.channels.map(\.id)).count, snapshot.channels.count)
        XCTAssertEqual(snapshot.smartGuides.map(\.name), ["Sports"])
    }

    func testStoreWritesOnlyChangesAndReadsThemBack() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveTVSiriSnapshotTests-\(UUID().uuidString)/snapshot.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(LiveTVSiriSnapshotStore.load(from: url), .empty)
        let snapshot = LiveTVSiriSnapshot(channels: channels, smartGuides: [.init(id: "g", name: "Sports")])
        XCTAssertTrue(try LiveTVSiriSnapshotStore.save(snapshot, to: url))
        XCTAssertFalse(try LiveTVSiriSnapshotStore.save(snapshot, to: url), "An unchanged snapshot is not rewritten.")
        XCTAssertEqual(LiveTVSiriSnapshotStore.load(from: url), snapshot)
    }

    func testASiriSearchDropsTheAppsOwnName() {
        XCTAssertEqual(LiveTVSiriSnapshot.searchTerm("plause"), "", "the Apple TV can hand over just the app's name")
        XCTAssertEqual(LiveTVSiriSnapshot.searchTerm("Plozz"), "")
        XCTAssertEqual(LiveTVSiriSnapshot.searchTerm("Plause for TSN"), "TSN")
        XCTAssertEqual(LiveTVSiriSnapshot.searchTerm("plohz smurfs now"), "smurfs now")
        XCTAssertEqual(LiveTVSiriSnapshot.searchTerm("plozz beta for tsn"), "tsn", "a side-by-side build's two-word name")
        XCTAssertEqual(LiveTVSiriSnapshot.searchTerm("Plozz Beta"), "")
        XCTAssertEqual(LiveTVSiriSnapshot.searchTerm("TSN"), "TSN")
        XCTAssertEqual(LiveTVSiriSnapshot.searchTerm("the rookie for plozz fans"), "the rookie for plozz fans",
                       "a name inside the search is kept")
    }
}
