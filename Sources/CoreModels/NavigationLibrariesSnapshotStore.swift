import Foundation

public protocol NavigationLibrariesSnapshotStoring: Sendable {
    func load() -> [AggregatedLibrary]
    func save(_ libraries: [AggregatedLibrary])
}

public final class NavigationLibrariesSnapshotStore: NavigationLibrariesSnapshotStoring, @unchecked Sendable {
    private static let limit = 60

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped("com.plozz.navigationLibrariesSnapshot", namespace: namespace)
    }

    public func load() -> [AggregatedLibrary] {
        guard let data = defaults.data(forKey: key),
              let libraries = try? JSONDecoder().decode([AggregatedLibrary].self, from: data) else {
            return []
        }
        return libraries.filter { !$0.isRetiredCollectionShortcut }
    }

    public func save(_ libraries: [AggregatedLibrary]) {
        let bounded = Array(libraries.filter { !$0.isRetiredCollectionShortcut }.prefix(Self.limit))
        guard let data = try? JSONEncoder().encode(bounded) else { return }
        defaults.set(data, forKey: key)
    }
}
