import Foundation
import Observation

public protocol MusicPlayerSettingsStoring: Sendable {
    func loadAppearance() -> MusicPlayerAppearance
    func saveAppearance(_ appearance: MusicPlayerAppearance)
    func loadShowTrackDetails() -> Bool
    func saveShowTrackDetails(_ show: Bool)
}

public final class MusicPlayerSettingsStore: MusicPlayerSettingsStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let appearanceKey: String
    private let showTrackDetailsKey: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.appearanceKey = SettingsKey.scoped(MusicPlayerAppearance.storageKey, namespace: namespace)
        self.showTrackDetailsKey = SettingsKey.scoped("musicShowTrackDetails", namespace: namespace)
    }

    public func loadAppearance() -> MusicPlayerAppearance {
        guard let raw = defaults.string(forKey: appearanceKey),
              let appearance = MusicPlayerAppearance(rawValue: raw) else {
            return .default
        }
        return appearance
    }

    public func saveAppearance(_ appearance: MusicPlayerAppearance) {
        defaults.set(appearance.rawValue, forKey: appearanceKey)
    }

    public func loadShowTrackDetails() -> Bool {
        defaults.bool(forKey: showTrackDetailsKey)
    }

    public func saveShowTrackDetails(_ show: Bool) {
        defaults.set(show, forKey: showTrackDetailsKey)
    }
}

@MainActor
@Observable
public final class MusicPlayerSettingsModel {
    public var appearance: MusicPlayerAppearance {
        didSet { store.saveAppearance(appearance) }
    }

    public var showTrackDetails: Bool {
        didSet { store.saveShowTrackDetails(showTrackDetails) }
    }

    private let store: MusicPlayerSettingsStoring

    public init(store: MusicPlayerSettingsStoring = MusicPlayerSettingsStore()) {
        self.store = store
        self.appearance = store.loadAppearance()
        self.showTrackDetails = store.loadShowTrackDetails()
    }
}
