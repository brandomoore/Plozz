import Foundation
import Observation

public protocol PlaybackSettingsStoring: Sendable {
    func load() -> PlaybackSettings
    func save(_ settings: PlaybackSettings)
}

public final class PlaybackSettingsStore: PlaybackSettingsStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    public let namespace: String?

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.namespace = namespace
        self.key = SettingsKey.scoped("com.plozz.playbackSettings", namespace: namespace)
    }

    public func load() -> PlaybackSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(PlaybackSettings.self, from: data) else {
            return .default
        }
        return settings
    }

    public func save(_ settings: PlaybackSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: key)
        }
    }

    public static func currentSyncAcrossServers(
        defaults: UserDefaults = .standard,
        namespace: String? = nil
    ) -> Bool {
        let key = SettingsKey.scoped("com.plozz.playbackSettings", namespace: namespace)
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(PlaybackSettings.self, from: data) else {
            return PlaybackSettings.default.syncWatchAcrossServers
        }
        return settings.syncWatchAcrossServers && !settings.trackerOnlyWatchHistory
    }
}

@MainActor
@Observable
public final class PlaybackSettingsModel {
    public var settings: PlaybackSettings {
        didSet {
            trackerWatchHistory.setEnabled(settings.trackerOnlyWatchHistory)
            if !reloading { store.save(settings) }
        }
    }

    private let store: PlaybackSettingsStoring
    @ObservationIgnored private var reloading = false

    package func reloadStoredValues() {
        let updated = store.load()
        guard updated != settings else { return }
        reloading = true
        settings = updated
        reloading = false
    }
    public let trackerWatchHistory: TrackerWatchHistory
    public let namespace: String?

    public init(store: PlaybackSettingsStoring = PlaybackSettingsStore()) {
        self.store = store
        let settings = store.load()
        self.settings = settings
        namespace = (store as? PlaybackSettingsStore)?.namespace
        trackerWatchHistory = TrackerWatchHistory(enabled: settings.trackerOnlyWatchHistory)
    }
}
