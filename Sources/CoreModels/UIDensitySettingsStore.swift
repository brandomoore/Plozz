import Foundation
import Observation

public protocol UIDensitySettingsStoring: Sendable {
    func load() -> UIDensity
    func save(_ density: UIDensity)
}

public final class UIDensitySettingsStore: UIDensitySettingsStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    /// The primary profile needs a nil namespace to read the original unsuffixed density key.
    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped("com.plozz.uiDensity", namespace: namespace)
    }

    public func load() -> UIDensity {
        guard let raw = defaults.string(forKey: key),
              let density = UIDensity(rawValue: raw) else {
            return .default
        }
        return density
    }

    public func save(_ density: UIDensity) {
        defaults.set(density.rawValue, forKey: key)
    }
}

@MainActor
@Observable
public final class UIDensitySettingsModel {
    public var density: UIDensity {
        didSet { store.save(density) }
    }

    private let store: UIDensitySettingsStoring

    public init(store: UIDensitySettingsStoring = UIDensitySettingsStore()) {
        self.store = store
        self.density = store.load()
    }
}
