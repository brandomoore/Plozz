import Foundation

/// Added signal amplitude, not device volume or a perceived-loudness target.
public enum PlayerVolumeBoost: Int, CaseIterable, Sendable {
    case off = 0, quarter = 25, half = 50, threeQuarters = 75, double = 100
    case extra150 = 150, extra200 = 200, extra250 = 250, extra300 = 300

    public var amplitude: Float { 1 + Float(rawValue) / 100 }
    public var gainDB: Double { 20 * log10(Double(amplitude)) }
}

/// Cross-session playback speed used by the transport controls.
///
/// Per-stream tunables (audio/subtitle delay, dialog-enhance) are intentionally
/// NOT persisted globally: those are content-specific and surprising to carry
/// across files. They reset on every `load`.
public protocol PlaybackPreferencesStoring: Sendable {
    func loadPlaybackSpeed() -> Double
    func savePlaybackSpeed(_ speed: Double)
}

public final class PlaybackPreferencesStore: PlaybackPreferencesStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let speedKey: String
    private let volumeBoostKey: String
    private let spatialBoostKey: String

    /// - Parameter namespace: per-profile scope. `nil` (the default/primary
    ///   profile) uses the legacy un-suffixed key; other profiles pass their
    ///   `Profile.id`.
    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.speedKey = SettingsKey.scoped("com.plozz.playback.speed", namespace: namespace)
        self.volumeBoostKey = SettingsKey.scoped("com.plozz.playback.volumeBoost", namespace: namespace)
        self.spatialBoostKey = SettingsKey.scoped("com.plozz.playback.volumeBoostForSpatialAudio", namespace: namespace)
    }

    public func loadVolumeBoost() -> PlayerVolumeBoost {
        PlayerVolumeBoost(rawValue: defaults.integer(forKey: volumeBoostKey)) ?? .off
    }

    public func saveVolumeBoost(_ boost: PlayerVolumeBoost) {
        defaults.set(boost.rawValue, forKey: volumeBoostKey)
    }

    /// An absent decision is not permission to replace spatial audio.
    public var volumeBoostForSpatialAudio: Bool? {
        get { defaults.object(forKey: spatialBoostKey) as? Bool }
        set { defaults.set(newValue, forKey: spatialBoostKey) }
    }

    public func loadPlaybackSpeed() -> Double {
        let raw = defaults.object(forKey: speedKey) as? Double ?? 1.0
        return max(0.25, min(4.0, raw))
    }

    public func savePlaybackSpeed(_ speed: Double) {
        let clamped = max(0.25, min(4.0, speed))
        defaults.set(clamped, forKey: speedKey)
    }
}
