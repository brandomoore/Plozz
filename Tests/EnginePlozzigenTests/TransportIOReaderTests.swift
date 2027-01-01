#if canImport(AetherEngine)
import Foundation
import XCTest
import AetherEngine
import EngineTransport
@testable import EnginePlozzigen

private final class FakeTransportByteSource: TransportByteSource, @unchecked Sendable {
    enum FakeError: Error {
        case failed
    }

    private struct State {
        var closeCount = 0
        var shouldFailReads = false
    }

    let data: Data
    private let state = NSLock()
    private var storage = State()

    init(_ data: Data) {
        self.data = data
    }

    var byteSize: Int64 {
        Int64(data.count)
    }

    var closeCount: Int {
        state.withLock { storage.closeCount }
    }

    func failReads() {
        state.withLock { storage.shouldFailReads = true }
    }

    func resumeReads() {
        state.withLock { storage.shouldFailReads = false }
    }

    func read(at offset: Int64, length: Int) async throws -> Data {
        if state.withLock({ storage.shouldFailReads }) {
            throw FakeError.failed
        }
        guard offset >= 0, offset < data.count, length > 0 else { return Data() }
        let end = min(Int(offset) + length, data.count)
        return data.subdata(in: Int(offset)..<end)
    }

    func shutdown() async {
        state.withLock { storage.closeCount += 1 }
    }
}

private final class AsyncReadGate: @unchecked Sendable {
    private struct State {
        var isStarted = false
        var isOpen = false
        var startWaiters: [CheckedContinuation<Void, Never>] = []
        var openWaiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = NSLock()
    private var storage = State()

    func reachAndWait() async {
        let startWaiters = state.withLock { () -> [CheckedContinuation<Void, Never>] in
            storage.isStarted = true
            let waiters = storage.startWaiters
            storage.startWaiters.removeAll()
            return waiters
        }
        startWaiters.forEach { $0.resume() }

        await withCheckedContinuation { continuation in
            let resumeImmediately = state.withLock { () -> Bool in
                if storage.isOpen {
                    return true
                }
                storage.openWaiters.append(continuation)
                return false
            }
            if resumeImmediately {
                continuation.resume()
            }
        }
    }

    func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            let resumeImmediately = state.withLock { () -> Bool in
                if storage.isStarted {
                    return true
                }
                storage.startWaiters.append(continuation)
                return false
            }
            if resumeImmediately {
                continuation.resume()
            }
        }
    }

    func open() {
        let waiters = state.withLock { () -> [CheckedContinuation<Void, Never>] in
            storage.isOpen = true
            let waiters = storage.openWaiters
            storage.openWaiters.removeAll()
            return waiters
        }
        waiters.forEach { $0.resume() }
    }
}

private final class BlockingTransportByteSource: TransportByteSource, @unchecked Sendable {
    private let readGate = AsyncReadGate()
    private let state = NSLock()
    private var closeCountStorage = 0

    let byteSize: Int64 = 1
    let preferredReadSize: Int

    init(preferredReadSize: Int = 1024 * 1024) {
        self.preferredReadSize = preferredReadSize
    }

    var closeCount: Int {
        state.withLock { closeCountStorage }
    }

    func read(at offset: Int64, length: Int) async throws -> Data {
        await readGate.reachAndWait()
        return Data([42])
    }

    func shutdown() async {
        state.withLock { closeCountStorage += 1 }
    }

    func waitUntilReadStarts() async {
        await readGate.waitUntilStarted()
    }

    func finishRead() {
        readGate.open()
    }
}

private final class CountingTransportByteSource: TransportByteSource, @unchecked Sendable {
    let data: Data
    private let state = NSLock()
    private var reads: [(offset: Int64, length: Int)] = []

    init(_ data: Data) { self.data = data }

    var byteSize: Int64 { Int64(data.count) }

    var readCount: Int { state.withLock { reads.count } }
    var readLog: [(offset: Int64, length: Int)] { state.withLock { reads } }

    func read(at offset: Int64, length: Int) async throws -> Data {
        state.withLock { reads.append((offset, length)) }
        guard offset >= 0, offset < data.count, length > 0 else { return Data() }
        let end = min(Int(offset) + length, data.count)
        return data.subdata(in: Int(offset)..<end)
    }

    func shutdown() async {}
}

private final class SparseTransportByteSource: TransportByteSource, @unchecked Sendable {
    let byteSize: Int64 = 256 * 1024 * 1024
    let preferredReadSize: Int
    private let lock = NSLock()
    private var reads: [(offset: Int64, length: Int)] = []

    init(preferredReadSize: Int = 1024 * 1024) {
        self.preferredReadSize = preferredReadSize
    }

    var readLog: [(offset: Int64, length: Int)] { lock.withLock { reads } }

    func read(at offset: Int64, length: Int) async throws -> Data {
        lock.withLock { reads.append((offset, length)) }
        return Data(repeating: 42, count: min(length, Int(byteSize - offset)))
    }

    func shutdown() async {}
}

private final class PrefetchTransportByteSource: TransportByteSource, @unchecked Sendable {
    let byteSize: Int64 = 96 * 1024 * 1024
    let preferredReadSize = 32 * 1024 * 1024
    private let gate = AsyncReadGate()
    private let lock = NSLock()
    private var reads: [(offset: Int64, length: Int)] = []
    private var cancellations = 0
    let failsPrefetch: Bool

    init(failsPrefetch: Bool = false) { self.failsPrefetch = failsPrefetch }
    var readLog: [(offset: Int64, length: Int)] { lock.withLock { reads } }
    var cancelledReads: Int { lock.withLock { cancellations } }

    func read(at offset: Int64, length: Int) async throws -> Data {
        lock.withLock { reads.append((offset, length)) }
        if offset == 40 * 1024 * 1024 {
            await withTaskCancellationHandler {
                await gate.reachAndWait()
            } onCancel: {
                self.lock.withLock { self.cancellations += 1 }
            }
            try Task.checkCancellation()
            if failsPrefetch { throw FakeTransportByteSource.FakeError.failed }
        }
        var data = Data(repeating: UInt8(offset / (1024 * 1024) + 1), count: min(length, Int(byteSize - offset)))
        if offset == 40 * 1024 * 1024 {
            data.replaceSubrange(0..<256, with: (0..<256).map { UInt8($0) })
        }
        return data
    }

    func waitForPrefetch() async { await gate.waitUntilStarted() }
    func finishPrefetch() { gate.open() }
    func shutdown() async {}
}

private func read(_ reader: IOReader, count: Int) -> (result: Int32, data: Data) {
    var bytes = [UInt8](repeating: 0, count: count)
    let result = bytes.withUnsafeMutableBufferPointer {
        reader.read($0.baseAddress, size: Int32(count))
    }
    return (result, Data(bytes.prefix(Int(max(result, 0)))))
}

private final class CappedTransportByteSource: TransportByteSource, @unchecked Sendable {
    let data: Data
    let perReadCap: Int
    let preferredReadSize: Int
    private let state = NSLock()
    private var reads: [(offset: Int64, length: Int)] = []

    init(_ data: Data, perReadCap: Int, preferredReadSize: Int = 1024 * 1024) {
        self.data = data
        self.perReadCap = perReadCap
        self.preferredReadSize = preferredReadSize
    }

    var byteSize: Int64 { Int64(data.count) }
    var readCount: Int { state.withLock { reads.count } }

    func read(at offset: Int64, length: Int) async throws -> Data {
        let capped = min(length, perReadCap)
        state.withLock { reads.append((offset, capped)) }
        guard offset >= 0, offset < data.count, capped > 0 else { return Data() }
        let end = min(Int(offset) + capped, data.count)
        return data.subdata(in: Int(offset)..<end)
    }

    func shutdown() async {}
}

private final class PipelineTransportByteSource: TransportByteSource, @unchecked Sendable {
    enum Rejection: Error, Sendable { case validator, authentication, truncation }
    enum Response: Sendable { case normal, short(Int), empty, oversized, rejected(Rejection) }
    let byteSize: Int64
    let preferredReadSize = 32 * 1024 * 1024
    private let lock = NSLock()
    private var reads: [(offset: Int64, length: Int)] = []
    private var active = 0
    private var peak = 0
    private var shutdowns = 0
    private let gates: [Int64: AsyncReadGate]
    private let response: @Sendable (Int64) -> Response
    private let onStart: @Sendable (Int64) -> Void
    private let onFinish: @Sendable (Int64) -> Void

    init(
        byteSize: Int64 = 64 * 1024 * 1024,
        gates: [Int64: AsyncReadGate] = [:],
        response: @escaping @Sendable (Int64) -> Response = { _ in .normal },
        onStart: @escaping @Sendable (Int64) -> Void = { _ in },
        onFinish: @escaping @Sendable (Int64) -> Void = { _ in }
    ) {
        self.byteSize = byteSize
        self.gates = gates
        self.response = response
        self.onStart = onStart
        self.onFinish = onFinish
    }

