import XCTest
import Dispatch
@testable import MetadataKit

// MARK: - Instrumented seams

/// Records the queue each filesystem call ran on and the order of operations, so
/// tests can prove I/O executes on the dedicated serial executor (not the actor
/// or caller executor). Optionally blocks `read` until released.
private final class InstrumentedFileIO: MetadataDiskCache.FileIO, @unchecked Sendable {
    private let lock = NSLock()
    private var eventsStorage: [String] = []
    private var onQueueStorage: [String: Bool] = [:]
    private var readCountStorage = 0
    private var writeCountStorage = 0
    private let readGate: DispatchSemaphore?
    private let onWrite: (@Sendable (Int) -> Void)?

    init(blockReadUntilSignaled: DispatchSemaphore? = nil, onWrite: (@Sendable (Int) -> Void)? = nil) {
        self.readGate = blockReadUntilSignaled
        self.onWrite = onWrite
    }

    var events: [String] { lock.withLock { eventsStorage } }
    var readCount: Int { lock.withLock { readCountStorage } }
    var writeCount: Int { lock.withLock { writeCountStorage } }
    func ranOnDedicatedQueue(_ op: String) -> Bool { lock.withLock { onQueueStorage[op] ?? false } }

    private func record(_ op: String) {
        let onQueue = DispatchQueue.getSpecific(key: MetadataCacheFileIO.queueMarker) == true
        lock.withLock {
            eventsStorage.append(op)
            onQueueStorage[op] = onQueue
        }
    }

    func removeSupersededCaches(in directory: URL, currentFileName: String, filePrefix: String) {
        record("cleanup")
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return }
        for file in files where file.lastPathComponent != currentFileName
            && file.lastPathComponent.hasPrefix(filePrefix)
            && file.pathExtension == "json" {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func read(from url: URL) -> Data? {
        record("read")
        lock.withLock { readCountStorage += 1 }
        readGate?.wait()
        return try? Data(contentsOf: url)
    }

    func write(_ data: Data, to url: URL) throws {
        record("write")
        lock.withLock { writeCountStorage += 1 }
        onWrite?(writeCount)
        try data.write(to: url, options: .atomic)
    }
}

/// Counts whole-map encodes/decodes to prove the encode count is bounded.
private final class CountingCoding: MetadataDiskCache.Coding, @unchecked Sendable {
    private let lock = NSLock()
    private var encodeCountStorage = 0
    private var decodeCountStorage = 0
    var encodeCount: Int { lock.withLock { encodeCountStorage } }
    var decodeCount: Int { lock.withLock { decodeCountStorage } }

    func decode(_ data: Data) -> [String: MetadataDiskCache.Entry]? {
        lock.withLock { decodeCountStorage += 1 }
        return try? JSONDecoder().decode([String: MetadataDiskCache.Entry].self, from: data)
    }

    func encode(_ entries: [String: MetadataDiskCache.Entry]) -> Data? {
        lock.withLock { encodeCountStorage += 1 }
        return try? JSONEncoder().encode(entries)
    }
}

/// An unrelated actor used to prove the cache's blocked I/O does not stall other
/// cooperative work.
private actor UnrelatedActor {
    private(set) var counter = 0
    func bump() { counter += 1 }
    func value() -> Int { counter }
}

final class MetadataDiskCacheConcurrencyTests: XCTestCase {

    private func tempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("plozz-diskcache-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cacheFileSize(in directory: URL) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey]
        )) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: - Off-actor serial execution

    func testFilesystemCallbacksRunOnDedicatedSerialQueue() async {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileIO = InstrumentedFileIO()
        let cache = MetadataDiskCache(directory: directory, maxBytes: 100_000, fileIO: fileIO, coding: CountingCoding())

        _ = await cache.cached("x")
        await cache.store(URL(string: "https://example.com/a.jpg"), for: "a")

        XCTAssertTrue(fileIO.ranOnDedicatedQueue("cleanup"), "cleanup must run on the dedicated I/O queue")
        XCTAssertTrue(fileIO.ranOnDedicatedQueue("read"), "read must run on the dedicated I/O queue")
        XCTAssertTrue(fileIO.ranOnDedicatedQueue("write"), "write must run on the dedicated I/O queue")
    }

