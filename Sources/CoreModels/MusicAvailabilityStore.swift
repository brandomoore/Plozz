import Foundation

/// Store all discovered music library IDs and apply current profile visibility on restore, since
/// visibility can change while the app is closed.
public protocol MusicAvailabilityStoring: Sendable {
    func load() -> [String: [String]]
    func save(_ librariesByAccount: [String: [String]])
}

public final class MusicAvailabilityStore: MusicAvailabilityStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped("com.plozz.musicAvailability", namespace: namespace)
    }

    public func load() -> [String: [String]] {
        guard let raw = defaults.dictionary(forKey: key) as? [String: [String]] else { return [:] }
        return raw
    }

    public func save(_ librariesByAccount: [String: [String]]) {
        if librariesByAccount.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(librariesByAccount, forKey: key)
        }
    }
}

public final class EphemeralMusicAvailabilityStore: MusicAvailabilityStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [String: [String]]

    public init(seed: [String: [String]] = [:]) {
        self.map = seed
    }

    public func load() -> [String: [String]] {
        lock.lock(); defer { lock.unlock() }
        return map
    }

    public func save(_ librariesByAccount: [String: [String]]) {
        lock.lock(); defer { lock.unlock() }
        map = librariesByAccount
    }
}
