import CoreModels
import Foundation

public actor HeroRandomRollStore {
    public struct Key: Hashable, Sendable {
        public var libraries: [HeroRandomLibrary]
        public var limit: Int
        public var hideWatched: Bool
        public var scope: String

        public init(
            libraries: [HeroRandomLibrary],
            limit: Int,
            hideWatched: Bool,
            scope: String = ""
        ) {
            self.libraries = libraries
            self.limit = limit
            self.hideWatched = hideWatched
            self.scope = scope
        }
    }

    public static let defaultLifetime: TimeInterval = 10 * 60

    private let lifetime: TimeInterval
    private var key: Key?
    private var items: [MediaItem] = []
    private var rolledAt = Date.distantPast
    private var requestSeq = 0
    private var latestSeq = 0
    private var inFlight: [Key: Task<[MediaItem], Never>] = [:]

    public init(lifetime: TimeInterval = HeroRandomRollStore.defaultLifetime) {
        self.lifetime = lifetime
    }

    public func items(
        for key: Key,
        now: Date = Date(),
        roll: @escaping @Sendable () async -> [MediaItem]
    ) async -> [MediaItem] {
        if let current = reusable(for: key, now: now) { return current }
        if let existing = inFlight[key] { return await existing.value }

        requestSeq &+= 1
        let startedSeq = requestSeq
        latestSeq = startedSeq
        // The roll is shared across callers and cancellation returns an empty draw.
        // Cancelling it for one waiter would empty the next caller's Random source too.
        let task = Task { await roll() }
        inFlight[key] = task
        let rolled = await task.value
        if inFlight[key] == task { inFlight[key] = nil }
        guard !rolled.isEmpty, latestSeq == startedSeq else { return rolled }
        self.key = key
        self.items = rolled
        self.rolledAt = now
        return rolled
    }

    private func reusable(for key: Key, now: Date) -> [MediaItem]? {
        guard self.key == key, !items.isEmpty else { return nil }
        guard now.timeIntervalSince(rolledAt) < lifetime else { return nil }
        return items
    }
}
