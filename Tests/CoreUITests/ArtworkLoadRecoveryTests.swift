#if canImport(UIKit)
import CoreModels
import Foundation
import UIKit
import XCTest
@testable import CoreUI

@MainActor
final class ArtworkLoadRecoveryTests: XCTestCase {
    func testCompletedDistinctLoadsReleaseTheirCacheAndDecodedImages() async throws {
        let data = try imageData(.red)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var cache: ArtworkImageCache? = ArtworkImageCache(
            derivedCache: LocalArtworkDerivedCache(directory: directory),
            remoteDataLoader: { _ in data }
        )
        weak var observedCache = cache
        var images: [WeakImage] = []
        for index in 0..<64 {
            let url = try XCTUnwrap(URL(string: "https://artwork.example.test/distinct-\(index).jpg"))
            let image = await cache?.image(for: url, variant: .posterCard)
            XCTAssertNotNil(image)
            images.append(WeakImage(image))
            XCTAssertEqual(cache?.pendingWaiterCount, 0)
            XCTAssertNil(cache?.inFlightTaskForTesting(reference: .remote(url), variant: .posterCard))
        }
        cache = nil
        try await waitUntil { observedCache == nil && images.allSatisfy { $0.image == nil } }
    }

    private final class WeakImage {
        weak var image: UIImage?
        init(_ image: UIImage?) { self.image = image }
    }

    func testWindowRequestsKeepVariantAndBackgroundGenerationIdentity() async throws {
        let data = try imageData(.red)
        let loader = ControlledArtworkLoader(first: data, subsequent: data)
        await loader.releaseAll()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ArtworkImageCache(
            derivedCache: LocalArtworkDerivedCache(directory: directory),
            remoteDataLoader: { _ in await loader.load() }
        )
        let url = URL(string: "https://artwork.example.test/\(UUID()).jpg")!
        let first = try XCTUnwrap(cache.prefetchRequest(for: url, variant: .posterCard))
        XCTAssertEqual(first.id, cache.prefetchRequest(for: url, variant: .posterCard)?.id)
        XCTAssertNotEqual(first.id, cache.prefetchRequest(for: url, variant: .heroPreview)?.id)
        await cache.setBackgroundWorkAllowed(false, revision: 1)
        XCTAssertNil(cache.prefetchRequest(for: url, variant: .posterCard))
        await cache.setBackgroundWorkAllowed(true, revision: 2)
        await first.prepare()
        var count = await loader.count
        XCTAssertEqual(count, 0)
        let resumed = try XCTUnwrap(cache.prefetchRequest(for: url, variant: .posterCard))
        XCTAssertNotEqual(resumed.id, first.id, "A stale completed window entry must not suppress resumed work.")
        await resumed.prepare()
        count = await loader.count
        XCTAssertEqual(count, 1)
        XCTAssertNotNil(cache.cachedImage(for: url, variant: .posterCard))
    }

    func testQueuedPrefetchRechecksResidencyAfterForegroundLoad() async throws {
        let data = try imageData(.red)
        let loader = ControlledArtworkLoader(first: data, subsequent: data)
        await loader.releaseAll()
        let blocker = ControlledArtworkLoader(first: data, subsequent: data)
        let limiter = ConcurrencyLimiter(limit: 1)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ArtworkImageCache(
            derivedCache: LocalArtworkDerivedCache(directory: directory),
            warmLimiter: limiter,
            remoteDataLoader: { _ in await loader.load() }
        )
        let occupied = Task { await limiter.run { await blocker.load() } }
        await blocker.waitUntilStarted(1)
        let url = URL(string: "https://artwork.example.test/\(UUID()).jpg")!
        let pending = (0..<20).compactMap { _ in cache.prefetch(url, variant: .posterCard) }
        let foreground = await cache.image(for: url, variant: .posterCard)
        XCTAssertNotNil(foreground)
        await blocker.releaseAll()
        _ = await occupied.value
        for task in pending { await task.value }
        let loads = await loader.count
        XCTAssertEqual(loads, 1, "Queued warming must not reload an image already made resident.")
        XCTAssertTrue(cache.cachedImage(for: url, variant: .posterCard) === foreground)
    }

