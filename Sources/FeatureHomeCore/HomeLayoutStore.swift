import Foundation
import CoreModels

public protocol HomeLayoutStoring: Sendable {
    func load() -> [HomeRowLayout]
    func save(_ layout: [HomeRowLayout])
}

public final class HomeLayoutStore: HomeLayoutStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    /// Decode the stored kind as a string so an unrecognized value drops only that row rather
    /// than invalidating the entire array.
    private struct Stored: Codable {
        let kind: String
        let count: Int
    }

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped("com.plozz.homeLayout.v2", namespace: namespace)
    }

    public func load() -> [HomeRowLayout] {
        guard let data = defaults.data(forKey: key),
              let stored = try? JSONDecoder().decode([Stored].self, from: data)
        else { return [] }
        return stored.compactMap { entry in
            HomeRowKind(rawValue: entry.kind).map { HomeRowLayout(kind: $0, count: entry.count) }
        }
    }

    public func save(_ layout: [HomeRowLayout]) {
        let stored = layout.map { Stored(kind: $0.kind.rawValue, count: $0.count) }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        defaults.set(data, forKey: key)
    }
}

public final class InMemoryHomeLayoutStore: HomeLayoutStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var layout: [HomeRowLayout]

    public init(_ initial: [HomeRowLayout] = []) {
        self.layout = initial
    }

    public func load() -> [HomeRowLayout] {
        lock.lock(); defer { lock.unlock() }
        return layout
    }

    public func save(_ layout: [HomeRowLayout]) {
        lock.lock(); defer { lock.unlock() }
        self.layout = layout
    }
}
