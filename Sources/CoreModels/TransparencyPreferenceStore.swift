import Foundation
import Observation

public protocol TransparencyPreferenceStoring: Sendable {
    func load() -> TransparencyPreference
    func save(_ preference: TransparencyPreference)
}

public final class TransparencyPreferenceStore: TransparencyPreferenceStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    /// Pass nil for the primary profile so it inherits the original app-wide transparency
    /// setting.
    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped(TransparencyPreference.storageKey, namespace: namespace)
    }

    public func load() -> TransparencyPreference {
        guard let raw = defaults.string(forKey: key),
              let preference = TransparencyPreference(rawValue: raw) else {
            return .default
        }
        return preference
    }

    public func save(_ preference: TransparencyPreference) {
        defaults.set(preference.rawValue, forKey: key)
    }
}

@MainActor
@Observable
public final class TransparencyPreferenceModel {
    public var preference: TransparencyPreference {
        didSet { store.save(preference) }
    }

    private let store: TransparencyPreferenceStoring

    public init(store: TransparencyPreferenceStoring = TransparencyPreferenceStore()) {
        self.store = store
        self.preference = store.load()
    }
}
