import Foundation
import Observation

public protocol SubtitleBehaviorStoring: Sendable {
    func load() -> SubtitleBehavior
    func save(_ behavior: SubtitleBehavior)
}

public final class SubtitleBehaviorStore: SubtitleBehaviorStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let namespace: String?

    public static let storageKey = "com.plozz.subtitleBehavior"

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.namespace = namespace
        self.key = SettingsKey.scoped(Self.storageKey, namespace: namespace)
        migrateFromLegacyIfNeeded()
    }

    public func load() -> SubtitleBehavior {
        guard let data = defaults.data(forKey: key),
              let behavior = try? JSONDecoder().decode(SubtitleBehavior.self, from: data) else {
            return .default
        }
        return behavior
    }

    public func save(_ behavior: SubtitleBehavior) {
        if let data = try? JSONEncoder().encode(behavior) {
            defaults.set(data, forKey: key)
        }
    }

    /// Leave the combined caption settings intact because the separate style migration also
    /// needs them.
    private func migrateFromLegacyIfNeeded() {
        guard defaults.data(forKey: key) == nil,
              let legacy = LegacyCaptionSettings.load(from: defaults, namespace: namespace) else {
            return
        }
        save(SubtitleBehavior(from: legacy))
    }
}

// MARK: - Observable model

@MainActor
@Observable
public final class SubtitleBehaviorModel {
    public var settings: SubtitleBehavior {
        didSet { store.save(settings) }
    }

    private let store: SubtitleBehaviorStoring

    public init(store: SubtitleBehaviorStoring = SubtitleBehaviorStore()) {
        self.store = store
        self.settings = store.load()
    }
}
