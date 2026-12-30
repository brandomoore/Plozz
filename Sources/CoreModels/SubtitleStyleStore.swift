import Foundation
import Observation

public struct SubtitleStylePreferences: Codable, Equatable, Sendable {
    public var base: SubtitleStyle
    public var overrides: [SubtitleContentCategory: SubtitleStyle]
    public var liveTV: SubtitleStyle?

    public var resolvedLiveTV: SubtitleStyle { base.applyingAppearance(liveTV) }

    public init(base: SubtitleStyle = .profileDefault,
                overrides: [SubtitleContentCategory: SubtitleStyle] = [:],
                liveTV: SubtitleStyle? = nil) {
        self.base = base
        self.overrides = overrides
        self.liveTV = liveTV
    }

    public func resolved(for category: SubtitleContentCategory) -> SubtitleStyle {
        base.applyingAppearance(overrides[category])
    }

    public static let `default` = SubtitleStylePreferences()

    private enum CodingKeys: String, CodingKey { case base, overrides, liveTV }

    /// A saved profile with no base field uses the custom baseline, not the system captions
    /// default for new profiles.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.base = try c.decodeIfPresent(SubtitleStyle.self, forKey: .base) ?? .default
        self.overrides = try c.decodeIfPresent([SubtitleContentCategory: SubtitleStyle].self, forKey: .overrides) ?? [:]
        self.liveTV = try c.decodeIfPresent(SubtitleStyle.self, forKey: .liveTV)
    }
}

public protocol SubtitleStyleStoring: Sendable {
    func load() -> SubtitleStylePreferences
    func save(_ preferences: SubtitleStylePreferences)
}

public final class SubtitleStyleStore: SubtitleStyleStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let namespace: String?

    public static let storageKey = "com.plozz.subtitleStyle"
    public static let legacyLiveStyleStorageKey = "com.plozz.liveSubtitleStyle"
    public static let didChangeNotification = Notification.Name("com.plozz.subtitleStyle.changed")

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.namespace = namespace
        self.key = SettingsKey.scoped(Self.storageKey, namespace: namespace)
        migrateFromLegacyIfNeeded()
        migrateLegacyLiveStyleIfNeeded()
    }

    public func load() -> SubtitleStylePreferences {
        guard let data = defaults.data(forKey: key) else { return .default }
        return (try? JSONDecoder().decode(SubtitleStylePreferences.self, from: data))
            ?? SubtitleStylePreferences(base: .default)
    }

    public func save(_ preferences: SubtitleStylePreferences) {
        if let data = try? JSONEncoder().encode(preferences) {
            defaults.set(data, forKey: key)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }

    private func migrateFromLegacyIfNeeded() {
        guard defaults.data(forKey: key) == nil,
              let legacy = LegacyCaptionSettings.load(from: defaults, namespace: namespace) else {
            return
        }
        save(SubtitleStylePreferences(base: SubtitleStyle(from: legacy)))
    }

    private func migrateLegacyLiveStyleIfNeeded() {
        let legacyKey = SettingsKey.scoped(Self.legacyLiveStyleStorageKey, namespace: namespace)
        guard let legacy = defaults.data(forKey: legacyKey) else { return }
        do {
            var preferences = try defaults.data(forKey: key).map {
                try JSONDecoder().decode(SubtitleStylePreferences.self, from: $0)
            } ?? .default
            if preferences.liveTV == nil {
                preferences.liveTV = try JSONDecoder().decode(SubtitleStyle.self, from: legacy)
                let data = try JSONEncoder().encode(preferences)
                defaults.set(data, forKey: key)
                NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
            }
            defaults.removeObject(forKey: legacyKey)
        } catch {
            NSLog("Plozz: could not migrate the legacy Live TV subtitle style; retained the original settings.")
        }
    }
}

// MARK: - Observable model

@MainActor
@Observable
public final class SubtitleStyleModel {
    public var style: SubtitleStyle {
        didSet { persist() }
    }
    public private(set) var overrides: [SubtitleContentCategory: SubtitleStyle] {
        didSet { persist() }
    }
    public var liveTVStyle: SubtitleStyle? {
        didSet { persist() }
    }

    public var usesSeparateLiveTVStyle: Bool {
        get { liveTVStyle != nil }
        set {
            if newValue {
                if liveTVStyle == nil { liveTVStyle = style }
            } else {
                liveTVStyle = nil
            }
        }
    }

    public var resolvedLiveTVStyle: SubtitleStyle {
        get { style.applyingAppearance(liveTVStyle) }
        set { liveTVStyle = newValue }
    }

    private let store: SubtitleStyleStoring
    @ObservationIgnored private var storeObserver: NSObjectProtocol?
    @ObservationIgnored private var applyingStoredValues = false

    public init(store: SubtitleStyleStoring = SubtitleStyleStore()) {
        self.store = store
        let prefs = store.load()
        // Assign backing storage during hydration to avoid triggering the optional
        // property's persistence observer.
        self._style = prefs.base
        self._overrides = prefs.overrides
        self._liveTVStyle = prefs.liveTV
        storeObserver = NotificationCenter.default.addObserver(
            forName: SubtitleStyleStore.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadStoredValues() }
        }
    }

    deinit {
        if let storeObserver { NotificationCenter.default.removeObserver(storeObserver) }
    }

    public func resolved(for category: SubtitleContentCategory) -> SubtitleStyle {
        style.applyingAppearance(overrides[category])
    }

    private func persist() {
        guard !applyingStoredValues else { return }
        store.save(SubtitleStylePreferences(base: style, overrides: overrides, liveTV: liveTVStyle))
    }

    package func reloadStoredValues() {
        let preferences = store.load()
        guard preferences.base != style || preferences.overrides != overrides || preferences.liveTV != liveTVStyle else {
            return
        }
        applyingStoredValues = true
        defer { applyingStoredValues = false }
        style = preferences.base
        overrides = preferences.overrides
        liveTVStyle = preferences.liveTV
    }
}

private extension SubtitleStyle {
    func applyingAppearance(_ appearance: Self?) -> Self {
        guard var appearance else { return self }
        appearance.overridesASSStyling = overridesASSStyling
        return appearance
    }
}