    var readLog: [(offset: Int64, length: Int)] { lock.withLock { reads } }
    var peakActive: Int { lock.withLock { peak } }
    var shutdownCount: Int { lock.withLock { shutdowns } }

    static func bytes(at offset: Int64, count: Int) -> Data {
        var data = Data(count: count)
        data.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var index = 0
            while index < count {
                let position = offset + Int64(index)
                let end = min(count, index + 1024 - Int(position % 1024))
                bytes.baseAddress!.advanced(by: index).update(
                    repeating: UInt8((position / 1024) % 251), count: end - index
                )
                index = end
            }
        }
        return data
    }

    func read(at offset: Int64, length: Int) async throws -> Data {
        let firstAtOffset = lock.withLock {
            let first = !reads.contains { $0.offset == offset }
            reads.append((offset, length))
            active += 1
            peak = max(peak, active)
            return first
        }
        if firstAtOffset { onStart(offset) }
        defer {
            lock.withLock { active -= 1 }
            onFinish(offset)
        }
        if let gate = gates[offset] { await gate.reachAndWait() }
        switch response(offset) {
        case .rejected(let error): throw error
        case .empty: return Data()
        case .oversized: return Self.bytes(at: offset, count: length + 1)
        case .short(let cap): return Self.bytes(at: offset, count: min(length, cap, Int(byteSize - offset)))
        case .normal: return Self.bytes(at: offset, count: min(length, Int(byteSize - offset)))
        }
    }

    func finishReads() { gates.values.forEach { $0.open() } }
    func shutdown() async { lock.withLock { shutdowns += 1 } }
}

private final class PipelineReadResult: @unchecked Sendable {
    private let lock = NSLock()
    private var value: (result: Int32, data: Data)?
    var result: (result: Int32, data: Data)? { lock.withLock { value } }
    func store(_ result: (result: Int32, data: Data)) { lock.withLock { value = result } }
}

final class TransportIOReaderRangePipelineTests: XCTestCase {
    private let mib = 1024 * 1024
    private let enabledEnvironment = ["PLOZZ_WEBDAV_RANGE_PIPELINE": "1"]

    func testPipelineRequiresHTTPTransportAndOnlyDebugCanDisableIt() async {
        let schemes: [String?] = [nil, "http", "https", "HTTP", "smb", "nfs", "sftp", "ftp", "file", "webdav"]
        for scheme in schemes {
            for flag in [nil, "1", "true", "0"] as [String?] {
                for prepared in [false, true] {
                    for disc in [false, true] {
                        let source = SparseTransportByteSource(preferredReadSize: 32 * mib)
                        let environment = flag.map { ["PLOZZ_WEBDAV_RANGE_PIPELINE": $0] } ?? [:]
                        let reader = TransportIOReader(
                            source: source, readAheadWindow: 4 * mib, usesPreparedSource: prepared,
                            discImageProbeEnabled: disc, transportScheme: scheme, environment: environment
                        )
                        #if DEBUG
                        let expected = ["http", "https"].contains(scheme?.lowercased() ?? "") && flag != "0"
                        #else
                        let expected = ["http", "https"].contains(scheme?.lowercased() ?? "")
                        #endif
                        XCTAssertEqual(reader.usesRangePipeline, expected)
                        reader.close()
                        await reader.waitForFinalShutdown()
                    }
                }
            }
        }
    }

    func testDisabledAndNonHTTPPoliciesKeepOriginalRequestSizes() async {
        var schemes = ["smb"]
        #if DEBUG
        schemes.append("https")
        #endif
        for scheme in schemes {
            let source = SparseTransportByteSource(preferredReadSize: 32 * mib)
            let reader = TransportIOReader(
                source: source, readAheadWindow: 4 * mib, transportScheme: scheme,
                environment: ["PLOZZ_WEBDAV_RANGE_PIPELINE": "0"]
            )
            XCTAssertEqual(read(reader, count: 12 * mib).result, Int32(12 * mib))
            reader.close()
            await reader.waitForFinalShutdown()
            XCTAssertEqual(source.readLog.map(\.length), [12 * mib])
        }
        #if !DEBUG
        let source = SparseTransportByteSource(preferredReadSize: 32 * mib)
        let reader = TransportIOReader(
            source: source, readAheadWindow: 4 * mib, transportScheme: "https",
            environment: ["PLOZZ_WEBDAV_RANGE_PIPELINE": "0"]
        )
        XCTAssertEqual(read(reader, count: 12 * mib).result, Int32(8 * mib))
        reader.close()
        await reader.waitForFinalShutdown()
        XCTAssertTrue(source.readLog.allSatisfy { $0.length <= 8 * mib })
        #endif
    }

    private func makeReader(
        _ source: any TransportByteSource, prepared: Bool = false, disc: Bool = false
    ) -> TransportIOReader {
        TransportIOReader(
            source: source, readAheadWindow: 4 * mib, usesPreparedSource: prepared,
            discImageProbeEnabled: disc, transportScheme: "https", environment: enabledEnvironment
        )
    }

