import CoreModels
import Foundation

/// One cache per grant. The slot ID also separates a post-write read from a still-running old read.
actor MDBListRatingCache<Value: Sendable> {
    struct Key: Hashable, Sendable {
        let viewer: WatchMutationServerScope?
        let kind: MediaItemKind
        let id: Int
        var includesEpisodes = false
    }

    private struct Slot {
        let id = UUID()
        var readers = 0
        var value: Value?
        var expires = Date.distantPast
    }

    private let requests = SharedAsyncRequests<UUID, Value>()
    private var slots: [Key: Slot] = [:]
    private let lifetime: TimeInterval
    private let capacity: Int

    init(lifetime: TimeInterval, capacity: Int) {
        self.lifetime = lifetime
        self.capacity = capacity
    }

    func read(_ key: Key, client: MDBListClient, load: @escaping @Sendable () async throws -> Value) async throws -> Value {
        do {
            return try await readCurrent(key, client: client, load: load)
        } catch MDBListCatalogError.stateChanged {
            // A concurrent write retired the slot, not the viewer. Join the new read once.
            return try await readCurrent(key, client: client, load: load)
        }
    }

    private func readCurrent(
        _ key: Key, client: MDBListClient, load: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await client.validateConnection()
        if let slot = slots[key], let value = slot.value {
            if slot.expires > client.now() { return value }
            slots.removeValue(forKey: key)
        }
        slots[key, default: Slot()].readers += 1
        guard let id = slots[key]?.id else { throw CancellationError() }
        defer {
            if slots[key]?.id == id {
                slots[key]?.readers -= 1
                if slots[key]?.readers == 0, slots[key]?.value == nil { slots.removeValue(forKey: key) }
            }
        }
        let value = try await requests.run(key: id) {
            try await self.fill(key, id: id, now: client.now, load: load)
        }
        try await client.validateConnection()
        guard slots[key]?.id == id else { throw MDBListCatalogError.stateChanged }
        return value
    }

    private func fill(
        _ key: Key, id: UUID, now: @Sendable () -> Date, load: @Sendable () async throws -> Value
    ) async throws -> Value {
        guard slots[key]?.id == id else { throw MDBListCatalogError.stateChanged }
        if let value = slots[key]?.value { return value }
        let value = try await load()
        try Task.checkCancellation()
        guard slots[key]?.id == id else { throw MDBListCatalogError.stateChanged }
        slots[key]?.value = value
        slots[key]?.expires = now().addingTimeInterval(lifetime)
        if slots.count > capacity {
            let completed = slots.filter { $0.key != key && $0.value.value != nil }
            if completed.count >= capacity, let oldest = completed.min(by: { $0.value.expires < $1.value.expires }) {
                slots.removeValue(forKey: oldest.key)
            }
        }
        return value
    }

    func update(kind: MediaItemKind, tmdbID: Int?, change: @Sendable (Value) -> Value?) {
        for key in slots.keys where key.kind == kind && (tmdbID == nil || key.id == tmdbID) {
            guard let slot = slots[key], let prior = slot.value, tmdbID != nil, let value = change(prior) else {
                slots.removeValue(forKey: key)
                continue
            }
            slots[key] = Slot(value: value, expires: slot.expires)
        }
    }
}