    func testCancelledPrefetchLeavesTheQueueBeforeItsPermitIsReleased() async throws {
        let data = try imageData(.red)
        let blocker = ControlledArtworkLoader(first: data, subsequent: data)
        let limiter = ConcurrencyLimiter(limit: 1)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ArtworkImageCache(
            derivedCache: LocalArtworkDerivedCache(directory: directory),
            warmLimiter: limiter
        )
        let occupied = Task { await limiter.run { await blocker.load() } }
        await blocker.waitUntilStarted(1)
        let task = try XCTUnwrap(cache.prefetch(URL(string: "https://artwork.example.test/cancelled.jpg")!))
        task.cancel()
        let returned = expectation(description: "Cancelled queued prefetch releases its caller")
        let waiter = Task { await task.value; returned.fulfill() }
        await fulfillment(of: [returned], timeout: 2)
        await blocker.releaseAll()
        _ = await occupied.value
        await waiter.value
    }

    func testExpiredRemoteLoadReleasesEveryWaiterAndAllowsFreshWork() async throws {
        try await checkExpiredLoad(networkFile: false)
    }

    func testExpiredNetworkFileLoadReleasesEveryWaiterAndAllowsFreshWork() async throws {
        try await checkExpiredLoad(networkFile: true)
    }

    func testStuckPreparationOnOneShareDoesNotDelayAnotherSharesPoster() async throws {
        let loader = StuckPreparationLoader(stuckAccountID: "slow-share", data: try imageData(.red))
        let deadlines = ManualArtworkDeadlines()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ArtworkImageCache(
            derivedCache: LocalArtworkDerivedCache(directory: directory),
            loadDeadlineScheduler: deadlines.schedule
        )
        cache.configure(networkFileService: ArtworkNetworkFileService(loader: loader))
        // More tiles than there are download permits.
        let stuck = try (0..<4).map { index in
            let reference = try networkReference(accountID: "slow-share", id: "folder-\(index)")
            return Task { await cache.image(for: reference, variant: .posterCard) }
        }
        await loader.waitUntilStuck(2)

        let poster = expectation(description: "The other share's poster loads")
        let other = try networkReference(accountID: "fast-share", id: "poster")
        let visible = Task {
            let image = await cache.image(for: other, variant: .posterCard)
            XCTAssertNotNil(image)
            poster.fulfill()
        }
        await fulfillment(of: [poster], timeout: 5)
        XCTAssertEqual(deadlines.count, 3, "Only two admitted folders and the independent poster start deadlines.")

        stuck[0].cancel()
        let abandoned = await stuck[0].value
        XCTAssertNil(abandoned)
        await loader.release()
        await visible.value
        for task in stuck.dropFirst() {
            let image = await task.value
            XCTAssertNotNil(image, "A slow answer still produces its picture")
        }
        let loaded = await loader.loadedIDs
        XCTAssertFalse(loaded.contains("folder-0"), "A tile that scrolled away must not download")
    }

    func testCancellingOneWaiterKeepsTheOtherWaiterAndDeadlineAlive() async throws {
        let data = try imageData(.red)
        let loader = ControlledArtworkLoader(first: data, subsequent: data)
        let deadlines = ManualArtworkDeadlines()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ArtworkImageCache(
            derivedCache: LocalArtworkDerivedCache(directory: directory),
            remoteDataLoader: { _ in await loader.load() },
            loadDeadlineScheduler: deadlines.schedule
        )
        let reference = ArtworkReference.remote(URL(string: "https://artwork.example.test/\(UUID()).jpg")!)
        let first = Task { await cache.image(for: reference, variant: .posterCard) }
        let second = Task { await cache.image(for: reference, variant: .posterCard) }
        try await waitUntil { cache.pendingWaiterCount == 2 && deadlines.count == 1 }
        first.cancel()
        let cancelled = await first.value
        XCTAssertNil(cancelled)
        XCTAssertEqual(cache.pendingWaiterCount, 1)
        XCTAssertEqual(deadlines.count, 1)
        XCTAssertFalse(deadlines.isCancelled(at: 0))
        await loader.releaseAll()
        let image = await second.value
        XCTAssertNotNil(image)
        XCTAssertTrue(deadlines.isCancelled(at: 0))
        XCTAssertEqual(cache.pendingWaiterCount, 0)
        deadlines.fire(at: 0)
        XCTAssertTrue(cache.cachedImage(for: reference, variant: .posterCard) === image)
    }

