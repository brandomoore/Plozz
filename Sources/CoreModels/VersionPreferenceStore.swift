import Foundation

public protocol VersionPreferenceStoring: Sendable {
    var selectionMode: PlaybackVersionSelectionMode { get }
    var remembersSeriesVersions: Bool { get }
    func preferredVersionID(forTitle titleID: String) -> String?
    func setPreferredVersionID(_ versionID: String?, forTitle titleID: String)

    /// File IDs belong to individual episodes. Remember the requested format separately so it
    /// can match other episodes of the same show.
    func preferredVersionDescriptor(forTitle titleID: String) -> MediaVersionDescriptor?
    func setPreferredVersionDescriptor(
        _ descriptor: MediaVersionDescriptor?,
        forTitle titleID: String
    )
}

public extension VersionPreferenceStoring {
    var selectionMode: PlaybackVersionSelectionMode { .automatic }
    var remembersSeriesVersions: Bool { true }

    func shouldRememberVersion(for item: MediaItem) -> Bool {
        remembersSeriesVersions || (item.seriesID == nil && item.kind != .series && item.kind != .season)
    }

    func preferredVersionDescriptor(forTitle titleID: String) -> MediaVersionDescriptor? {
        nil
    }

    func setPreferredVersionDescriptor(
        _ descriptor: MediaVersionDescriptor?,
        forTitle titleID: String
    ) {}

    func rememberVersion(_ version: MediaVersion, forTitle titleID: String) {
        setPreferredVersionID(version.id, forTitle: titleID)
        let descriptor = MediaVersionDescriptor(version: version)
        setPreferredVersionDescriptor(descriptor.isEmpty ? nil : descriptor, forTitle: titleID)
    }
}

public final class VersionPreferenceStore: VersionPreferenceStoring, @unchecked Sendable {
    static let versionsKey = "com.plozz.playback.preferredVersions"
    static let descriptorsKey = "com.plozz.playback.preferredVersionShapes"
    /// All titles share one preferences dictionary. Lock across instances or concurrent
    /// read-modify-write operations can erase another title's choice.
    private static let lock = NSLock()
    private let defaults: UserDefaults
    private let baseKey: String
    private let descriptorKey: String
    private let playbackSettings: PlaybackSettingsStore

    /// Nil identifies the default profile and preserves its legacy unsuffixed key.
    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.playbackSettings = PlaybackSettingsStore(defaults: defaults, namespace: namespace)
        self.baseKey = SettingsKey.scoped(Self.versionsKey, namespace: namespace)
        self.descriptorKey = SettingsKey.scoped(Self.descriptorsKey, namespace: namespace)
    }

    public var remembersSeriesVersions: Bool {
        playbackSettings.load().rememberVersionPerSeries
    }

    public var selectionMode: PlaybackVersionSelectionMode {
        playbackSettings.load().versionSelectionMode ?? .automatic
    }

    public func preferredVersionID(forTitle titleID: String) -> String? {
        guard !titleID.isEmpty else { return nil }
        return synchronized {
            let map = defaults.dictionary(forKey: baseKey) as? [String: String]
            return map?[titleID]
        }
    }

    public func setPreferredVersionID(_ versionID: String?, forTitle titleID: String) {
        guard !titleID.isEmpty else { return }
        synchronized {
            var map = (defaults.dictionary(forKey: baseKey) as? [String: String]) ?? [:]
            if let versionID {
                map[titleID] = versionID
            } else {
                map.removeValue(forKey: titleID)
            }
            defaults.set(map, forKey: baseKey)
        }
    }

    public func preferredVersionDescriptor(forTitle titleID: String) -> MediaVersionDescriptor? {
        guard !titleID.isEmpty,
              let data = synchronized({
                  let map = defaults.dictionary(forKey: descriptorKey) as? [String: Data]
                  return map?[titleID]
              })
        else { return nil }
        return try? JSONDecoder().decode(MediaVersionDescriptor.self, from: data)
    }

    public func setPreferredVersionDescriptor(
        _ descriptor: MediaVersionDescriptor?,
        forTitle titleID: String
    ) {
        guard !titleID.isEmpty else { return }
        synchronized {
            var map = (defaults.dictionary(forKey: descriptorKey) as? [String: Data]) ?? [:]
            if let descriptor, let data = CanonicalJSON.encode(descriptor) {
                map[titleID] = data
            } else {
                map.removeValue(forKey: titleID)
            }
            defaults.set(map, forKey: descriptorKey)
        }
    }

    private func synchronized<T>(_ body: () -> T) -> T {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return body()
    }
}
