#if canImport(UIKit)
import CoreModels
import Foundation

/// Owns only the current lookahead window, including completed work. Updating it
/// never awaits artwork and cancellation cannot cancel another visible consumer.
@MainActor
public final class ArtworkPrefetchWindow {
    public struct Request: Sendable {
        public let id: String
        public let prepare: @Sendable () async -> Void

        public init(id: String, prepare: @escaping @Sendable () async -> Void) {
            self.id = id
            self.prepare = prepare
        }
    }

    private var tasks: [String: Task<Void, Never>] = [:]
    private let schedule: @Sendable (Request) async -> Void

    public init(limiter: ConcurrencyLimiter = ArtworkSession.warmLimiter) {
        schedule = { request in
            _ = await limiter.runUnlessCancelled {
                guard !Task.isCancelled else { return }
                await request.prepare()
            }
        }
    }

    private init(schedule: @escaping @Sendable (Request) async -> Void) {
        self.schedule = schedule
    }

    package static func homeTitles() -> ArtworkPrefetchWindow {
        ArtworkPrefetchWindow { request in await ArtworkSession.warmTitle(request.prepare) }
    }

    public func update(_ requests: [Request]) {
        let wanted = Set(requests.map(\.id))
        for id in Array(tasks.keys) where !wanted.contains(id) {
            tasks.removeValue(forKey: id)?.cancel()
        }
        for request in requests where tasks[request.id] == nil {
            tasks[request.id] = Task(priority: .background) { [schedule] in
                await schedule(request)
            }
        }
    }

    public func cancelAll() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
    }

    deinit {
        tasks.values.forEach { $0.cancel() }
    }
}
#endif