    private func waitForCapacityWaiter(_ reader: TransportIOReader) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while (reader.rangePipelineStatistics?.waitingReaders ?? 0) == 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertGreaterThan(reader.rangePipelineStatistics?.waitingReaders ?? 0, 0)
    }

    func testBlockedSuccessorDoesNotHoldFirstValidatedBytes() async {
        let successor = AsyncReadGate()
        let successorStarted = expectation(description: "successor started")
        let firstReturned = expectation(description: "first complete response returned")
        let source = PipelineTransportByteSource(
            gates: [Int64(mib): successor],
            onStart: { if $0 == 1_048_576 { successorStarted.fulfill() } }
        )
        let reader = makeReader(source)
        defer { reader.close(); source.finishReads() }
        let result = PipelineReadResult()
        let first = Task.detached {
            let value = read(reader, count: 1_048_576)
            result.store(value)
            firstReturned.fulfill()
        }
        await fulfillment(of: [successorStarted, firstReturned], timeout: 2)
        XCTAssertEqual(result.result?.result, Int32(mib))
        XCTAssertEqual(result.result?.data, PipelineTransportByteSource.bytes(at: 0, count: mib))
        XCTAssertEqual(source.readLog.count, 2)
        source.finishReads()
        await first.value
        reader.close()
        await reader.waitForFinalShutdown()
    }

    func testSuccessorMayFinishFirstButCannotChangeByteOrder() async {
        let firstGate = AsyncReadGate()
        let firstStarted = expectation(description: "first response blocked")
        let successorFinished = expectation(description: "successor completed")
        let source = PipelineTransportByteSource(
            gates: [0: firstGate],
            onStart: { if $0 == 0 { firstStarted.fulfill() } },
            onFinish: { if $0 == 1_048_576 { successorFinished.fulfill() } }
        )
        let reader = makeReader(source)
        defer { reader.close(); source.finishReads() }
        let result = PipelineReadResult()
        let first = Task.detached { result.store(read(reader, count: 1_048_576)) }
        await fulfillment(of: [firstStarted, successorFinished], timeout: 2)
        XCTAssertNil(result.result, "The later range cannot satisfy the earlier offset")
        source.finishReads()
        await first.value
        XCTAssertEqual(result.result?.data, PipelineTransportByteSource.bytes(at: 0, count: mib))
        XCTAssertEqual(read(reader, count: 257).data, PipelineTransportByteSource.bytes(at: Int64(mib), count: 257))
        XCTAssertEqual(source.readLog.filter { $0.offset == Int64(mib) }.count, 1)
        reader.close()
        await reader.waitForFinalShutdown()
    }

    func testRejectedOversizedAndPrematureEmptyResponsesExposeNoBytesOrRetries() async {
        let failures: [PipelineTransportByteSource.Response] = [
            .rejected(.validator), .rejected(.authentication), .rejected(.truncation), .oversized, .empty
        ]
        for failure in failures {
            let source = PipelineTransportByteSource(response: { _ in failure })
            let reader = makeReader(source)
            for _ in 0..<2 {
                let result = read(reader, count: 32)
                XCTAssertEqual(result.result, -1)
                XCTAssertTrue(result.data.isEmpty)
            }
            XCTAssertEqual(reader.seek(offset: 0, whence: SEEK_SET), 0)
            XCTAssertEqual(read(reader, count: 1).result, -1)
            XCTAssertEqual(source.readLog.count, 1)
            reader.close()
            await reader.waitForFinalShutdown()
        }
    }

    func testSpeculativeFailureIsTerminalRatherThanAReadRetry() async {
        let gate = AsyncReadGate()
        let failed = expectation(description: "speculative rejection returned")
        let source = PipelineTransportByteSource(
            gates: [Int64(mib): gate],
            response: { $0 == 1_048_576 ? .rejected(.truncation) : .normal },
            onFinish: { if $0 == 1_048_576 { failed.fulfill() } }
        )
        let reader = makeReader(source)
        defer { reader.close(); source.finishReads() }
        XCTAssertEqual(read(reader, count: mib).result, Int32(mib))
        source.finishReads()
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertEqual(read(reader, count: 32).result, -1)
        XCTAssertEqual(read(reader, count: 32).result, -1)
        XCTAssertEqual(source.readLog.filter { $0.offset == Int64(mib) }.count, 1)
        XCTAssertEqual(reader.playbackEvidence.offset, Int64(mib))
        XCTAssertEqual(reader.playbackEvidence.stage, .read)
        XCTAssertEqual(reader.playbackEvidence.deliveredBytes, true)
        reader.close()
        await reader.waitForFinalShutdown()
    }

    func testPositiveShortBoundariesReturnImmediatelyForColdAndPreparedSources() async {
        for prepared in [false, true] {
            let source = PipelineTransportByteSource(byteSize: 4096, response: { _ in .short(1000) })
            let reader = makeReader(source, prepared: prepared)
            XCTAssertEqual(read(reader, count: 256).data, PipelineTransportByteSource.bytes(at: 0, count: 256))
            XCTAssertEqual(source.readLog.count, 1)
            XCTAssertEqual(read(reader, count: 4096).result, 744)
            XCTAssertEqual(source.readLog.count, 1)
            XCTAssertEqual(read(reader, count: 4096).data, PipelineTransportByteSource.bytes(at: 1000, count: 1000))
            XCTAssertEqual(source.readLog.count, 2)
            XCTAssertEqual(read(reader, count: 4096).result, 1000)
            XCTAssertEqual(read(reader, count: 4096).result, 1000)
            XCTAssertEqual(read(reader, count: 4096).result, 96)
            XCTAssertEqual(read(reader, count: 1).result, 0)
            XCTAssertEqual(source.readLog.count, 5)
            reader.close()
            await reader.waitForFinalShutdown()
        }
    }

    func testShortBoundaryBeforeQueuedSuccessorFillsGapWithoutOverlap() async {
        let gate = AsyncReadGate()
        let source = PipelineTransportByteSource(
            gates: [Int64(mib): gate],
            response: { $0 == 0 ? .short(524_288) : .normal }
        )
        let reader = makeReader(source, prepared: true)
        defer { reader.close(); source.finishReads() }
        XCTAssertEqual(read(reader, count: mib).data, PipelineTransportByteSource.bytes(at: 0, count: mib / 2))
        XCTAssertEqual(read(reader, count: mib).data, PipelineTransportByteSource.bytes(at: Int64(mib / 2), count: mib / 2))
        let gap = source.readLog.first { $0.offset == Int64(mib / 2) }
        XCTAssertEqual(gap?.length, mib / 2)
        source.finishReads()
        XCTAssertEqual(read(reader, count: 31).data, PipelineTransportByteSource.bytes(at: Int64(mib), count: 31))
        XCTAssertEqual(source.readLog.filter { $0.offset == Int64(mib) }.count, 1)
        reader.close()
        await reader.waitForFinalShutdown()
    }

    func testCancellationWakesConsumerBeforeResponsesDrainAndRejectsLateBytes() async {
        let firstGate = AsyncReadGate()
        let secondGate = AsyncReadGate()
        let bothStarted = expectation(description: "two responses outstanding")
        bothStarted.expectedFulfillmentCount = 2
        let cancelled = expectation(description: "consumer woke on cancellation")
        let source = PipelineTransportByteSource(
            gates: [0: firstGate, Int64(mib): secondGate],
            onStart: { if $0 == 0 || $0 == 1_048_576 { bothStarted.fulfill() } }
        )
        let reader = makeReader(source)
        defer { reader.close(); source.finishReads() }
        let result = PipelineReadResult()
        let task = Task.detached {
            result.store(read(reader, count: 1_048_576))
            cancelled.fulfill()
        }
        await fulfillment(of: [bothStarted], timeout: 2)
        reader.cancel()
        await fulfillment(of: [cancelled], timeout: 2)
        XCTAssertEqual(result.result?.result, -1)
        XCTAssertEqual(reader.seek(offset: 0, whence: SEEK_CUR), 0)
        XCTAssertEqual(reader.rangePipelineStatistics?.slots, 2, "Cancelled responses still own capacity")
        source.finishReads()
        await task.value
        reader.close()
        await reader.waitForFinalShutdown()
        XCTAssertEqual(source.shutdownCount, 1)
    }

    func testSeekRejectsOldEpochWithoutOversubscribingCancelledResponses() async {
        let bothStarted = expectation(description: "old epoch responses")
        bothStarted.expectedFulfillmentCount = 2
        let oldReturned = expectation(description: "old read invalidated")
        let source = PipelineTransportByteSource(
            gates: [0: AsyncReadGate(), Int64(mib): AsyncReadGate()],
            onStart: { if $0 == 0 || $0 == 1_048_576 { bothStarted.fulfill() } }
        )
        let reader = makeReader(source)
        defer { reader.close(); source.finishReads() }
        let oldResult = PipelineReadResult()
        let oldRead = Task.detached {
            oldResult.store(read(reader, count: 1_048_576))
            oldReturned.fulfill()
        }
        await fulfillment(of: [bothStarted], timeout: 2)
        XCTAssertEqual(reader.seek(offset: 32 * Int64(mib), whence: SEEK_SET), 32 * Int64(mib))
        await fulfillment(of: [oldReturned], timeout: 2)
        XCTAssertEqual(oldResult.result?.result, -1)
        let newRead = Task.detached { read(reader, count: 257) }
        await waitForCapacityWaiter(reader)
        XCTAssertEqual(reader.rangePipelineStatistics?.slots, 2)
        XCTAssertEqual(source.readLog.count, 2, "Cancelled responses must finish before new admission")
        source.finishReads()
        await oldRead.value
        let newResult = await newRead.value
        XCTAssertEqual(newResult.data, PipelineTransportByteSource.bytes(at: 32 * Int64(mib), count: 257))
        XCTAssertEqual(reader.seek(offset: 0, whence: SEEK_CUR), 32 * Int64(mib) + 257)
        XCTAssertLessThanOrEqual(source.peakActive, 2)
        reader.close()
        await reader.waitForFinalShutdown()
    }

    func testCloneTreeSharesResponseAndMemoryLimitsAndKeepsCursorOwnership() async throws {
        let started = expectation(description: "full shared window budget")
        started.expectedFulfillmentCount = 2
        let source = PipelineTransportByteSource(
            gates: [0: AsyncReadGate(), 8 * Int64(mib): AsyncReadGate()],
            onStart: { if $0 == 0 || $0 == 8_388_608 { started.fulfill() } }
        )
        let reader = makeReader(source)
        let clone = try XCTUnwrap(reader.makeIndependentReader() as? TransportIOReader)
        let descendant = try XCTUnwrap(clone.makeIndependentReader() as? TransportIOReader)
        defer { reader.closeAllReaders(); source.finishReads() }
        XCTAssertTrue(clone.usesRangePipeline)
        XCTAssertTrue(descendant.usesRangePipeline)
        let originalRead = Task.detached { read(reader, count: 8_388_608) }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(clone.rangePipelineStatistics?.reservedBytes, 16 * mib)
        XCTAssertEqual(descendant.rangePipelineStatistics?.peakActiveRequests, 2)
        XCTAssertEqual(clone.seek(offset: 32 * Int64(mib), whence: SEEK_SET), 32 * Int64(mib))
        let cloneRead = Task.detached { read(clone, count: 257) }
        await waitForCapacityWaiter(clone)
        XCTAssertEqual(source.readLog.count, 2, "Clones share, rather than multiply, response admission")
        source.finishReads()
        let first = await originalRead.value
        let cloned = await cloneRead.value
        XCTAssertEqual(first.result, 8_388_608)
        XCTAssertEqual(cloned.data, PipelineTransportByteSource.bytes(at: 32 * Int64(mib), count: 257))
        XCTAssertEqual(descendant.seek(offset: 0, whence: SEEK_CUR), 0)
        XCTAssertLessThanOrEqual(source.peakActive, 2)
        XCTAssertLessThanOrEqual(try XCTUnwrap(reader.rangePipelineStatistics).peakReservedBytes, 16 * mib)
        reader.close()
        XCTAssertEqual(source.shutdownCount, 0, "Closing one cursor must not close its clones")
        XCTAssertEqual(read(descendant, count: 31).data, PipelineTransportByteSource.bytes(at: 0, count: 31))
        reader.closeAllReaders()
        await reader.waitForFinalShutdown()
        XCTAssertEqual(source.shutdownCount, 1)
        XCTAssertEqual(read(clone, count: 1).result, -1)
        XCTAssertEqual(read(descendant, count: 1).result, -1)
    }

    func testSmallProbeRetentionHasOneBoundAcrossClonesAndSeeks() async throws {
        let source = PipelineTransportByteSource()
        let reader = makeReader(source, disc: true)
        let clone = try XCTUnwrap(reader.makeIndependentReader() as? TransportIOReader)
        defer { reader.closeAllReaders() }
        for index in 0..<12 {
            let candidate = index.isMultiple(of: 2) ? reader : clone
            XCTAssertEqual(candidate.seek(offset: Int64(index * mib), whence: SEEK_SET), Int64(index * mib))
            XCTAssertEqual(read(candidate, count: 256 * 1024).result, 256 * 1024)
        }
        let stats = try XCTUnwrap(reader.rangePipelineStatistics)
        XCTAssertLessThanOrEqual(stats.probeBytes, 2 * mib)
        XCTAssertLessThanOrEqual(stats.slots, 2)
        XCTAssertLessThanOrEqual(stats.reservedBytes, 16 * mib)
        XCTAssertEqual(stats.peakActiveRequests, 1, "Scattered probes must not speculate")
        reader.closeAllReaders()
        await reader.waitForFinalShutdown()
    }

    func testCloseAllWakesEachCursorButWaitsForOutstandingResponsesToDrain() async throws {
        let started = expectation(description: "both independent cursors started")
        started.expectedFulfillmentCount = 2
        let returned = expectation(description: "both reads stopped")
        returned.expectedFulfillmentCount = 2
        let source = PipelineTransportByteSource(
            gates: [0: AsyncReadGate(), 8 * Int64(mib): AsyncReadGate()],
            onStart: { if $0 == 0 || $0 == 8_388_608 { started.fulfill() } }
        )
        let reader = makeReader(source)
        let clone = try XCTUnwrap(reader.makeIndependentReader())
        defer { reader.closeAllReaders(); source.finishReads() }
        XCTAssertEqual(clone.seek(offset: 8 * Int64(mib), whence: SEEK_SET), 8 * Int64(mib))
        let first = Task.detached {
            let result = read(reader, count: 32)
            returned.fulfill()
            return result
        }
        let second = Task.detached {
            let result = read(clone, count: 32)
            returned.fulfill()
            return result
        }
        await fulfillment(of: [started], timeout: 2)
        reader.closeAllReaders()
        await fulfillment(of: [returned], timeout: 2)
        XCTAssertEqual(source.shutdownCount, 0)
        XCTAssertNil(clone.makeIndependentReader())
        source.finishReads()
        let firstResult = await first.value
        let secondResult = await second.value
        XCTAssertEqual(firstResult.result, -1)
        XCTAssertEqual(secondResult.result, -1)
        await reader.waitForFinalShutdown()
        XCTAssertEqual(source.shutdownCount, 1)
        XCTAssertLessThanOrEqual(source.peakActive, 2)
    }

    func testCachedSeeksEOFSizeAndOverflowKeepTheCursorContract() async {
        let source = PipelineTransportByteSource(byteSize: 4096)
        let reader = makeReader(source)
        XCTAssertEqual(read(reader, count: 32).data, PipelineTransportByteSource.bytes(at: 0, count: 32))
        XCTAssertEqual(reader.seek(offset: 1027, whence: SEEK_SET), 1027)
        XCTAssertEqual(read(reader, count: 17).data, PipelineTransportByteSource.bytes(at: 1027, count: 17))
        XCTAssertEqual(reader.seek(offset: 0, whence: 65_536), 4096)
        XCTAssertEqual(reader.seek(offset: 0, whence: SEEK_CUR), 1044)
        XCTAssertEqual(reader.seek(offset: -16, whence: SEEK_END), 4080)
        XCTAssertEqual(read(reader, count: 32).data, PipelineTransportByteSource.bytes(at: 4080, count: 16))
        XCTAssertEqual(read(reader, count: 1).result, 0)
        XCTAssertEqual(source.readLog.count, 1)
        XCTAssertEqual(reader.seek(offset: Int64.max, whence: SEEK_SET), Int64.max)
        XCTAssertEqual(reader.seek(offset: 1, whence: SEEK_CUR), -1)
        XCTAssertEqual(reader.seek(offset: -1, whence: SEEK_SET), -1)
        XCTAssertEqual(reader.seek(offset: 0, whence: SEEK_CUR), Int64.max)
        XCTAssertEqual(read(reader, count: 1).result, 0)
        reader.close()
        await reader.waitForFinalShutdown()
    }
}

