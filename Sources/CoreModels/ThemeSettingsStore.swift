import Foundation
import Observation

public protocol ThemeSettingsStoring: Sendable {
    func load() -> AppTheme
    func save(_ theme: AppTheme)
    func loadGradientEnabled() -> Bool
    func saveGradientEnabled(_ enabled: Bool)
}

public final class ThemeSettingsStore: ThemeSettingsStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let gradientKey: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped("com.plozz.appTheme", namespace: namespace)
        self.gradientKey = SettingsKey.scoped(Self.gradientStorageKey, namespace: namespace)
    }

    public static let gradientStorageKey = "com.plozz.gradientBackgrounds"
    public static let defaultGradientEnabled = true

    public func loadGradientEnabled() -> Bool {
        defaults.object(forKey: gradientKey) as? Bool ?? Self.defaultGradientEnabled
    }

    public func saveGradientEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: gradientKey)
    }

    public func load() -> AppTheme {
        guard let raw = defaults.string(forKey: key),
              let theme = AppTheme(rawValue: raw) else {
            return .default
        }
        return theme
    }

    public func save(_ theme: AppTheme) {
        defaults.set(theme.rawValue, forKey: key)
    }
}

@MainActor
@Observable
public final class ThemeSettingsModel {
    public var theme: AppTheme {
        didSet { store.save(theme) }
    }
    public var gradientEnabled: Bool {
        didSet { store.saveGradientEnabled(gradientEnabled) }
    }

    private let store: ThemeSettingsStoring

    public init(store: ThemeSettingsStoring = ThemeSettingsStore()) {
        self.store = store
        self.theme = store.load()
        self.gradientEnabled = store.loadGradientEnabled()
    }
}
