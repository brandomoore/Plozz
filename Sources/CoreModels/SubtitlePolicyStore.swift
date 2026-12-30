import Foundation
import Observation

public protocol SubtitlePolicyStoring: Sendable {
    func overrides() -> [SubtitleContentCategory: SubtitlePolicy.Rule]
    func setOverrides(_ overrides: [SubtitleContentCategory: SubtitlePolicy.Rule])
    func setRule(_ rule: SubtitlePolicy.Rule?, for category: SubtitleContentCategory)
}

public extension SubtitlePolicyStoring {
    func resolvedPolicy(behavior: SubtitleBehavior) -> SubtitlePolicy {
        SubtitlePolicy.resolved(behavior: behavior, overrides: overrides())
    }
}

public final class SubtitlePolicyStore: SubtitlePolicyStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped("com.plozz.subtitlePolicyOverrides", namespace: namespace)
    }

    public func overrides() -> [SubtitleContentCategory: SubtitlePolicy.Rule] {
        lock.lock()
        defer { lock.unlock() }
        return loadAll()
    }

    public func setOverrides(_ overrides: [SubtitleContentCategory: SubtitlePolicy.Rule]) {
        lock.lock()
        defer { lock.unlock() }
        saveAll(overrides)
    }

    public func setRule(_ rule: SubtitlePolicy.Rule?, for category: SubtitleContentCategory) {
        lock.lock()
        defer { lock.unlock() }
        var all = loadAll()
        all[category] = rule
        saveAll(all)
    }

    // MARK: - Private

    private func loadAll() -> [SubtitleContentCategory: SubtitlePolicy.Rule] {
        guard let data = defaults.data(forKey: key),
              let map = try? JSONDecoder().decode([SubtitleContentCategory: SubtitlePolicy.Rule].self, from: data) else {
            return [:]
        }
        return map
    }

    private func saveAll(_ map: [SubtitleContentCategory: SubtitlePolicy.Rule]) {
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
public final class SubtitlePolicyModel {
    public var overrides: [SubtitleContentCategory: SubtitlePolicy.Rule] {
        didSet { store.setOverrides(overrides) }
    }

    private let store: any SubtitlePolicyStoring

    public init(store: any SubtitlePolicyStoring = SubtitlePolicyStore()) {
        self.store = store
        self.overrides = store.overrides()
    }

    public func resolvedPolicy(behavior: SubtitleBehavior) -> SubtitlePolicy {
        SubtitlePolicy.resolved(behavior: behavior, overrides: overrides)
    }
}
