import Foundation
import Observation

public protocol CardStyleSettingsStoring: Sendable {
    func load() -> CardStyle
    func save(_ style: CardStyle)
}

public final class CardStyleSettingsStore: CardStyleSettingsStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped("com.plozz.cardStyle", namespace: namespace)
    }

    public func load() -> CardStyle {
        guard let raw = defaults.string(forKey: key),
              let style = CardStyle(rawValue: raw) else {
            return .default
        }
        return style
    }

    public func save(_ style: CardStyle) {
        defaults.set(style.rawValue, forKey: key)
    }
}

@MainActor
@Observable
public final class CardStyleSettingsModel {
    public var style: CardStyle {
        didSet { store.save(style) }
    }

    public var focusStyle: CardFocusStyle {
        didSet { focusStore.save(focusStyle) }
    }

    public var captions: CardCaptionSettings {
        didSet { captionStore.save(captions) }
    }

    public var artwork: ArtworkSettings {
        didSet { artworkStore.save(artwork) }
    }

    private let store: CardStyleSettingsStoring
    private let focusStore: CardFocusStyleSettingsStoring
    private let captionStore: CardCaptionSettingsStoring
    private let artworkStore: ArtworkSettingsStoring

    public init(
        store: CardStyleSettingsStoring = CardStyleSettingsStore(),
        focusStore: CardFocusStyleSettingsStoring = CardFocusStyleSettingsStore(),
        captionStore: CardCaptionSettingsStoring = CardCaptionSettingsStore(),
        artworkStore: ArtworkSettingsStoring = ArtworkSettingsStore()
    ) {
        self.store = store
        self.focusStore = focusStore
        self.captionStore = captionStore
        self.artworkStore = artworkStore
        self.style = store.load()
        self.focusStyle = focusStore.load()
        self.captions = captionStore.load()
        self.artwork = artworkStore.load()
    }
}
