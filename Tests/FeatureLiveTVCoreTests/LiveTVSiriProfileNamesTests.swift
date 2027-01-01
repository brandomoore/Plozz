import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVSiriProfileNamesTests: XCTestCase {
    private var url: URL!

    override func setUp() async throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveTVSiriProfileNamesTests-\(UUID().uuidString)/snapshot.json")
    }

    override func tearDown() async throws {
        LiveTVSiriSnapshotStore.activeProfileID = { nil }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private func names() async -> [String] {
        let snapshot = await LiveTVSiriSnapshotStore.loadForActiveProfile(from: url)
        return (snapshot.channels + snapshot.smartGuides).map(\.name)
    }

    func testOnlyTheActiveProfilesNamesAreOffered() async throws {
        let snapshot = LiveTVSiriSnapshot(
            profileID: "adult", channels: [.init(id: "1", name: "Example One")], smartGuides: [.init(id: "g", name: "Late")])
        XCTAssertTrue(try LiveTVSiriSnapshotStore.save(snapshot, to: url))

        LiveTVSiriSnapshotStore.activeProfileID = { "adult" }
        var offered = await names()
        XCTAssertEqual(offered, ["Example One", "Late"])
        LiveTVSiriSnapshotStore.activeProfileID = { "kids" }
        offered = await names()
        XCTAssertEqual(offered, [], "another profile's names")
        LiveTVSiriSnapshotStore.activeProfileID = { nil }
        offered = await names()
        XCTAssertEqual(offered, [], "nobody signed in, or locked")
        // Switching back needs no rewrite.
        LiveTVSiriSnapshotStore.activeProfileID = { "adult" }
        offered = await names()
        XCTAssertEqual(offered, ["Example One", "Late"])
        XCTAssertFalse(try LiveTVSiriSnapshotStore.save(snapshot, to: url))
    }

    func testASnapshotFromAnOlderBuildBelongsToNobodyUntilItIsRewrittenOnce() async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"channels":[{"id":"1","name":"Example One"}],"smartGuides":[]}"#.utf8).write(to: url)
        LiveTVSiriSnapshotStore.activeProfileID = { "adult" }
        var offered = await names()
        XCTAssertEqual(offered, [])
        let snapshot = LiveTVSiriSnapshot(profileID: "adult", channels: [.init(id: "1", name: "Example One")], smartGuides: [])
        XCTAssertTrue(try LiveTVSiriSnapshotStore.save(snapshot, to: url))
        XCTAssertFalse(try LiveTVSiriSnapshotStore.save(snapshot, to: url))
        offered = await names()
        XCTAssertEqual(offered, ["Example One"])
    }

    func testSigningOutRemovesTheNames() throws {
        try LiveTVSiriSnapshotStore.save(.init(profileID: "adult", channels: [], smartGuides: []), to: url)
        LiveTVSiriSnapshotStore.clear(at: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
