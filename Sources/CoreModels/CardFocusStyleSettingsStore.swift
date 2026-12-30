import Foundation
import Observation

public protocol CardFocusStyleSettingsStoring: Sendable {
    func load() -> CardFocusStyle
    func save(_ style: CardFocusStyle)
}

public final class CardFocusStyleSettingsStore: CardFocusStyleSettingsStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped("com.plozz.cardFocusStyle", namespace: namespace)
    }

    public func load() -> CardFocusStyle {
        guard let raw = defaults.string(forKey: key),
              let style = CardFocusStyle(rawValue: raw) else {
            return .default
        }
        return style
    }

    public func save(_ style: CardFocusStyle) {
        defaults.set(style.rawValue, forKey: key)
    }
}