final class TransportIOReaderReadAheadTests: XCTestCase {
    private func reachReadAhead(_ reader: TransportIOReader) {
        XCTAssertEqual(read(reader, count: 8 * 1024 * 1024).result, 8 * 1024 * 1024)
        XCTAssertEqual(read(reader, count: 8 * 1024 * 1024).result, 8 * 1024 * 1024)
        XCTAssertEqual(read(reader, count: 8 * 1024 * 1024).result, 8 * 1024 * 1024)
    }

    func testReadAheadOverlapsConsumptionWithoutFetchingASecondFutureWindow() async {
        let source = PrefetchTransportByteSource()
        let reader = TransportIOReader(source: source)
        reachReadAhead(reader)
        await source.waitForPrefetch()
        XCTAssertEqual(source.readLog.map(\.offset), [0, 8 * 1024 * 1024, 40 * 1024 * 1024])
        for _ in 0..<16 {
            XCTAssertEqual(read(reader, count: 1024 * 1024).data, Data(repeating: 9, count: 1024 * 1024))
        }
        XCTAssertEqual(source.readLog.count, 3, "Only one future window may be outstanding")
        source.finishPrefetch()
        XCTAssertEqual(read(reader, count: 16).data, Data((0..<16).map { UInt8($0) }))
        XCTAssertEqual(source.readLog.count, 3, "The demand read must adopt, not duplicate, the prefetch")
        reader.close()
        await reader.waitForFinalShutdown()
    }

    func testSeekOutsideBothWindowsCancelsReadAheadAndPreservesCachedBytes() async {
        let source = PrefetchTransportByteSource()
        let reader = TransportIOReader(source: source)
        reachReadAhead(reader)
        await source.waitForPrefetch()
        XCTAssertEqual(reader.seek(offset: 80 * 1024 * 1024, whence: SEEK_SET), 80 * 1024 * 1024)
        XCTAssertEqual(reader.seek(offset: 8 * 1024 * 1024, whence: SEEK_SET), 8 * 1024 * 1024)
        source.finishPrefetch()
        XCTAssertEqual(read(reader, count: 16).data, Data(repeating: 9, count: 16))
        XCTAssertEqual(source.readLog.count, 3)
        reader.close()
        await reader.waitForFinalShutdown()
        XCTAssertEqual(source.cancelledReads, 1)
    }

    func testCachedForwardAndBackwardSeeksKeepUsefulReadAhead() async {
        let source = PrefetchTransportByteSource()
        let reader = TransportIOReader(source: source)
        reachReadAhead(reader)
        await source.waitForPrefetch()
        for offsetMiB in [25, 23, 30, 8, 39] {
            let offset = Int64(offsetMiB * 1024 * 1024)
            XCTAssertEqual(reader.seek(offset: offset, whence: SEEK_SET), offset)
            XCTAssertEqual(read(reader, count: 16).data, Data(repeating: 9, count: 16))
        }
        XCTAssertEqual(source.cancelledReads, 0)
        XCTAssertEqual(source.readLog.count, 3)
        source.finishPrefetch()
        XCTAssertEqual(reader.seek(offset: 40 * 1024 * 1024, whence: SEEK_SET), 40 * 1024 * 1024)
        XCTAssertEqual(read(reader, count: 16).data, Data((0..<16).map { UInt8($0) }))
        XCTAssertEqual(source.readLog.count, 3)
        reader.close()
        await reader.waitForFinalShutdown()
    }

    func testCachedSeeksDoNotRetryAFailedFutureWindow() async {
        let source = PrefetchTransportByteSource(failsPrefetch: true)
        let reader = TransportIOReader(source: source)
        reachReadAhead(reader)
        await source.waitForPrefetch()
        source.finishPrefetch()
        for offsetMiB in [25, 8, 30] {
            let offset = Int64(offsetMiB * 1024 * 1024)
            XCTAssertEqual(reader.seek(offset: offset, whence: SEEK_SET), offset)
            XCTAssertEqual(read(reader, count: 16).data, Data(repeating: 9, count: 16))
        }
        XCTAssertEqual(reader.seek(offset: 40 * 1024 * 1024, whence: SEEK_SET), 40 * 1024 * 1024)
        XCTAssertEqual(read(reader, count: 1).result, -1)
        XCTAssertEqual(source.readLog.count, 3)
        reader.close()
        await reader.waitForFinalShutdown()
    }

    func testExplicitCancellationStillCancelsReadAheadInsideTheCachedWindow() async {
        let source = PrefetchTransportByteSource()
        let reader = TransportIOReader(source: source)
        reachReadAhead(reader)
        await source.waitForPrefetch()
        reader.cancel()
        source.finishPrefetch()
        reader.close()
        await reader.waitForFinalShutdown()
        XCTAssertEqual(source.cancelledReads, 1)
    }

