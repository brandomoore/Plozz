#if canImport(SwiftUI)
import SwiftUI

/// SwiftUI evaluates a `State` initializer every time the view is constructed, even when it keeps
/// the first value and discards the rest.
@MainActor
public final class LazyViewState<Value> {
    private var stored: Value?
    private var storedKey: AnyHashable?

    public init() {}

    public func existingValue(forKey key: some Hashable) -> Value? {
        storedKey == AnyHashable(key) ? stored : nil
    }

    public func discard(onDiscard: (Value) -> Void = { _ in }) {
        if let stored { onDiscard(stored) }
        stored = nil
        storedKey = nil
    }

    public func value(_ make: () -> Value) -> Value {
        value(forKey: 0, make)
    }

    /// A TabView can rehost a tab and discard its state mid-load, so keep the keyed box above
    /// the tabs.
    public func value(
        forKey key: some Hashable,
        onDiscard: (Value) -> Void = { _ in },
        _ make: () -> Value
    ) -> Value {
        let key = AnyHashable(key)
        if let stored, storedKey == key { return stored }
        if let stored { onDiscard(stored) }
        let built = make()
        stored = built
        storedKey = key
        return built
    }
}

/// NavigationStack reevaluates covered destinations too, so a single cache slot would rebuild
/// alternating pages on every pass.
@MainActor
public final class KeyedViewStateCache<Key: Hashable, Value> {
    private var storage: [Key: Value] = [:]
    private var order: [Key] = []
    private let capacity: Int

    public init(capacity: Int = 4) {
        self.capacity = max(1, capacity)
    }

    public func value(forKey key: Key, _ make: () throws -> Value) rethrows -> Value {
        if let existing = storage[key] {
            return existing
        }
        let built = try make()
        storage[key] = built
        order.append(key)
        while order.count > capacity {
            storage.removeValue(forKey: order.removeFirst())
        }
        return built
    }
}
#endif
