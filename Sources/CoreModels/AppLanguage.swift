import Foundation
import Observation

public enum AppLanguage: Hashable, Sendable, Identifiable {
    case system
    case explicit(String)

    public var id: String { storageValue }

    public var storageValue: String {
        switch self {
        case .system: return ""
        case let .explicit(code): return code
        }
    }

    public init(storageValue: String) {
        self = storageValue.isEmpty ? .system : .explicit(storageValue)
    }

    public var locale: Locale? {
        switch self {
        case .system:
            return nil
        case let .explicit(code):
            var components = Locale.Components(identifier: code)
            // The region override controls formatting, while the language's region
            // selects the localization. Changing the latter can select the wrong
            // translation.
            if let region = Locale.current.region { components.region = region }
            return Locale(components: components)
        }
    }

    /// SwiftUI does not change layout direction when the locale changes. Explicit language
    /// overrides must supply both.
    public var isRightToLeft: Bool? {
        switch self {
        case .system:
            return nil
        case let .explicit(code):
            let languageCode =
                Locale(identifier: code).language.languageCode?.identifier
                ?? code
            return Locale.Language(identifier: languageCode).characterDirection
                == .rightToLeft
        }
    }

    public static let releaseReady: [String] = [
        "ar",
        "bg",
        "bn",
        "ca",
        "cs",
        "da",
        "de",
        "el",
        "es",
        "fa",
        "fi",
        "fr",
        "he",
        "hi",
        "hr",
        "hu",
        "id",
        "it",
        "ja",
        "ko",
        "ms",
        "nb",
        "nl",
        "pl",
        "pt-BR",
        "ro",
        "ru",
        "sk",
        "sl",
        "sr-Latn",
        "sv",
        "th",
        "tr",
        "uk",
        "ur",
        "vi",
        "zh-Hans",
        "zh-Hant",
    ]

    public static func available(in bundle: Bundle = .main) -> [AppLanguage] {
        let shipped = Set(bundle.localizations)
        #if DEBUG
        var candidates = shipped.subtracting(["Base"])
        #else
        var candidates = Set(releaseReady).intersection(shipped)
        #endif
        // Xcode can ship English as the development fallback without en.lproj, so
        // Bundle.localizations may omit it even though it is selectable.
        candidates.insert("en")
        let offered = candidates.sorted { lhs, rhs in
            localizedName(for: lhs).localizedCaseInsensitiveCompare(localizedName(for: rhs)) == .orderedAscending
        }
        return [.system] + offered.map(AppLanguage.explicit)
    }

    public static func isInProgress(_ code: String) -> Bool {
        code != "en" && !releaseReady.contains(code)
    }

    public var endonym: String? {
        switch self {
        case .system: return nil
        case let .explicit(code): return Self.localizedName(for: code)
        }
    }

    public static let systemOptionTitle = LocalizedStringResource(
        "language.system",
        defaultValue: "System",
        comment: "Language picker option meaning 'follow the device language'."
    )

    private static func localizedName(for code: String) -> String {
        let locale = Locale(identifier: code)
        let name = locale.localizedString(forIdentifier: code)
            ?? Locale.current.localizedString(forIdentifier: code)
            ?? code
        return name.capitalized(with: locale)
    }
}

// MARK: - Persistence

public protocol AppLanguageSettingsStoring: Sendable {
    func load() -> AppLanguage
    func save(_ language: AppLanguage)
}

public final class AppLanguageSettingsStore: AppLanguageSettingsStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    /// A nil namespace identifies the primary profile and preserves its unsuffixed preference
    /// key.
    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped("com.plozz.appLanguage", namespace: namespace)
    }

    #if os(iOS)
    @MainActor
    package static func migrateSharedLanguage(for profiles: ProfilesModel, defaults: UserDefaults = .standard) {
        let marker = "com.plozz.appLanguage.migratedMobileProfiles"
        guard !defaults.bool(forKey: marker) else { return }
        let shared = AppLanguageSettingsStore(defaults: defaults).load()
        if shared != .system {
            for profile in profiles.profiles where !profiles.isDefault(profile) {
                let store = AppLanguageSettingsStore(defaults: defaults, namespace: profile.id)
                if defaults.object(forKey: store.key) == nil { store.save(shared) }
            }
        }
        defaults.set(true, forKey: marker)
    }
    #endif

    public func load() -> AppLanguage {
        AppLanguage(storageValue: defaults.string(forKey: key) ?? "")
    }

    public func save(_ language: AppLanguage) {
        defaults.set(language.storageValue, forKey: key)
    }
}

@MainActor
@Observable
public final class AppLanguageSettingsModel {
    public var language: AppLanguage {
        didSet { store.save(language) }
    }

    private let store: AppLanguageSettingsStoring

    public init(store: AppLanguageSettingsStoring = AppLanguageSettingsStore()) {
        self.store = store
        self.language = store.load()
    }

    public var locale: Locale? { language.locale }
}