    func testSeekIntoReadAheadUsesCorrectOffsetWithoutDuplicatingTheRequest() async {
        let source = PrefetchTransportByteSource()
        let reader = TransportIOReader(source: source)
        reachReadAhead(reader)
        await source.waitForPrefetch()
        source.finishPrefetch()
        let offset: Int64 = 40 * 1024 * 1024 + 123
        XCTAssertEqual(reader.seek(offset: offset, whence: SEEK_SET), offset)
        XCTAssertEqual(read(reader, count: 17).data, Data((123..<140).map { UInt8($0) }))
        XCTAssertEqual(reader.seek(offset: 0, whence: SEEK_CUR), offset + 17)
        XCTAssertEqual(source.readLog.count, 3)
        reader.close()
        await reader.waitForFinalShutdown()
    }

    func testFailedReadAheadIsNotSilentlyRetriedOrReturnedAsEOF() async {
        let source = PrefetchTransportByteSource(failsPrefetch: true)
        let reader = TransportIOReader(source: source)
        reachReadAhead(reader)
        await source.waitForPrefetch()
        source.finishPrefetch()
        XCTAssertEqual(reader.seek(offset: 40 * 1024 * 1024, whence: SEEK_SET), 40 * 1024 * 1024)
        XCTAssertEqual(read(reader, count: 1).result, -1)
        XCTAssertEqual(read(reader, count: 1).result, -1)
        XCTAssertEqual(source.readLog.count, 3)
        reader.close()
        await reader.waitForFinalShutdown()
    }

    func testCloseCancelsPendingReadAheadAndDrainsItsSource() async {
        let source = PrefetchTransportByteSource()
        let reader = TransportIOReader(source: source)
        reachReadAhead(reader)
        await source.waitForPrefetch()
        reader.close()
        source.finishPrefetch()
        await reader.waitForFinalShutdown()
        XCTAssertEqual(source.cancelledReads, 1)
        XCTAssertEqual(read(reader, count: 1).result, -1)
        XCTAssertEqual(source.readLog.count, 3)
    }

    func testSparseProbeCachePreservesOffsetsPartialReadsAndCloneIndependence() throws {
        let payload = Data((0..<(512 * 1024)).map { UInt8($0 % 251) })
        let source = CappedTransportByteSource(
            payload, perReadCap: 64 * 1024, preferredReadSize: 32 * 1024 * 1024
        )
        let reader = TransportIOReader(source: source)
        defer { reader.close() }
        XCTAssertEqual(read(reader, count: 16).data, payload.prefix(16))
        XCTAssertEqual(reader.seek(offset: 256 * 1024, whence: SEEK_SET), 256 * 1024)
        XCTAssertEqual(read(reader, count: 16).data, payload.subdata(in: (256 * 1024)..<(256 * 1024 + 16)))
        XCTAssertEqual(reader.seek(offset: 8, whence: SEEK_SET), 8)
        XCTAssertEqual(read(reader, count: 16).data, payload.subdata(in: 8..<24))
        XCTAssertEqual(source.readCount, 2)
        XCTAssertEqual(reader.seek(offset: 65_530, whence: SEEK_SET), 65_530)
        XCTAssertEqual(read(reader, count: 16).data, payload.subdata(in: 65_530..<65_536))
        XCTAssertEqual(read(reader, count: 10).data, payload.subdata(in: 65_536..<65_546))
        XCTAssertEqual(source.readCount, 3)
        let clone = try XCTUnwrap(reader.makeIndependentReader())
        defer { clone.close() }
        XCTAssertEqual(read(clone, count: 16).data, payload.prefix(16))
        XCTAssertEqual(source.readCount, 4, "A clone starts with an independent empty cache")
    }

    func testSparseProbeCacheEvictsLeastRecentlyUsedBeyondEightWindows() {
        let source = SparseTransportByteSource(preferredReadSize: 32 * 1024 * 1024)
        let reader = TransportIOReader(source: source)
        defer { reader.close() }
        for index in 0..<8 {
            let offset = Int64(index * 128 * 1024)
            XCTAssertEqual(reader.seek(offset: offset, whence: SEEK_SET), offset)
            XCTAssertEqual(read(reader, count: 2).data, Data([42, 42]))
        }
        for index in [0, 8, 0, 1] {
            let offset = Int64(index * 128 * 1024)
            XCTAssertEqual(reader.seek(offset: offset, whence: SEEK_SET), offset)
            XCTAssertEqual(read(reader, count: 2).result, 2)
        }
        XCTAssertEqual(source.readLog.count, 10)
        XCTAssertEqual(source.readLog.last?.offset, 128 * 1024, "Window one, not recently used window zero, was evicted")
        XCTAssertTrue(source.readLog.allSatisfy { $0.length == 64 * 1024 })
    }

    func testDiscDirectoryReplayRetainsGrownProbeWindows() {
        let source = SparseTransportByteSource(preferredReadSize: 32 * 1024 * 1024)
        let reader = TransportIOReader(source: source)
        defer { reader.close() }
        let offsets: [Int64] = [
            524_288, 589_824, 950_272, 94_558_208, 1_015_808, 94_623_744,
            1_081_344, 94_689_280, 94_754_816, 659_456, 1_310_720,
            735_232, 911_360, 41_529_344
        ]
        for offset in offsets {
            XCTAssertEqual(reader.seek(offset: offset, whence: SEEK_SET), offset)
            XCTAssertEqual(read(reader, count: 2).data, Data([42, 42]))
        }
        XCTAssertEqual(source.readLog.map(\.offset), offsets.filter { $0 != 659_456 && $0 != 735_232 })
        XCTAssertEqual(source.readLog.filter { $0.length == 256 * 1024 }.count, 2)
    }

    func testDiscLargerProbeCachePreservesBytesAndCloneIndependence() throws {
        let payload = Data((0..<(1024 * 1024)).map { UInt8($0 % 251) })
        let source = CappedTransportByteSource(
            payload, perReadCap: 32 * 1024 * 1024, preferredReadSize: 32 * 1024 * 1024
        )
        let reader = TransportIOReader(source: source)
        defer { reader.close() }
        XCTAssertEqual(read(reader, count: 256 * 1024).data, payload.prefix(256 * 1024))
        XCTAssertEqual(reader.seek(offset: 512 * 1024, whence: SEEK_SET), 512 * 1024)
        XCTAssertEqual(read(reader, count: 2).data, payload.subdata(in: (512 * 1024)..<(512 * 1024 + 2)))
        XCTAssertEqual(reader.seek(offset: 65_530, whence: SEEK_SET), 65_530)
        XCTAssertEqual(read(reader, count: 16).data, payload.subdata(in: 65_530..<65_546))
        XCTAssertEqual(source.readCount, 2)
        let clone = try XCTUnwrap(reader.makeIndependentReader())
        defer { clone.close() }
        XCTAssertEqual(read(clone, count: 2).data, payload.prefix(2))
        XCTAssertEqual(source.readCount, 3)
    }

    func testDiscCacheDoesNotRetainLargeSequentialWindows() {
        let source = SparseTransportByteSource(preferredReadSize: 32 * 1024 * 1024)
        let reader = TransportIOReader(source: source)
        defer { reader.close() }
        XCTAssertEqual(read(reader, count: 1024 * 1024).result, 1024 * 1024)
        XCTAssertEqual(reader.seek(offset: 10 * 1024 * 1024, whence: SEEK_SET), 10 * 1024 * 1024)
        XCTAssertEqual(read(reader, count: 2).result, 2)
        XCTAssertEqual(reader.seek(offset: 0, whence: SEEK_SET), 0)
        XCTAssertEqual(read(reader, count: 2).result, 2)
        XCTAssertEqual(source.readLog.map(\.length), [1024 * 1024, 64 * 1024, 64 * 1024])
    }

    func testAdaptiveWindowPreservesShortReadsAndEOF() {
        let payload = Data((0..<4096).map { UInt8($0 & 0xff) })
        let source = CappedTransportByteSource(
            payload, perReadCap: 1000, preferredReadSize: 32 * 1024 * 1024
        )
        let reader = TransportIOReader(source: source)
        defer { reader.close() }
        XCTAssertEqual(read(reader, count: 256).data, Data(payload.prefix(256)))
        XCTAssertEqual(source.readCount, 5)
        XCTAssertEqual(read(reader, count: 4096).data, Data(payload.dropFirst(256)))
        XCTAssertEqual(read(reader, count: 1).result, 0)
        XCTAssertEqual(source.readCount, 5)
    }

    func testPreparedDemandReturnsAvailableBytesWithoutFillingAcrossBoundary() throws {
        let payload = Data((0..<4096).map { UInt8($0 & 0xff) })
        let source = CappedTransportByteSource(
            payload, perReadCap: 1000, preferredReadSize: 32 * 1024 * 1024
        )
        let reader = TransportIOReader(
            source: source, readAheadWindow: 4 * 1024 * 1024, usesPreparedSource: true
        )
        defer { reader.close() }
        XCTAssertEqual(read(reader, count: 256).data, Data(payload.prefix(256)))
        XCTAssertEqual(source.readCount, 1)
        XCTAssertEqual(read(reader, count: 4096).data, Data(payload[256..<1000]))
        XCTAssertEqual(source.readCount, 1)
        XCTAssertEqual(read(reader, count: 4096).data, Data(payload[1000..<2000]))
        XCTAssertEqual(source.readCount, 2)

        XCTAssertEqual(reader.seek(offset: 3000, whence: SEEK_SET), 3000)
        XCTAssertEqual(read(reader, count: 4096).data, Data(payload[3000..<4000]))
        XCTAssertEqual(read(reader, count: 4096).data, Data(payload[4000..<4096]))
        XCTAssertEqual(read(reader, count: 1).result, 0)

        let clone = try XCTUnwrap(reader.makeIndependentReader())
        defer { clone.close() }
        let beforeClone = source.readCount
        XCTAssertEqual(read(clone, count: 4096).data, Data(payload.prefix(1000)))
        XCTAssertEqual(source.readCount, beforeClone + 1)
    }