    func testLastWaiterCancellationRetiresItsDeadlineWithoutPoisoningTheNextLoad() async throws {
        let loader = ControlledArtworkLoader(first: try imageData(.red), subsequent: try imageData(.blue))
        let deadlines = ManualArtworkDeadlines()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ArtworkImageCache(
            derivedCache: LocalArtworkDerivedCache(directory: directory),
            remoteDataLoader: { _ in await loader.load() },
            loadDeadlineScheduler: deadlines.schedule
        )
        let reference = ArtworkReference.remote(URL(string: "https://artwork.example.test/\(UUID()).jpg")!)
        let original = Task { await cache.image(for: reference, variant: .posterCard) }
        await loader.waitUntilStarted(1)
        try await waitUntil { deadlines.count == 1 }
        let originalWork = cache.inFlightTaskForTesting(reference: reference, variant: .posterCard)
        original.cancel()
        let cancelled = await original.value
        XCTAssertNil(cancelled)
        XCTAssertTrue(deadlines.isCancelled(at: 0))

        let replacement = Task { await cache.image(for: reference, variant: .posterCard) }
        await loader.waitUntilStarted(2)
        try await waitUntil { deadlines.count == 2 }
        deadlines.fire(at: 0)
        XCTAssertEqual(cache.pendingWaiterCount, 1)
        await loader.releaseAll()
        let image = await replacement.value
        await originalWork?.value
        XCTAssertNotNil(image)
        XCTAssertTrue(cache.cachedImage(for: reference, variant: .posterCard) === image)
    }

    private func checkExpiredLoad(networkFile: Bool) async throws {
        let loader = ControlledArtworkLoader(
            first: try imageData(.red), subsequent: try imageData(.blue)
        )
        let deadlines = ManualArtworkDeadlines()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ArtworkImageCache(
            derivedCache: LocalArtworkDerivedCache(directory: directory),
            remoteDataLoader: { _ in await loader.load() },
            loadDeadlineScheduler: deadlines.schedule
        )
        cache.configure(networkFileService: ArtworkNetworkFileService(loader: loader))
        let reference: ArtworkReference
        if networkFile {
            reference = try networkReference(accountID: UUID().uuidString, id: "artwork")
        } else {
            reference = .remote(URL(string: "https://artwork.example.test/\(UUID()).jpg")!)
        }
        let released = expectation(description: "Both consumers released despite an uncooperative transfer")
        released.expectedFulfillmentCount = 2
        let first = Task {
            let value = await cache.image(for: reference, variant: .posterCard)
            released.fulfill()
            return value
        }
        let second = Task {
            let value = await cache.image(for: reference, variant: .posterCard)
            released.fulfill()
            return value
        }
        try await waitUntil { cache.pendingWaiterCount == 2 && deadlines.count == 1 }
        await loader.waitUntilStarted(1)
        let originalWork = cache.inFlightTaskForTesting(reference: reference, variant: .posterCard)
        XCTAssertNotNil(originalWork)
        XCTAssertEqual(deadlines.count, 1, "A coalesced load needs one deadline, not one per consumer.")
        guard deadlines.count == 1 else {
            first.cancel()
            second.cancel()
            await loader.releaseAll()
            _ = await first.value
            _ = await second.value
            await originalWork?.value
            await fulfillment(of: [released], timeout: 2)
            return
        }
        deadlines.fire(at: 0)
        await fulfillment(of: [released], timeout: 2)
        XCTAssertEqual(cache.pendingWaiterCount, 0)
        XCTAssertNil(cache.inFlightTaskForTesting(reference: reference, variant: .posterCard))
        first.cancel()
        second.cancel()
        let firstImage = await first.value
        let secondImage = await second.value
        XCTAssertNil(firstImage)
        XCTAssertNil(secondImage)

        let replacement = Task { await cache.image(for: reference, variant: .posterCard) }
        await loader.waitUntilStarted(2)
        XCTAssertEqual(cache.pendingWaiterCount, 1)
        XCTAssertEqual(deadlines.count, 2)
        deadlines.fire(at: 0)
        XCTAssertEqual(cache.pendingWaiterCount, 1, "An old deadline must not retire a replacement load.")
        await loader.release(2)
        let replacementImage = await replacement.value
        XCTAssertNotNil(replacementImage)
        XCTAssertTrue(deadlines.isCancelled(at: 1))
        await loader.releaseAll()
        await originalWork?.value
        XCTAssertTrue(cache.cachedImage(for: reference, variant: .posterCard) === replacementImage)
        let count = await loader.count
        XCTAssertEqual(count, 2, "A later screen must start fresh work instead of joining the retired request.")
    }

