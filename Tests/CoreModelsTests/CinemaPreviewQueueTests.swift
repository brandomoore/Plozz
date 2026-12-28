import CoreModels
import XCTest

@MainActor
final class CinemaPreviewQueueTests: XCTestCase {
    private let trailer = CinemaPreview(clip: .init(id: "trailer", title: "Trailer", kind: .video), isTrailer: true)

    func testTimelineUsesKnownLengthsAndSeeksAtExactClipBoundaries() throws {
        var first = trailer
        first.clip.runtime = 10
        var last = trailer
        last.clip.runtime = 30
        let durations = CinemaPreviewQueue.durations(for: [first, trailer, last])
        XCTAssertEqual(durations, [10, 20, 30])
        let middle = try XCTUnwrap(CinemaPreviewQueue.destination(for: 10, durations: durations, paused: true))
        XCTAssertEqual(middle.index, 1)
        XCTAssertEqual(middle.offset, 0)
        XCTAssertTrue(middle.paused)
        let end = try XCTUnwrap(CinemaPreviewQueue.destination(for: 35, durations: durations, paused: false))
        XCTAssertEqual(end.index, 2)
        XCTAssertEqual(end.offset, 5)
        XCTAssertNil(CinemaPreviewQueue.destination(for: 60, durations: durations, paused: true))
        XCTAssertEqual(CinemaPreviewQueue.destination(for: -1, durations: durations, paused: false)?.offset, 0)
    }

    func testStallBudgetIncludesStartupButResetsOnProgressAndUserPause() async throws {
        let start = ContinuousClock.now
        var now = start
        var samples = 0
        let queue = CinemaPreviewQueue(log: { _ in }, sleep: { interval in
            now = now.advanced(by: interval)
        }, now: { now })
        let command = await queue.waitForCommand(isCurrent: { true }) {
            samples += 1
            return (samples < 10 ? 0 : 1, samples >= 10, samples == 20)
        }
        guard case .failed? = command else { return XCTFail("A stalled preview should fail") }
        XCTAssertEqual(start.duration(to: now), .seconds(32))
        let next = try queue.next(after: 0, preview: trailer, command: command, drained: true,
                                  isCurrent: { true }, markWatched: { _ in XCTFail("Failure cannot write history") })
        XCTAssertEqual(next?.index, 1)
    }

    func testLookupTimeoutFallsThroughButRevocationAndExplicitCancellationDoNot() async throws {
        let gate = DeadlineGate()
        let queue = CinemaPreviewQueue(log: { _ in }, sleep: gate.expireAfterStart)
        let previews = try await queue.discover(isCurrent: { true }) {
            await gate.hold()
            return [self.trailer]
        }
        XCTAssertTrue(previews.isEmpty)
        let cancelled = await gate.release()
        XCTAssertEqual(cancelled, true)
        XCTAssertEqual(gate.limit, .seconds(4))

        for revoke in [true, false] {
            let queue = CinemaPreviewQueue(log: { _ in })
            var authorized = true
            do {
                _ = try await queue.discover(isCurrent: { authorized }) {
                    if revoke { authorized = false } else { queue.cancel() }
                    return []
                }
                XCTFail("An obsolete discovery must not start the feature")
            } catch is CancellationError {}
        }
    }

    func testCleanupTimeoutAbandonsRemainingQueueWithoutCancellingRelease() async throws {
        let gate = DeadlineGate()
        let queue = CinemaPreviewQueue(log: { _ in }, sleep: gate.expireAfterStart)
        let drained = await queue.drain { await gate.hold() }
        let cancelled = await gate.release()
        XCTAssertEqual(cancelled, false)
        XCTAssertEqual(gate.limit, .seconds(3))
        var watched: [String] = []
        let next = try queue.next(after: 0, preview: trailer, command: .finished, drained: drained,
                                  isCurrent: { true }, markWatched: { watched.append($0.clip.id) })
        XCTAssertNil(next)
        XCTAssertEqual(watched, [trailer.clip.id])
        queue.cancel()
        XCTAssertThrowsError(try queue.next(after: 0, preview: trailer, command: .feature, drained: drained,
                                            isCurrent: { true }, markWatched: { _ in XCTFail() })) {
            XCTAssertTrue($0 is CancellationError)
        }
    }

    /// Simulate a provider that ignores cancellation until its transport returns.
    @MainActor
    private final class DeadlineGate {
        let started = AsyncStream<Void>.makeStream()
        let finished = AsyncStream<Bool>.makeStream()
        var limit: Duration?
        var resume: CheckedContinuation<Void, Never>?

        func hold() async {
            await withCheckedContinuation { continuation in
                resume = continuation
                started.continuation.yield()
            }
            finished.continuation.yield(Task.isCancelled)
        }

        func expireAfterStart(_ interval: Duration) async throws {
            limit = interval
            var iterator = started.stream.makeAsyncIterator()
            _ = await iterator.next()
        }

        func release() async -> Bool? {
            resume?.resume()
            var iterator = finished.stream.makeAsyncIterator()
            return await iterator.next()
        }
    }
}
