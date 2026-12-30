import Foundation
import Observation

public protocol AudioPolicyStoring: Sendable {
    func overrides() -> [ContentCategory: AudioLanguagePreference]
    func setOverrides(_ overrides: [ContentCategory: AudioLanguagePreference])
    func setPreference(_ preference: AudioLanguagePreference?, for category: ContentCategory)
}

public extension AudioPolicyStoring {
    func resolvedPolicy(settings: PlaybackSettings) -> AudioPolicy {
        AudioPolicy.resolved(base: settings.audioLanguagePreference, overrides: overrides())
    }
}

public final class AudioPolicyStore: AudioPolicyStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped("com.plozz.audioPolicyOverrides", namespace: namespace)
    }

    public func overrides() -> [ContentCategory: AudioLanguagePreference] {
        lock.lock()
        defer { lock.unlock() }
        return loadAll()
    }

    public func setOverrides(_ overrides: [ContentCategory: AudioLanguagePreference]) {
        lock.lock()
        defer { lock.unlock() }
        saveAll(overrides)
    }

    public func setPreference(_ preference: AudioLanguagePreference?, for category: ContentCategory) {
        lock.lock()
        defer { lock.unlock() }
        var all = loadAll()
        all[category] = preference
        saveAll(all)
    }

    // MARK: - Private

    private func loadAll() -> [ContentCategory: AudioLanguagePreference] {
        guard let data = defaults.data(forKey: key),
              let map = try? JSONDecoder().decode([ContentCategory: AudioLanguagePreference].self, from: data) else {
            return [:]
        }
        return map
    }

    private func saveAll(_ map: [ContentCategory: AudioLanguagePreference]) {
        if map.isEmpty {
            defaults.removeObject(forKey: key)
            return
        }
        if let data = try? JSONEncoder().encode(map) {
            defaults.set(data, forKey: key)
        }
    }
}

// MARK: - Observable model

@MainActor
@Observable
public final class AudioPolicyModel {
    public var overrides: [ContentCategory: AudioLanguagePreference] {
        didSet { store.setOverrides(overrides) }
    }

    private let store: any AudioPolicyStoring

    public init(store: any AudioPolicyStoring = AudioPolicyStore()) {
        self.store = store
        self.overrides = store.overrides()
    }

    public func resolvedPolicy(settings: PlaybackSettings) -> AudioPolicy {
        AudioPolicy.resolved(base: settings.audioLanguagePreference, overrides: overrides)
    }
}