    func testLargeRangeReadsStartSmallGrowContiguouslyAndStayBounded() {
        let source = SparseTransportByteSource(preferredReadSize: 64 * 1024 * 1024)
        let reader = TransportIOReader(source: source)
        defer { reader.close() }
        XCTAssertEqual(read(reader, count: 2).data, Data([42, 42]))
        for _ in 0..<6 {
            let previous = source.readLog.last!
            let next = previous.offset + Int64(previous.length)
            XCTAssertEqual(reader.seek(offset: next, whence: SEEK_SET), next)
            XCTAssertEqual(read(reader, count: 2).data, Data([42, 42]))
        }
        XCTAssertEqual(source.readLog.map(\.length), [
            64 * 1024, 256 * 1024, 1024 * 1024, 4 * 1024 * 1024,
            16 * 1024 * 1024, 32 * 1024 * 1024, 32 * 1024 * 1024
        ])
    }

    func testLargeRangeRandomSeekAndCloneRestartSmallWithoutLosingCacheHits() throws {
        let source = SparseTransportByteSource(preferredReadSize: 32 * 1024 * 1024)
        let reader = TransportIOReader(source: source)
        defer { reader.close() }
        XCTAssertEqual(read(reader, count: 256 * 1024).result, 256 * 1024)
        XCTAssertEqual(read(reader, count: 2).result, 2)
        XCTAssertEqual(source.readLog.map(\.length), [256 * 1024, 1024 * 1024])
        XCTAssertEqual(reader.seek(offset: 64 * 1024 * 1024, whence: SEEK_SET), 64 * 1024 * 1024)
        XCTAssertEqual(read(reader, count: 2).data, Data([42, 42]))
        XCTAssertEqual(source.readLog.last?.length, 64 * 1024)
        let count = source.readLog.count
        XCTAssertEqual(reader.seek(offset: 64 * 1024 * 1024 + 1, whence: SEEK_SET), 64 * 1024 * 1024 + 1)
        XCTAssertEqual(read(reader, count: 2).data, Data([42, 42]))
        XCTAssertEqual(source.readLog.count, count)

        let clone = try XCTUnwrap(reader.makeIndependentReader())
        defer { clone.close() }
        XCTAssertEqual(read(clone, count: 2).data, Data([42, 42]))
        XCTAssertEqual(source.readLog.last?.offset, 0)
        XCTAssertEqual(source.readLog.last?.length, 64 * 1024)
        XCTAssertEqual(read(reader, count: 2).data, Data([42, 42]))
        XCTAssertEqual(source.readLog.count, count + 1)
    }

    func testPreparationReadAheadLimitAlsoBoundsIndependentReaders() throws {
        let source = SparseTransportByteSource(preferredReadSize: 32 * 1024 * 1024)
        let limit = 4 * 1024 * 1024
        let reader = TransportIOReader(
            source: source, readAheadWindow: limit, maximumReadAheadSize: limit
        )
        defer { reader.close() }
        let clone = try XCTUnwrap(reader.makeIndependentReader())
        defer { clone.close() }
        for candidate in [reader as any IOReader, clone] {
            XCTAssertEqual(read(candidate, count: 2).data, Data([42, 42]))
            for _ in 0..<6 {
                let previous = try XCTUnwrap(source.readLog.last)
                let next = previous.offset + Int64(previous.length)
                XCTAssertEqual(candidate.seek(offset: next, whence: SEEK_SET), next)
                XCTAssertEqual(read(candidate, count: 2).data, Data([42, 42]))
            }
        }
        XCTAssertEqual(source.readLog.map(\.length), Array(repeating: [
            64 * 1024, 256 * 1024, 1024 * 1024, limit, limit, limit, limit
        ], count: 2).flatMap { $0 })
    }

    func testOtherTransportsKeepExistingWindowAndRequestSizes() {
        let source = SparseTransportByteSource()
        let reader = TransportIOReader(source: source)
        defer { reader.close() }
        XCTAssertEqual(read(reader, count: 2).data, Data([42, 42]))
        XCTAssertEqual(source.readLog.map(\.length), Array(repeating: 1024 * 1024, count: 4))
        let expectedOffsets: [Int64] = [0, 1_048_576, 2_097_152, 3_145_728]
        XCTAssertEqual(source.readLog.map(\.offset), expectedOffsets)
    }

    func testOrdinaryContainerTailCoalescesWithoutRefetchingHeader() {
        let payload = Data((0..<(5 * 1024 * 1024)).map { UInt8($0 % 251) })
        let source = CappedTransportByteSource(
            payload, perReadCap: 32 * 1024 * 1024, preferredReadSize: 32 * 1024 * 1024
        )
        let reader = TransportIOReader(source: source, discImageProbeEnabled: false)
        defer { reader.close() }
        let chunk = 256 * 1024
        XCTAssertEqual(read(reader, count: chunk).data, payload.prefix(chunk))
        let tail = 1024 * 1024
        XCTAssertEqual(reader.seek(offset: Int64(tail), whence: SEEK_SET), Int64(tail))
        var index = Data()
        for _ in 0..<16 { index.append(read(reader, count: chunk).data) }
        XCTAssertEqual(index, payload.suffix(4 * 1024 * 1024))
        XCTAssertEqual(read(reader, count: 1).result, 0)
        XCTAssertEqual(reader.seek(offset: 48, whence: SEEK_SET), 48)
        XCTAssertEqual(read(reader, count: 16).data, payload.subdata(in: 48..<64))
        XCTAssertEqual(source.readCount, 2, "One header and one complete bounded index read")
    }

    func testOrdinaryContainerResumesWindowGrowthAfterCachedHeaderReplay() {
        let chunk = 256 * 1024
        let source = SparseTransportByteSource(preferredReadSize: 32 * 1024 * 1024)
        let reader = TransportIOReader(source: source, discImageProbeEnabled: false)
        defer { reader.close() }
        XCTAssertEqual(read(reader, count: chunk).result, Int32(chunk))
        let tail = source.byteSize - 4 * 1024 * 1024
        XCTAssertEqual(reader.seek(offset: tail, whence: SEEK_SET), tail)
        XCTAssertEqual(read(reader, count: chunk).result, Int32(chunk))
        XCTAssertEqual(reader.seek(offset: 0, whence: SEEK_SET), 0)
        XCTAssertEqual(read(reader, count: chunk).result, Int32(chunk))
        XCTAssertEqual(reader.seek(offset: tail, whence: SEEK_SET), tail)
        XCTAssertEqual(read(reader, count: chunk).result, Int32(chunk))
        XCTAssertEqual(reader.seek(offset: 0, whence: SEEK_SET), 0)
        XCTAssertEqual(read(reader, count: chunk).result, Int32(chunk))
        for _ in 0..<4 {
            let result = read(reader, count: chunk)
            XCTAssertEqual(result.result, Int32(chunk))
            XCTAssertTrue(result.data.allSatisfy { $0 == 42 })
        }
        XCTAssertEqual(source.readLog.map(\.offset), [0, tail, Int64(chunk)])
        XCTAssertEqual(source.readLog.map(\.length), [chunk, 4 * 1024 * 1024, 4 * chunk])
    }

    func testOrdinaryRandomSeekAndIndependentReaderStillStartSmall() throws {
        let chunk = 256 * 1024
        let source = SparseTransportByteSource(preferredReadSize: 32 * 1024 * 1024)
        let reader = TransportIOReader(source: source, discImageProbeEnabled: false)
        defer { reader.close() }
        XCTAssertEqual(read(reader, count: chunk).result, Int32(chunk))
        let randomOffset: Int64 = 32 * 1024 * 1024
        XCTAssertEqual(reader.seek(offset: randomOffset, whence: SEEK_SET), randomOffset)
        XCTAssertEqual(read(reader, count: chunk).result, Int32(chunk))
        let independent = try XCTUnwrap(reader.makeIndependentReader())
        defer { independent.close() }
        XCTAssertEqual(independent.seek(offset: Int64(chunk), whence: SEEK_SET), Int64(chunk))
        XCTAssertEqual(read(independent, count: chunk).result, Int32(chunk))
        XCTAssertEqual(source.readLog.map(\.offset), [0, randomOffset, Int64(chunk)])
        XCTAssertEqual(source.readLog.map(\.length), [chunk, chunk, chunk])
    }

