import XCTest
import CoreModels
@testable import FeatureMusic

@MainActor
final class MusicQueueEditingTests: XCTestCase {
    private func tracks() -> [MusicTrack] {
        (0..<5).map { index in
            var track = MusicTrack(id: "song", title: "Occurrence \(index)", sourceAccountID: "account")
            track.playlistEntryID = "\(index)"
            return track
        }
    }

    func testPreviousStepsThroughThreeSecondsThenRestartsWithoutWrapping() {
        let order = MusicQueueOrder(tracks())
        func previous(_ index: Int, _ elapsed: TimeInterval, _ mode: MusicRepeatMode = .off) -> MusicQueueOrder.Step? {
            order.step(.previous, at: index, repeatMode: mode,
                       restartPrevious: MusicTransportCommand.restartsCurrentSong(at: elapsed))
        }
        XCTAssertNil(previous(0, 3))
        XCTAssertEqual(previous(0, 3.nextUp), .restart)
        XCTAssertEqual(previous(0, 1, .all), .restart)
        XCTAssertEqual(previous(2, 3, .one), .play(1))
        XCTAssertEqual(previous(2, 3.nextUp, .one), .restart)
    }

    func testManualNextAndNaturalEndRespectRepeatAndExactOccurrence() {
        let repeated = MusicTrack(id: "same", title: "Repeated")
        let order = MusicQueueOrder([repeated, repeated])
        XCTAssertEqual(order.step(.ended, at: 0, repeatMode: .one), .play(0))
        XCTAssertEqual(order.step(.next, at: 0, repeatMode: .one), .play(1))
        XCTAssertEqual(order.step(.ended, at: 1, repeatMode: .one), .play(1))
        XCTAssertNil(order.step(.next, at: 1, repeatMode: .one))
        XCTAssertEqual(order.step(.ended, at: 1, repeatMode: .off), .finish)
        XCTAssertEqual(order.step(.next, at: 1, repeatMode: .all), .play(0))
        XCTAssertEqual(order.step(.ended, at: 1, repeatMode: .all), .play(0))
        XCTAssertNil(MusicQueueOrder().step(.ended, at: 0, repeatMode: .all))
    }

    func testShuffledWrapChangesOccurrenceEvenWithIdenticalSongs() {
        let song = MusicTrack(id: "same", title: "Repeated")
        var order = MusicQueueOrder([song, song, song], shuffled: true)
        let ending = order.occurrences[2]
        XCTAssertEqual(order.step(.ended, at: 2, repeatMode: .one), .play(2))
        XCTAssertEqual(order.step(.ended, at: 2, repeatMode: .all), .reshuffle)
        XCTAssertEqual(order.step(.next, at: 2, repeatMode: .all), .reshuffle)
        order.reshuffle(avoiding: 2)
        XCTAssertNotEqual(order.occurrences.first, ending)
        let current = order.occurrences[0]
        XCTAssertEqual(order.toggleShuffle(keeping: 0), current)
        XCTAssertEqual(order.occurrences, [0, 1, 2])
    }

    func testReorderUsesFinalPositionsAndPreservesCurrentOccurrence() {
        let controller = AudioPlaybackController()
        defer { controller.stop() }
        controller.play(tracks: tracks(), startIndex: 1, resolveStreamURL: { _ in nil })
        let transport = controller.transportGeneration
        controller.moveUpNext(fromOffset: 0, toOffset: 2)
        XCTAssertEqual(controller.queue.map(\.playlistEntryID), ["0", "1", "3", "4", "2"])
        XCTAssertEqual(controller.currentTrack?.playlistEntryID, "1")
        XCTAssertEqual(controller.transportGeneration, transport)
        controller.toggleShuffle()
        controller.toggleShuffle()
        XCTAssertEqual(controller.queue.map(\.playlistEntryID), ["0", "1", "3", "4", "2"])
        XCTAssertEqual(controller.transportGeneration, transport)
    }

    func testClearHistoryAndUpNextDoNotResurrectAfterUnshuffle() {
        let controller = AudioPlaybackController()
        defer { controller.stop() }
        controller.play(tracks: tracks(), startIndex: 2, resolveStreamURL: { _ in nil })
        controller.clearHistory()
        XCTAssertEqual(controller.index, 0)
        XCTAssertEqual(controller.queue.map(\.playlistEntryID), ["2", "3", "4"])
        controller.toggleShuffle()
        controller.clearUpNext()
        controller.toggleShuffle()
        XCTAssertEqual(controller.queue.map(\.playlistEntryID), ["2"])
        XCTAssertEqual(controller.currentTrack?.playlistEntryID, "2")
    }

    func testInvalidMoveCannotChangeQueue() {
        let controller = AudioPlaybackController()
        defer { controller.stop() }
        controller.play(tracks: tracks(), startIndex: 3, resolveStreamURL: { _ in nil })
        let before = controller.queue
        let revision = controller.queueRevision
        controller.moveUpNext(fromOffset: -1, toOffset: 0)
        controller.moveUpNext(fromOffset: 0, toOffset: 1)
        XCTAssertEqual(controller.queue, before)
        XCTAssertEqual(controller.queueRevision, revision)
    }

    func testIdenticalRepeatedEntriesRestoreThePlayingOccurrenceAfterShuffle() {
        let controller = AudioPlaybackController()
        defer { controller.stop() }
        let repeated = MusicTrack(id: "same", title: "Repeated")
        controller.play(tracks: [repeated, tracks()[0], repeated, tracks()[1]], startIndex: 2, resolveStreamURL: { _ in nil })
        let generation = controller.transportGeneration
        controller.toggleShuffle()
        XCTAssertEqual(controller.index, 0)
        controller.toggleShuffle()
        XCTAssertEqual(controller.index, 2)
        XCTAssertEqual(controller.transportGeneration, generation)
    }

    func testResolutionFailureIsVisibleAndRetryable() async {
        let controller = AudioPlaybackController()
        defer { controller.stop() }
        let failed = expectation(description: "Initial resolution")
        controller.play(tracks: tracks(), startIndex: 0, resolveStreamURL: { _ in
            failed.fulfill()
            return nil
        })
        XCTAssertTrue(controller.isBuffering)
        await fulfillment(of: [failed], timeout: 2)
        let deadline = Date().addingTimeInterval(2)
        while !controller.playbackFailed && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(controller.playbackFailed)
        XCTAssertFalse(controller.isBuffering)
        controller.stop()
        XCTAssertFalse(controller.playbackFailed)
    }
}