    func testCleanupCompletesBeforeCurrentFileReadOnSameExecutor() async {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        try? Data("legacy".utf8).write(to: directory.appendingPathComponent("plozz-metadata-cache-v1.json"))
        try? Data("{}".utf8).write(to: directory.appendingPathComponent(MetadataDiskCache.cacheFileName))
        let fileIO = InstrumentedFileIO()
        let cache = MetadataDiskCache(directory: directory, maxBytes: 100_000, fileIO: fileIO, coding: CountingCoding())

        _ = await cache.cached("x")

        let events = fileIO.events
        let cleanupIndex = events.firstIndex(of: "cleanup")
        let readIndex = events.firstIndex(of: "read")
        XCTAssertNotNil(cleanupIndex)
        XCTAssertNotNil(readIndex)
        XCTAssertLessThan(cleanupIndex!, readIndex!, "cleanup must finish before the current-file read")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: directory.appendingPathComponent("plozz-metadata-cache-v1.json").path),
            "the superseded file must be deleted during cleanup"
        )
    }

    func testNoSynchronousIOInInit() {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        try? Data("legacy".utf8).write(to: directory.appendingPathComponent("plozz-metadata-cache-v1.json"))
        let fileIO = InstrumentedFileIO()
        _ = MetadataDiskCache(directory: directory, maxBytes: 100_000, fileIO: fileIO, coding: CountingCoding())

        // Construction alone must touch the filesystem seam zero times: cleanup is
        // deferred to the first load on the serial executor.
        XCTAssertTrue(fileIO.events.isEmpty, "init must perform no filesystem work; got \(fileIO.events)")
    }

    // MARK: - Blocked I/O + shared single load

    func testBlockedLoadIsSharedAndDoesNotStallUnrelatedActor() async {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        try? Data("{}".utf8).write(to: directory.appendingPathComponent(MetadataDiskCache.cacheFileName))
        let gate = DispatchSemaphore(value: 0)
        let fileIO = InstrumentedFileIO(blockReadUntilSignaled: gate)
        let cache = MetadataDiskCache(directory: directory, maxBytes: 100_000, fileIO: fileIO, coding: CountingCoding())

        // Two concurrent cache reads that both trigger the initial (blocked) load.
        let load1 = Task { await cache.cached("k1") }
        let load2 = Task { await cache.cached("k2") }

        // Wait until the (single) initial read has actually reached the blocked
        // filesystem call before making assertions.
        var spins = 0
        while fileIO.readCount == 0 && spins < 500 {
            try? await Task.sleep(nanoseconds: 2_000_000)
            spins += 1
        }
        XCTAssertEqual(fileIO.readCount, 1, "the initial load's read must be in-flight and shared")

        // While the load is parked on the I/O queue, an unrelated actor keeps making
        // progress — proving the actor executor is not blocked.
        let unrelated = UnrelatedActor()
        for _ in 0..<50 { await unrelated.bump() }
        let progressed = await unrelated.value()
        XCTAssertEqual(progressed, 50, "an unrelated actor must keep running while cache load is blocked")

        // The blocked initial load is shared: read must have been attempted exactly once.
        XCTAssertEqual(fileIO.readCount, 1, "concurrent callers must share ONE initial load, not read twice")

        gate.signal()
        _ = await load1.value
        _ = await load2.value
        XCTAssertEqual(fileIO.readCount, 1, "no extra read happens after the shared load completes")
    }

    // MARK: - Ordered writes

    func testLookupBurstSharesOneSnapshotWithAnAwaitedStore() async throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let io = InstrumentedFileIO()
        let coding = CountingCoding()
        let cache = MetadataDiskCache(directory: directory, fileIO: io, coding: coding)
        let url = try XCTUnwrap(URL(string: "https://example.test/a.jpg"))
        for i in 0..<24 {
            await cache.storeForLookup(url, for: "item-\(i)")
            let hit = await cache.cached("item-\(i)")
            XCTAssertEqual(hit ?? nil, url)
        }
        await cache.store(nil, for: "missing")
        XCTAssertEqual(coding.encodeCount, 1)
        XCTAssertEqual(io.writeCount, 1)
        let reopened = MetadataDiskCache(directory: directory)
        let last = await reopened.cached("item-23")
        let negative = await reopened.cached("missing")
        XCTAssertEqual(last ?? nil, url)
        XCTAssertTrue(negative != nil && negative! == nil)
    }

    func testLookupBurstReturnsDuringBlockedWriteAndReopensLatestAnswers() async throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let started = expectation(description: "First snapshot reached disk")
        let release = DispatchSemaphore(value: 0)
        let io = InstrumentedFileIO { write in
            guard write == 1 else { return }
            started.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
        }
        let cache = MetadataDiskCache(directory: directory, maxBytes: 8_192, fileIO: io, coding: CountingCoding())
        let url = try XCTUnwrap(URL(string: "https://example.test/a.jpg"))
        // The held snapshot evicts this key. Its eventual completion must not
        // evict the small replacement from the pending snapshot.
        let oversized = try XCTUnwrap(URL(string: "https://example.test/" + String(repeating: "a", count: 10_000)))
        await cache.storeForLookup(oversized, for: "updated")
        await fulfillment(of: [started], timeout: 2)
        await cache.storeForLookup(url, for: "updated")
        for i in 0..<24 { await cache.storeForLookup(nil, for: "miss-\(i)") }
        let warm = await cache.cached("updated")
        XCTAssertEqual(warm ?? nil, url)
        XCTAssertEqual(io.writeCount, 1)
        release.signal()
        await cache.flush()
        XCTAssertEqual(io.writeCount, 2)
        let reopened = MetadataDiskCache(directory: directory)
        let updated = await reopened.cached("updated")
        XCTAssertEqual(updated ?? nil, url)
        for i in 0..<24 {
            let miss = await reopened.cached("miss-\(i)")
            XCTAssertTrue(miss != nil && miss! == nil)
        }
    }

    func testEvictionMakesProgressDuringSuccessiveOverlappingLookups() async {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let started = (1...4).map { expectation(description: "Snapshot \($0) reached disk") }
        let release = DispatchSemaphore(value: 0)
        let io = InstrumentedFileIO { write in
            guard write <= started.count else { return }
            started[write - 1].fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
        }
        let cache = MetadataDiskCache(directory: directory, maxBytes: 2, fileIO: io, coding: CountingCoding())
        await cache.storeForLookup(nil, for: "miss-0")
        await fulfillment(of: [started[0]], timeout: 2)
        for i in 1..<started.count {
            await cache.storeForLookup(nil, for: "miss-\(i)")
            release.signal()
            await fulfillment(of: [started[i]], timeout: 2)
            let old = await cache.cached("miss-\(i - 1)")
            let new = await cache.cached("miss-\(i)")
            XCTAssertTrue(old == nil, "The preceding write must evict even while the next one is blocked")
            XCTAssertTrue(new != nil, "The preceding snapshot did not include this lookup")
        }
        release.signal()
        await cache.flush()
    }

    func testRaisedBudgetDiscardsPendingEvictions() async throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let started = expectation(description: "Snapshot under the old budget reached disk")
        let release = DispatchSemaphore(value: 0)
        let io = InstrumentedFileIO { write in
            guard write == 1 else { return }
            started.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
        }
        let cache = MetadataDiskCache(directory: directory, maxBytes: 2, fileIO: io, coding: CountingCoding())
        let url = try XCTUnwrap(URL(string: "https://example.test/keep.jpg"))
        await cache.storeForLookup(url, for: "keep")
        await fulfillment(of: [started], timeout: 2)
        let raised = Task { await cache.setMaxBytes(8_192) }
        let deadline = ContinuousClock.now + .seconds(2)
        while await cache.maxBytes != 8_192, ContinuousClock.now < deadline { await Task.yield() }
        let activeBudget = await cache.maxBytes
        XCTAssertEqual(activeBudget, 8_192)
        release.signal()
        await raised.value
        let hit = await cache.cached("keep")
        let reopened = await MetadataDiskCache(directory: directory).cached("keep")
        XCTAssertEqual(hit ?? nil, url)
        XCTAssertEqual(reopened ?? nil, url)
    }

    func testClearAndBudgetChangeOrderPendingLookupsOnDisk() async throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = MetadataDiskCache(directory: directory)
        for i in 0..<24 { await cache.storeForLookup(nil, for: "old-\(i)") }
        await cache.clear()
        let cleared = MetadataDiskCache(directory: directory)
        let old = await cleared.cached("old-23")
        XCTAssertTrue(old == nil)
        await cache.storeForLookup(nil, for: "survivor")
        let longURL = try XCTUnwrap(URL(string: "https://example.test/" + String(repeating: "a", count: 1000)))
        await cache.storeForLookup(longURL, for: "oversized")
        await cache.setMaxBytes(2)
        await cache.store(nil, for: "new")
        let reopened = MetadataDiskCache(directory: directory)
        for key in ["old-0", "survivor", "oversized", "new"] {
            let hit = await reopened.cached(key)
            XCTAssertTrue(hit == nil)
        }
    }

    func testFailedWriteHonorsBudgetInMemoryAndFlushRetriesAfterRecovery() async throws {
        let root = tempDir()
        let files = FileManager.default
        defer { try? files.removeItem(at: root) }
        let directory = root.appendingPathComponent("cache")
        let offline = root.appendingPathComponent("offline")
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        let io = InstrumentedFileIO()
        let cache = MetadataDiskCache(directory: directory, fileIO: io, coding: CountingCoding())
        await cache.store(nil, for: "miss")
        let writesBeforeFailure = io.writeCount

        try files.moveItem(at: directory, to: offline)
        await cache.setMaxBytes(2) // Only the empty JSON object fits.
        let miss = await cache.cached("miss")
        XCTAssertTrue(miss == nil, "Even a remembered negative must be evicted in memory")
        XCTAssertEqual(io.writeCount, writesBeforeFailure + 1)
        await cache.flush()
        XCTAssertEqual(io.writeCount, writesBeforeFailure + 2, "One attempt per flush while unavailable")

        try files.moveItem(at: offline, to: directory)
        await cache.flush()
        let data = try Data(contentsOf: directory.appendingPathComponent(MetadataDiskCache.cacheFileName))
        let entries = try JSONDecoder().decode([String: MetadataDiskCache.Entry].self, from: data)
        XCTAssertTrue(entries.isEmpty, "Recovery must replace the old snapshot without another mutation")
        await cache.flush()
        XCTAssertEqual(io.writeCount, writesBeforeFailure + 3, "A saved revision needs no further writes")
    }

    func testConcurrentStoresPersistNewestStateWithoutStaleOverwrite() async {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = MetadataDiskCache(directory: directory, maxBytes: 1_000_000)

        await withTaskGroup(of: Void.self) { group in
            for index in 0..<40 {
                group.addTask {
                    await cache.store(URL(string: "https://example.com/\(index).jpg"), for: "key-\(index)")
                }
            }
        }

        // Every mutation must survive on disk: a stale (lower-revision) completion
        // must never clobber newer state.
        let url = directory.appendingPathComponent(MetadataDiskCache.cacheFileName)
        let data = try? Data(contentsOf: url)
        XCTAssertNotNil(data)
        let decoded = (try? JSONDecoder().decode([String: MetadataDiskCache.Entry].self, from: data!)) ?? [:]
        XCTAssertEqual(decoded.count, 40, "all concurrent stores must be represented in the final file")
        for index in 0..<40 {
            XCTAssertNotNil(decoded["key-\(index)"], "key-\(index) was lost to a stale overwrite")
        }
    }

    // MARK: - TTL + reopen preserved

    func testPositiveNegativeTTLAndReopenBehaviorUnchanged() async {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = MetadataDiskCache(directory: directory, maxBytes: 1_000_000)
        await cache.store(URL(string: "https://example.com/poster.jpg"), for: "pos")
        await cache.store(nil, for: "neg")

        let pos = await cache.cached("pos")
        let neg = await cache.cached("neg")
        let miss = await cache.cached("absent")
        XCTAssertEqual(pos??.absoluteString, "https://example.com/poster.jpg")
        XCTAssertNotNil(neg, "a fresh negative is a remembered hit")
        XCTAssertEqual(neg!, URL?.none, "a negative resolves to .some(nil)")
        XCTAssertNil(miss, "an unknown key is a miss")

        // Reopen a fresh actor over the same directory: persisted entries reload.
        let reopened = MetadataDiskCache(directory: directory, maxBytes: 1_000_000)
        let reloadedPos = await reopened.cached("pos")
        XCTAssertEqual(reloadedPos??.absoluteString, "https://example.com/poster.jpg")

        // An already-expired entry is not returned and is dropped on load.
        let expiredDir = tempDir()
        defer { try? FileManager.default.removeItem(at: expiredDir) }
        let past = Date().addingTimeInterval(-10)
        let expiredEntry = ["stale": MetadataDiskCache.Entry(url: "https://example.com/x.jpg", expires: past)]
        let expiredData = try! JSONEncoder().encode(expiredEntry)
        try! expiredData.write(to: expiredDir.appendingPathComponent(MetadataDiskCache.cacheFileName))
        let expiredCache = MetadataDiskCache(directory: expiredDir, maxBytes: 1_000_000)
        let staleHit = await expiredCache.cached("stale")
        XCTAssertNil(staleHit, "an expired entry must be a miss")
    }

    // MARK: - Budget + bounded encodes

    func testOversizedStoresStayWithinBudgetKeepingNewestExpiring() async {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let maxBytes = 2_000
        let cache = MetadataDiskCache(directory: directory, maxBytes: maxBytes)
        for index in 0..<40 {
            let payload = String(repeating: "\(index)z", count: 60)
            await cache.store(URL(string: "https://example.com/\(index)/\(payload)")!, for: "key-\(index)")
        }
        XCTAssertLessThanOrEqual(cacheFileSize(in: directory), maxBytes, "pruning must keep the file within budget")

        // The most-recently stored (latest-expiring) key must survive eviction.
        let latest = await cache.cached("key-39")
        XCTAssertNotNil(latest, "newest-expiring entry must be retained by the eviction policy")
    }

    func testWholeMapEncodeCountIsBoundedRegardlessOfEntryCount() async throws {
        for count in [10, 1_000, 10_000] {
            let directory = tempDir()
            defer { try? FileManager.default.removeItem(at: directory) }

            // Seed a large file directly on disk.
            var seed: [String: MetadataDiskCache.Entry] = [:]
            let future = Date().addingTimeInterval(100_000)
            for index in 0..<count {
                seed["key-\(index)"] = MetadataDiskCache.Entry(url: "https://example.com/\(index).jpg", expires: future)
            }
            let seedData = try JSONEncoder().encode(seed)
            try seedData.write(to: directory.appendingPathComponent(MetadataDiskCache.cacheFileName))

            // Reader with a tiny budget: loading an oversized file triggers exactly
            // one prune, whose whole-map encodes must stay bounded (<= 3).
            let coding = CountingCoding()
            let reader = MetadataDiskCache(directory: directory, maxBytes: 3_000, fileIO: PassthroughFileIO(), coding: coding)
            _ = await reader.cached("key-0")

            XCTAssertLessThanOrEqual(
                coding.encodeCount, 3,
                "whole-map encodes must stay bounded (<=3) for \(count) entries, got \(coding.encodeCount)"
            )
            XCTAssertLessThanOrEqual(cacheFileSize(in: directory), 3_000, "reader must prune to its budget for \(count) entries")
        }
    }
}

/// Minimal real-filesystem FileIO used where a test needs default behavior but a
/// distinct instance from the production singleton.
private struct PassthroughFileIO: MetadataDiskCache.FileIO {
    func removeSupersededCaches(in directory: URL, currentFileName: String, filePrefix: String) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files where file.lastPathComponent != currentFileName
            && file.lastPathComponent.hasPrefix(filePrefix)
            && file.pathExtension == "json" {
            try? FileManager.default.removeItem(at: file)
        }
    }
    func read(from url: URL) -> Data? { try? Data(contentsOf: url) }
    func write(_ data: Data, to url: URL) { try? data.write(to: url, options: .atomic) }
}