    func testTailCoalescingDoesNotEnlargeDiscOrTinyProbes() {
        for enabled in [true, false] {
            let source = SparseTransportByteSource(preferredReadSize: 32 * 1024 * 1024)
            let reader = TransportIOReader(source: source, discImageProbeEnabled: enabled)
            defer { reader.close() }
            let offset = source.byteSize - 4 * 1024 * 1024
            XCTAssertEqual(reader.seek(offset: offset, whence: SEEK_SET), offset)
            XCTAssertEqual(read(reader, count: 2).result, 2)
            XCTAssertEqual(source.readLog.map(\.length), [64 * 1024])
        }
        let source = SparseTransportByteSource(preferredReadSize: 32 * 1024 * 1024)
        let reader = TransportIOReader(source: source)
        defer { reader.close() }
        XCTAssertEqual(reader.seek(offset: source.byteSize - 4 * 1024 * 1024, whence: SEEK_SET),
                       source.byteSize - 4 * 1024 * 1024)
        XCTAssertEqual(read(reader, count: 256 * 1024).result, 256 * 1024)
        XCTAssertEqual(source.readLog.map(\.length), [256 * 1024])
    }

    func testProbeCacheRemainsBoundedToEightWindows() {
        for discImageProbeEnabled in [true, false] {
            let source = SparseTransportByteSource(preferredReadSize: 32 * 1024 * 1024)
            let reader = TransportIOReader(source: source, discImageProbeEnabled: discImageProbeEnabled)
            defer { reader.close() }
            for index in 0..<9 {
                let offset = Int64(index * 512 * 1024)
                XCTAssertEqual(reader.seek(offset: offset, whence: SEEK_SET), offset)
                XCTAssertEqual(read(reader, count: 256 * 1024).result, 256 * 1024)
            }
            XCTAssertEqual(reader.seek(offset: 512 * 1024, whence: SEEK_SET), 512 * 1024)
            XCTAssertEqual(read(reader, count: 2).result, 2)
            XCTAssertEqual(source.readLog.count, 9)
            XCTAssertEqual(reader.seek(offset: 0, whence: SEEK_SET), 0)
            XCTAssertEqual(read(reader, count: 2).result, 2)
            XCTAssertEqual(source.readLog.count, 10, "The ninth window must evict the oldest")
        }
    }

    func testSequentialSmallReadsCoalesceIntoOneFetch() {
        let payload = Data((0..<4096).map { UInt8($0 & 0xFF) })
        let source = CountingTransportByteSource(payload)
        let reader = TransportIOReader(source: source, readAheadWindow: 4096)

        var assembled = Data()
        for _ in 0..<16 { // 16 × 256B = 4096B, exactly one window
            assembled.append(read(reader, count: 256).data)
        }
        XCTAssertEqual(assembled, payload, "bytes are served intact from the window")
        XCTAssertEqual(source.readCount, 1, "one underlying fetch served all 16 demux reads")
        XCTAssertEqual(source.readLog.first?.length, 4096, "the fetch requested a full window, not 256B")
    }

    func testWindowFillConcatenatesCappedBackendReads() {
        let payload = Data((0..<4096).map { UInt8($0 & 0xFF) })
        let source = CappedTransportByteSource(payload, perReadCap: 1000)
        let reader = TransportIOReader(source: source, readAheadWindow: 4096)

        XCTAssertEqual(read(reader, count: 256).data, Data(payload[0..<256]))
        XCTAssertEqual(source.readCount, 5, "4096B window filled by 1000+1000+1000+1000+96")

        var assembled = Data(payload[0..<256])
        for _ in 0..<15 { assembled.append(read(reader, count: 256).data) }
        XCTAssertEqual(assembled, payload, "concatenated window bytes are intact")
        XCTAssertEqual(source.readCount, 5, "remaining demux reads all served from cache")
    }

    func testCrossingWindowBoundaryFetchesNextWindow() {
        let payload = Data((0..<3000).map { UInt8($0 & 0xFF) })
        let source = CountingTransportByteSource(payload)
        let reader = TransportIOReader(source: source, readAheadWindow: 1024)

        var assembled = Data()
        while true {
            let (result, chunk) = read(reader, count: 256)
            if result <= 0 { break }
            assembled.append(chunk)
        }
        XCTAssertEqual(assembled, payload, "bytes are intact across window seams")
        XCTAssertEqual(source.readCount, 3, "one fetch per window, no per-256B round-trips")
    }

    func testSeekWithinWindowServesFromCacheSeekOutsideRefetches() {
        let payload = Data((0..<8192).map { UInt8($0 & 0xFF) })
        let source = CountingTransportByteSource(payload)
        let reader = TransportIOReader(source: source, readAheadWindow: 4096)

        XCTAssertEqual(read(reader, count: 16).data, Data(payload[0..<16]))
        XCTAssertEqual(source.readCount, 1)

        XCTAssertEqual(reader.seek(offset: 1000, whence: SEEK_SET), 1000)
        XCTAssertEqual(read(reader, count: 16).data, Data(payload[1000..<1016]))
        XCTAssertEqual(source.readCount, 1, "in-window seek does not hit the transport")

        XCTAssertEqual(reader.seek(offset: 6000, whence: SEEK_SET), 6000)
        XCTAssertEqual(read(reader, count: 16).data, Data(payload[6000..<6016]))
        XCTAssertEqual(source.readCount, 2, "out-of-window seek refetches")
    }

    func testReadPastCachedWindowTailReturnsPrefixThenRefetches() {
        let payload = Data((0..<2048).map { UInt8($0 & 0xFF) })
        let source = CountingTransportByteSource(payload)
        let reader = TransportIOReader(source: source, readAheadWindow: 1024)

        XCTAssertEqual(read(reader, count: 16).data, Data(payload[0..<16]))
        XCTAssertEqual(source.readCount, 1)

        XCTAssertEqual(reader.seek(offset: 900, whence: SEEK_SET), 900)
        let first = read(reader, count: 800)
        XCTAssertEqual(first.data, Data(payload[900..<1024]))
        XCTAssertEqual(source.readCount, 1, "the short read was served from cache, no fetch")

        let second = read(reader, count: 800)
        XCTAssertEqual(second.data, Data(payload[1024..<1824]))
        XCTAssertEqual(source.readCount, 2)
    }

    func testMissFetchesWindowStartingAtReadOffset() {
        let payload = Data((0..<4096).map { UInt8($0 & 0xFF) })
        let source = CountingTransportByteSource(payload)
        let reader = TransportIOReader(source: source, readAheadWindow: 1024)

        XCTAssertEqual(reader.seek(offset: 500, whence: SEEK_SET), 500)
        let chunk = read(reader, count: 800) // 800 ≤ window, fully served
        XCTAssertEqual(chunk.data, Data(payload[500..<1300]))
        XCTAssertEqual(source.readCount, 1)
        XCTAssertEqual(source.readLog.first?.offset, 500, "window is anchored at the read offset")
    }
}

final class TransportIOReaderTests: XCTestCase {
    func testMatroskaCropUsesThePlaybackReadAndIgnoresNonVideoData() throws {
        func element(_ id: [UInt8], _ payload: [UInt8]) -> [UInt8] {
            id + [0x80 | UInt8(payload.count)] + payload
        }
        let header: [UInt8] = [0x1a, 0x45, 0xdf, 0xa3, 0x80, 0x18, 0x53, 0x80, 0x67, 0xff]
        let geometry: [UInt8] = [0xb0, 0x82, 0x07, 0x80, 0xba, 0x82, 0x04, 0x38]
        let crop: [UInt8] = [0x54, 0xbb, 0x81, 133, 0x54, 0xaa, 0x81, 133]
        func movie(_ fields: [UInt8]) -> Data {
            let audio = element([0xae], [0x83, 0x81, 2] + element([0x63, 0xa2], crop))
            let video = element([0xae], [0x83, 0x81, 1] + element([0xe0], geometry + fields))
            return Data(header + element([0x16, 0x54, 0xae, 0x6b], audio + video))
        }
        let bytes = movie(crop)
        let source = CountingTransportByteSource(bytes)
        let reader = TransportIOReader(source: source)
        defer { reader.close() }
        XCTAssertEqual(read(reader, count: bytes.count).data, bytes)
        let picture = try XCTUnwrap(reader.matroskaPicture)
        XCTAssertEqual(picture.size, CGSize(width: 1920, height: 1080))
        XCTAssertEqual(picture.area, CGRect(x: 0, y: 133 / 1080.0, width: 1, height: 814 / 1080.0))
        XCTAssertEqual(source.readCount, 1)
        let stale = try XCTUnwrap(MatroskaPicture(prefix: movie(crop + [
            0x54, 0xb0, 0x82, 0x07, 0x80, 0x54, 0xba, 0x82, 0x04, 0x38
        ])))
        XCTAssertEqual(stale.aspectRatio(pixelAspect: 407 / 540), 1920 / 814, accuracy: 0.0001)
        XCTAssertEqual(picture.aspectRatio(pixelAspect: 407 / 540), 16 / 9, accuracy: 0.0001)
        XCTAssertNil(MatroskaPicture(prefix: movie([])))
        XCTAssertNil(MatroskaPicture(prefix: movie([0x54, 0xbb, 0x82, 0xff, 0xff])))
        for count in 0..<bytes.count {
            XCTAssertNil(MatroskaPicture(prefix: bytes.prefix(count)))
        }
    }