    private func networkReference(accountID: String, id: String) throws -> ArtworkReference {
        .networkFile(try NetworkArtworkReference(
            accountID: accountID,
            credentialRevision: CredentialRevision(),
            catalogArtworkID: id,
            representation: RemoteFileRepresentation(
                size: 1_024,
                identity: RemoteFileIdentity(kind: .modificationTime, modifiedAt: .distantPast),
                consistency: .changeDetecting
            ),
            sourceRevision: UUID().uuidString
        ))
    }

    private func imageData(_ color: UIColor) throws -> Data {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image {
            color.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        return try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(2)
        while !predicate(), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(predicate())
    }
}

private final class ManualArtworkDeadlines: @unchecked Sendable {
    private struct Entry {
        let work: DispatchWorkItem
        let action: @Sendable () -> Void
    }
    private let lock = NSLock()
    private var entries: [Entry] = []

    var count: Int { lock.withLock { entries.count } }

    func schedule(_ action: @escaping @Sendable () -> Void) -> DispatchWorkItem {
        let work = DispatchWorkItem {}
        lock.withLock { entries.append(Entry(work: work, action: action)) }
        return work
    }

    func fire(at index: Int) {
        let action = lock.withLock { entries.indices.contains(index) ? entries[index].action : nil }
        action?()
    }

    func isCancelled(at index: Int) -> Bool {
        lock.withLock { entries.indices.contains(index) && entries[index].work.isCancelled }
    }
}

/// Holds the preparation of one share's artwork until released.
private actor StuckPreparationLoader: ArtworkNetworkFileLoading {
    let stuckAccountID: String
    let data: Data
    private(set) var loadedIDs: Set<String> = []
    private var isReleased = false
    private var stuck: [CheckedContinuation<Void, Never>] = []
    private var waiter: (count: Int, continuation: CheckedContinuation<Void, Never>)?

    init(stuckAccountID: String, data: Data) {
        self.stuckAccountID = stuckAccountID
        self.data = data
    }

    func prepareArtwork(_ reference: NetworkArtworkReference) async {
        guard reference.accountID == stuckAccountID, !isReleased else { return }
        await withCheckedContinuation {
            stuck.append($0)
            guard let waiter, stuck.count >= waiter.count else { return }
            waiter.continuation.resume()
            self.waiter = nil
        }
    }

    func loadArtwork(_ reference: NetworkArtworkReference, maximumBytes: Int) async throws -> Data {
        loadedIDs.insert(reference.catalogArtworkID)
        return data
    }

    func waitUntilStuck(_ count: Int) async {
        guard stuck.count < count else { return }
        await withCheckedContinuation { waiter = (count, $0) }
    }

    func release() {
        isReleased = true
        stuck.forEach { $0.resume() }
        stuck.removeAll()
    }
}

private actor ControlledArtworkLoader: ArtworkNetworkFileLoading {
    let first: Data
    let subsequent: Data
    private(set) var count = 0
    private var released: Set<Int> = []
    private var allReleased = false
    private var blocked: [Int: CheckedContinuation<Void, Never>] = [:]
    private var starts: [(Int, CheckedContinuation<Void, Never>)] = []

    init(first: Data, subsequent: Data) {
        self.first = first
        self.subsequent = subsequent
    }

    func load() async -> Data {
        count += 1
        let current = count
        let ready = starts.filter { $0.0 <= count }
        starts.removeAll { $0.0 <= count }
        ready.forEach { $0.1.resume() }
        if !allReleased, !released.contains(current) {
            await withCheckedContinuation { blocked[current] = $0 }
        }
        return current == 1 ? first : subsequent
    }

    func loadArtwork(_ reference: NetworkArtworkReference, maximumBytes: Int) async throws -> Data {
        await load()
    }

    func waitUntilStarted(_ expected: Int) async {
        if count >= expected { return }
        await withCheckedContinuation { starts.append((expected, $0)) }
    }

    func release(_ request: Int) {
        released.insert(request)
        blocked.removeValue(forKey: request)?.resume()
    }

    func releaseAll() {
        allReleased = true
        let waiters = Array(blocked.values)
        blocked.removeAll()
        waiters.forEach { $0.resume() }
    }
}
#endif
