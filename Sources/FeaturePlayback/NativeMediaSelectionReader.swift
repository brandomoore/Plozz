#if canImport(AVFoundation)
@preconcurrency import AVFoundation
import CoreNetworking
import Foundation

public final class NativeMediaSelectionReader: @unchecked Sendable {
    public struct Snapshot: @unchecked Sendable {
        public let option: AVMediaSelectionOption?
    }

    public static let shared = NativeMediaSelectionReader()
    private let lock = NSLock()
    private var running: [Completion] = []
    private var pending: [Completion] = []
    private var loggedUnavailable = false
    private static let deadlines = DispatchQueue(label: "Plozz.native-selection-deadlines")

    /// A nil snapshot means the service is unavailable. Only a snapshot with a nil option
    /// confirms subtitles are off.
    @MainActor
    public func read(item: AVPlayerItem, group: AVMediaSelectionGroup) async -> Snapshot? {
        await read(timeout: 0.5) {
            Snapshot(option: item.currentMediaSelection.selectedMediaOption(in: group))
        }
    }

    func read(timeout: TimeInterval, query: @escaping @Sendable () -> Snapshot) async -> Snapshot? {
        guard !Task.isCancelled else { return nil }
        let completion = Completion(deadline: .now() + timeout, query: query)
        let result: Snapshot? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                completion.install(continuation)
                Self.deadlines.asyncAfter(deadline: completion.deadline) { completion.finish(nil) }
                lock.withLock {
                    guard !completion.isFinished else { return }
                    if running.count < 2 {
                        start(completion)
                    } else if running.allSatisfy({ $0.deadline <= .now() }) {
                        completion.finish(nil)
                    } else {
                        pending.append(completion)
                    }
                }
            }
        } onCancel: { completion.finish(nil) }
        lock.withLock { pending.removeAll { $0 === completion } }
        guard !Task.isCancelled else { return nil }
        if result == nil { logUnavailable() }
        return result
    }

    // Called under lock. Only a returning native getter frees a lane, never a timeout.
    private func start(_ read: Completion) {
        running.append(read)
        let worker = Thread { [self] in
            let value = read.query()
            lock.withLock {
                running.removeAll { $0 === read }
                while !pending.isEmpty {
                    let next = pending.removeFirst()
                    if next.isFinished || next.deadline <= .now() { continue }
                    start(next)
                    break
                }
            }
            read.finish(value)
        }
        worker.name = "Plozz.native-selection"
        worker.qualityOfService = .utility
        worker.start()
    }

    private func logUnavailable() {
        let shouldLog = lock.withLock {
            guard !loggedUnavailable else { return false }
            loggedUnavailable = true
            return true
        }
        if shouldLog {
            PlozzLog.playback.error("Native media selection unavailable: read timed out or reader lanes occupied.")
        }
    }

    private final class Completion: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private var result: Snapshot?
        private var continuation: CheckedContinuation<Snapshot?, Never>?
        let deadline: DispatchTime
        let query: @Sendable () -> Snapshot
        var isFinished: Bool { lock.withLock { finished } }

        init(deadline: DispatchTime, query: @escaping @Sendable () -> Snapshot) {
            self.deadline = deadline
            self.query = query
        }

        func install(_ continuation: CheckedContinuation<Snapshot?, Never>) {
            let completed = lock.withLock {
                if finished { return true }
                self.continuation = continuation
                return false
            }
            if completed { continuation.resume(returning: result) }
        }

        func finish(_ value: Snapshot?) {
            let callback = lock.withLock {
                guard !finished else { return nil as CheckedContinuation<Snapshot?, Never>? }
                finished = true
                result = value
                let callback = continuation
                continuation = nil
                return callback
            }
            callback?.resume(returning: value)
        }
    }
}
#endif
