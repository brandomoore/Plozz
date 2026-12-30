@testable import AppRuntime
import CoreModels
import XCTest

@MainActor
final class WatchlistIntentTests: XCTestCase {
    private final class DurableDouble {
        var saved: Set<String> = []
        var writes: [(desired: Bool, id: String)] = []
        var concurrentWrites = 0
        var maxConcurrentWrites = 0
        var succeed = true
        var gate: CheckedContinuation<Void, Never>?
        var shouldGate = false

        func apply(_ desired: Bool, _ item: MediaItem) async -> Bool {
            concurrentWrites += 1
            maxConcurrentWrites = max(maxConcurrentWrites, concurrentWrites)
            defer { concurrentWrites -= 1 }

            if shouldGate {
                await withCheckedContinuation { self.gate = $0 }
            }
            writes.append((desired, item.id))
            guard succeed else { return false }
            if desired { saved.insert(item.id) } else { saved.remove(item.id) }
            return true
        }

        func release() {
            let waiting = gate
            gate = nil
            waiting?.resume()
        }
    }

    private func makeCoordinator(
        _ durable: DurableDouble
    ) -> MediaItemActionCoordinator {
        MediaItemActionCoordinator(
            providerResolver: { _ in nil },
            primaryAccountID: { nil },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true },
            watchlistMembership: { durable.saved.contains($0.id) },
            performUniversalWatchlist: { adding, item in
                await durable.apply(adding, item)
            },
            presentUniversalWatchlistFeedback: { _, _ in },
            beginUniversalWatchlistFanOut: { _, _ in }
        )
    }

    private var item: MediaItem {
        MediaItem(id: "show-1", title: "Family Guy", kind: .series)
    }

    func testPressIsVisibleBeforeTheWriteCompletes() async {
        let durable = DurableDouble()
        durable.shouldGate = true
        let coordinator = makeCoordinator(durable)
        let subject = item

        XCTAssertFalse(coordinator.isWatchlisted(subject))

        coordinator.perform(.addToWatchlist, on: subject, context: .none)

        XCTAssertFalse(durable.saved.contains(subject.id))
        XCTAssertTrue(
            coordinator.isWatchlisted(subject),
            "The button must reflect an accepted press before the durable write completes."
        )

        await settle { durable.gate != nil }
        durable.release()
        await settle { durable.writes.count == 1 }

        XCTAssertTrue(coordinator.isWatchlisted(subject))
        XCTAssertTrue(durable.saved.contains(subject.id))
    }

    func testRemovingPresentationRequiresAnExplicitPendingRemoval() async {
        let durable = DurableDouble()
        durable.saved.insert(item.id)
        durable.shouldGate = true
        let coordinator = makeCoordinator(durable)

        XCTAssertFalse(coordinator.isActivelyRemovingFromWatchlist(item))

        coordinator.perform(.removeFromWatchlist, on: item, context: .none)
        await settle { durable.gate != nil }

        XCTAssertTrue(coordinator.isActivelyRemovingFromWatchlist(item))

        durable.release()
        await settle { !coordinator.isActivelyRemovingFromWatchlist(item) }
    }

    func testBurstOfPressesConvergesOnTheLastPress() async {
        let durable = DurableDouble()
        durable.shouldGate = true
        let coordinator = makeCoordinator(durable)
        let subject = item

        coordinator.perform(.addToWatchlist, on: subject, context: .none)
        await settle { durable.gate != nil }

        coordinator.perform(.removeFromWatchlist, on: subject, context: .none)
        coordinator.perform(.addToWatchlist, on: subject, context: .none)
        coordinator.perform(.removeFromWatchlist, on: subject, context: .none)

        XCTAssertFalse(
            coordinator.isWatchlisted(subject),
            "The button must show the most recent press, not the in-flight one."
        )

        durable.release()
        await settle { durable.gate != nil }
        durable.release()
        await settle { durable.writes.count >= 2 }

        XCTAssertEqual(
            durable.maxConcurrentWrites,
            1,
            "Two writes for one title must never overlap; that is how presses land out of order."
        )
        XCTAssertFalse(
            durable.saved.contains(subject.id),
            "The durable state must match the last press."
        )
        XCTAssertFalse(coordinator.isWatchlisted(subject))
    }

    func testFailedWriteRevertsTheButton() async {
        let durable = DurableDouble()
        let subject = item
        durable.saved.insert(subject.id)
        durable.succeed = false
        let coordinator = makeCoordinator(durable)

        XCTAssertTrue(coordinator.isWatchlisted(subject))

        coordinator.perform(.removeFromWatchlist, on: subject, context: .none)

        await settle {
            durable.writes.count == 1 && coordinator.isWatchlisted(subject)
        }

        XCTAssertTrue(
            coordinator.isWatchlisted(subject),
            "A failed removal must hand the button back to the truth — the title is still saved."
        )
        XCTAssertTrue(durable.saved.contains(subject.id))
    }

    func testOneWriteDoesNotInvalidateEveryOtherTitle() async {
        let durable = DurableDouble()
        var resolutions: [String: Int] = [:]
        let coordinator = MediaItemActionCoordinator(
            providerResolver: { _ in nil },
            primaryAccountID: { nil },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true },
            watchlistMembership: { item in
                resolutions[item.id, default: 0] += 1
                return durable.saved.contains(item.id)
            },
            watchlistMembershipRevision: { UInt64(durable.saved.count) },
            performUniversalWatchlist: { adding, item in
                await durable.apply(adding, item)
            },
            presentUniversalWatchlistFeedback: { _, _ in },
            beginUniversalWatchlistFanOut: { _, _ in }
        )

        let pressed = MediaItem(id: "pressed", title: "Pressed", kind: .series)
        let others = (0..<5).map {
            MediaItem(id: "other-\($0)", title: "Other \($0)", kind: .series)
        }

        _ = coordinator.isWatchlisted(pressed)
        for item in others { _ = coordinator.isWatchlisted(item) }
        let warmed = resolutions

        coordinator.perform(.addToWatchlist, on: pressed, context: .none)
        await settle { durable.writes.count == 1 }
        for _ in 0..<10 { await Task.yield() }

        for item in others { _ = coordinator.isWatchlisted(item) }

        for item in others {
            XCTAssertEqual(
                resolutions[item.id],
                warmed[item.id],
                "Pressing one title must not force \(item.id) to resolve again — that re-resolution is the lag."
            )
        }
        XCTAssertTrue(coordinator.isWatchlisted(pressed))
    }

    private func settle(
        timeout: TimeInterval = 2,
        _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            await Task.yield()
        }
    }
}
