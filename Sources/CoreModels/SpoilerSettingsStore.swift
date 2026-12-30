import Foundation
import Observation

public protocol SpoilerSettingsStoring: Sendable {
    func load() -> SpoilerSettings
    func save(_ settings: SpoilerSettings)
}

public final class SpoilerSettingsStore: SpoilerSettingsStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped("com.plozz.spoilerSettings", namespace: namespace)
    }

    public func load() -> SpoilerSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(SpoilerSettings.self, from: data) else {
            return .default
        }
        return settings
    }

    public func save(_ settings: SpoilerSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: key)
        }
    }
}

@MainActor
@Observable
public final class SpoilerSettingsModel {
    public var settings: SpoilerSettings {
        didSet { store.save(settings) }
    }

    private let store: SpoilerSettingsStoring

    public init(store: SpoilerSettingsStoring = SpoilerSettingsStore()) {
        self.store = store
        self.settings = store.load()
    }
}