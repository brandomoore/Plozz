import Foundation
import Observation

/// Each opt-in needs a fresh authorization token so pending channel writes and earlier viewing time
/// cannot carry over.
@MainActor
@Observable
public final class LibraryChannelHistorySettings {
    private static let baseKey = "com.plozz.liveTV.libraryChannelHistory"
    private static var instances: [String: LibraryChannelHistorySettings] = [:]

    public private(set) var isEnabled: Bool
    public private(set) var authorizationID: UUID?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String
    @ObservationIgnored private var observation: UserDefaultsObservation?

    public static func shared(namespace: String? = nil) -> LibraryChannelHistorySettings {
        let key = SettingsKey.scoped(baseKey, namespace: namespace)
        if let settings = instances[key] { return settings }
        let settings = LibraryChannelHistorySettings(namespace: namespace)
        instances[key] = settings
        return settings
    }

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        key = SettingsKey.scoped(Self.baseKey, namespace: namespace)
        isEnabled = defaults.bool(forKey: key)
        authorizationID = isEnabled ? UUID() : nil
        observation = UserDefaultsObservation { [weak self] in self?.reload() }
    }

    public func setEnabled(_ enabled: Bool) {
        reload()
        guard enabled != isEnabled else { return }
        apply(enabled)
        defaults.set(enabled, forKey: key)
    }

    public func reload() {
        apply(defaults.bool(forKey: key))
    }

    private func apply(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        authorizationID = enabled ? UUID() : nil
    }
}
