import Foundation
import Observation
import os

@MainActor
@Observable
public final class ServerCatalogImportActivity {
    public struct Import: Equatable, Sendable {
        public enum Stage: Equatable, Sendable {
            case connecting, playlist, channels, movies, series, saving
        }

        public var stage: Stage
        public var entries: Int
        public let startedAt: Date
    }

    public static let shared = ServerCatalogImportActivity()

    public private(set) var current: Import?
    @ObservationIgnored private var imports: [UUID: Import] = [:]
    @ObservationIgnored private var finishedAt: [UUID: UInt64] = [:]
    nonisolated private static let sequence = OSAllocatedUnfairLock(initialState: UInt64(0))

    init() {}

    public nonisolated static func report(source: UUID, stage: Import.Stage, entries: Int, now: Date = Date()) {
        let order = next()
        Task { @MainActor in shared.apply(source: source, order: order, update: (stage, entries), now: now) }
    }

    public nonisolated static func finish(source: UUID) {
        let order = next()
        Task { @MainActor in shared.apply(source: source, order: order, update: nil, now: Date()) }
    }

    nonisolated private static func next() -> UInt64 {
        sequence.withLock { value in
            value &+= 1
            return value
        }
    }

    func apply(source: UUID, order: UInt64, update: (stage: Import.Stage, entries: Int)?, now: Date) {
        if let update {
            guard order > finishedAt[source] ?? 0 else { return }
            let startedAt = imports[source]?.startedAt ?? now
            imports[source] = Import(stage: update.stage, entries: max(0, update.entries), startedAt: startedAt)
        } else {
            finishedAt[source] = max(order, finishedAt[source] ?? 0)
            imports[source] = nil
        }
        let next = imports.values.min { lhs, rhs in
            (lhs.stage.priority, lhs.startedAt) < (rhs.stage.priority, rhs.startedAt)
        }
        if current != next { current = next }
    }
}

private extension ServerCatalogImportActivity.Import.Stage {
    var priority: Int {
        switch self {
        case .channels, .playlist: 0
        case .saving: 1
        case .connecting: 2
        case .movies: 3
        case .series: 4
        }
    }
}