    private let payload = Data((0..<256).map { UInt8($0) })

    func testSequentialReadAdvancesCursor() {
        let reader = TransportIOReader(source: FakeTransportByteSource(payload))

        XCTAssertEqual(read(reader, count: 4).data, Data([0, 1, 2, 3]))
        XCTAssertEqual(read(reader, count: 4).data, Data([4, 5, 6, 7]))
    }

    func testSeekModesAndSizeQuery() {
        let reader = TransportIOReader(source: FakeTransportByteSource(payload))

        XCTAssertEqual(reader.seek(offset: 10, whence: SEEK_SET), 10)
        XCTAssertEqual(reader.seek(offset: 5, whence: SEEK_CUR), 15)
        XCTAssertEqual(reader.seek(offset: -1, whence: SEEK_END), 255)
        XCTAssertEqual(reader.seek(offset: 0, whence: 65_536), 256)
        XCTAssertEqual(read(reader, count: 1).data, Data([255]))
    }

    func testEOFAndSpanningRead() {
        let reader = TransportIOReader(source: FakeTransportByteSource(payload))

        XCTAssertEqual(reader.seek(offset: 254, whence: SEEK_SET), 254)
        XCTAssertEqual(read(reader, count: 16).data, Data([254, 255]))
        XCTAssertEqual(read(reader, count: 1).result, 0)
    }

    func testInvalidSeekDoesNotMoveCursor() {
        let reader = TransportIOReader(source: FakeTransportByteSource(payload))

        XCTAssertEqual(reader.seek(offset: 10, whence: SEEK_SET), 10)
        XCTAssertLessThan(reader.seek(offset: -999, whence: SEEK_SET), 0)
        XCTAssertLessThan(reader.seek(offset: 0, whence: 999), 0)
        XCTAssertEqual(read(reader, count: 2).data, Data([10, 11]))
    }

    func testOverflowingRelativeSeekDoesNotMoveCursor() {
        let reader = TransportIOReader(source: FakeTransportByteSource(payload))

        XCTAssertEqual(reader.seek(offset: 10, whence: SEEK_SET), 10)
        XCTAssertEqual(reader.seek(offset: Int64.max, whence: SEEK_CUR), -1)
        XCTAssertEqual(read(reader, count: 2).data, Data([10, 11]))
        XCTAssertEqual(reader.seek(offset: Int64.max, whence: SEEK_END), -1)
        XCTAssertEqual(read(reader, count: 2).data, Data([12, 13]))
    }

    func testReadFailureReturnsNegative() {
        let source = FakeTransportByteSource(payload)
        source.failReads()
        let reader = TransportIOReader(source: source)

        XCTAssertLessThan(read(reader, count: 4).result, 0)
    }

    func testDemandReadCanRecoverWithoutAStickyPrefetchFailure() {
        let source = FakeTransportByteSource(payload)
        source.failReads()
        let reader = TransportIOReader(source: source)
        defer { reader.close() }
        XCTAssertEqual(read(reader, count: 4).result, -1)
        XCTAssertEqual(reader.playbackEvidence.stage, .read)
        source.resumeReads()
        XCTAssertEqual(read(reader, count: 4).data, Data([0, 1, 2, 3]))
        XCTAssertEqual(reader.playbackEvidence.stage, .engine)
        XCTAssertNil(reader.playbackEvidence.reason)
    }

    func testSourceClosesOnceAfterEveryReaderCloses() async throws {
        let source = FakeTransportByteSource(payload)
        let primary = TransportIOReader(source: source)
        let independent = try XCTUnwrap(primary.makeIndependentReader())

        XCTAssertTrue(primary.discImageProbeEnabled)
        XCTAssertTrue(independent.discImageProbeEnabled)
        primary.close()
        primary.close()
        XCTAssertEqual(source.closeCount, 0)

        independent.close()
        await primary.waitForFinalShutdown()
        XCTAssertEqual(source.closeCount, 1)
        XCTAssertNil(primary.makeIndependentReader())
    }

    func testOrdinaryMediaReadersSkipDiscRecognitionIncludingClones() async throws {
        let source = FakeTransportByteSource(payload)
        let primary = TransportIOReader(source: source, discImageProbeEnabled: false)
        let independent = try XCTUnwrap(primary.makeIndependentReader())
        XCTAssertFalse(primary.discImageProbeEnabled)
        XCTAssertFalse(independent.discImageProbeEnabled)
        XCTAssertEqual(read(primary, count: 4).data, Data([0, 1, 2, 3]))
        XCTAssertEqual(read(independent, count: 2).data, Data([0, 1]))
        primary.close()
        independent.close()
        await primary.waitForFinalShutdown()
        XCTAssertEqual(source.closeCount, 1)
    }

    func testCloseWaitsForIndependentInflightReadToDrain() async throws {
        let source = BlockingTransportByteSource()
        let primary = TransportIOReader(source: source)
        let independent = try XCTUnwrap(primary.makeIndependentReader())
        let readTask = Task.detached { read(independent, count: 1).result }
        await source.waitUntilReadStarts()

        primary.close()
        independent.close()
        XCTAssertEqual(source.closeCount, 0)
        let cancelledResult = await readTask.value
        XCTAssertEqual(cancelledResult, -1)

        source.finishRead()
        await primary.waitForFinalShutdown()
        XCTAssertEqual(source.closeCount, 1)
    }

    func testPlaybackEndDrainsWhileStillExtractorAndClonedReadersRemainAlive() async throws {
        let source = FakeTransportByteSource(payload)
        let primary = TransportIOReader(source: source)
        let clone = try XCTUnwrap(primary.makeIndependentReader())
        let descendant = try XCTUnwrap(clone.makeIndependentReader())
        let extractor = FrameExtractor(reader: clone)

        primary.closeAllReaders()
        primary.closeAllReaders()
        let drained = expectation(description: "source drained before preview host disappears")
        let drain = Task {
            await primary.waitForFinalShutdown()
            drained.fulfill()
        }
        await fulfillment(of: [drained], timeout: 2)
        XCTAssertEqual(source.closeCount, 1)
        XCTAssertNil(primary.makeIndependentReader())
        XCTAssertNil(clone.makeIndependentReader())
        XCTAssertLessThan(read(descendant, count: 1).result, 0)
        await extractor.shutdown()
        await drain.value
    }

    func testPlaybackEndUnblocksPreviewReadWithoutClosingAnotherSession() async throws {
        let source = BlockingTransportByteSource()
        let primary = TransportIOReader(source: source)
        let clone = try XCTUnwrap(primary.makeIndependentReader())
        let otherSource = FakeTransportByteSource(payload)
        let other = TransportIOReader(source: otherSource)
        let readTask = Task.detached { read(clone, count: 1).result }
        await source.waitUntilReadStarts()

        primary.closeAllReaders()
        let result = await readTask.value
        XCTAssertEqual(result, -1)
        XCTAssertEqual(read(other, count: 1).data, Data([0]))
        XCTAssertEqual(otherSource.closeCount, 0)
        source.finishRead()
        await primary.waitForFinalShutdown()
        XCTAssertEqual(source.closeCount, 1)
        other.closeAllReaders()
        await other.waitForFinalShutdown()
    }

    func testCancelUnblocksReadWhileUnderlyingOperationDrains() async {
        for preferredReadSize in [1024 * 1024, 32 * 1024 * 1024] {
            let source = BlockingTransportByteSource(preferredReadSize: preferredReadSize)
            let reader = TransportIOReader(source: source)
            let readTask = Task.detached { read(reader, count: 1).result }
            await source.waitUntilReadStarts()

            reader.cancel()
            let cancelledResult = await readTask.value
            XCTAssertEqual(cancelledResult, -1)

            source.finishRead()
            XCTAssertEqual(read(reader, count: 1).data, Data([42]))

            reader.close()
            await reader.waitForFinalShutdown()
            XCTAssertEqual(source.closeCount, 1)
        }

    }

    func testSeekUnblocksPendingDemandWithoutReturningStaleBytes() async {
        let source = BlockingTransportByteSource(preferredReadSize: 32 * 1024 * 1024)
        let reader = TransportIOReader(source: source)
        let pending = Task.detached { read(reader, count: 1) }
        await source.waitUntilReadStarts()
        XCTAssertEqual(reader.seek(offset: 1, whence: SEEK_SET), 1)
        let result = await pending.value
        XCTAssertEqual(result.result, -1)
        XCTAssertTrue(result.data.isEmpty)
        XCTAssertEqual(reader.seek(offset: 0, whence: SEEK_CUR), 1)
        source.finishRead()
        reader.close()
        await reader.waitForFinalShutdown()
    }
}
#endif
