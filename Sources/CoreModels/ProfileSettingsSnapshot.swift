import Foundation
import OSLog

public struct ProfileSettingsSnapshot: Codable, Hashable, Sendable {
    public var profileID: String
    public var entries: [String: Data]

    public init(profileID: String, entries: [String: Data]) {
        self.profileID = profileID
        self.entries = entries
    }
}

public enum ProfileSettingsTransfer {
    public static let transferableBaseKeys: [String] = [
        "com.plozz.appTheme",
        ThemeSettingsStore.gradientStorageKey,
        ContentRatingSettingsStore.storageKey,
        "transparencyPreference",
        "com.plozz.cardStyle",
        CardCaptionSettingsStore.storageKey,
        ArtworkSettingsStore.storageKey,
        "com.plozz.watchStatusIndicator",
        WatchStatusIndicatorSettingsStore.episodeCountStorageKey,
        WatchStatusIndicatorSettingsStore.progressBarsStorageKey,
        WatchStatusIndicatorSettingsStore.episodeCountStyleStorageKey,
        WatchStatusIndicatorSettingsStore.colorStorageKey,
        "com.plozz.playbackSettings",
        VersionPreferenceStore.versionsKey,
        VersionPreferenceStore.descriptorsKey,
        "com.plozz.playback.speed",
        "com.plozz.subtitleBehavior",
        "com.plozz.subtitlePolicyOverrides",
        "com.plozz.subtitleStyle",
        "com.plozz.captionSettings",
        "com.plozz.audioPolicyOverrides",
        "com.plozz.spoilerSettings",
        "com.plozz.heroBackgroundSettings",
        "com.plozz.detailPageSettings",
        "com.plozz.heroSettings",
        HomeLibraryVisibilityStore.storageKey,
        LibraryBrowsePreferencesStore.storageKey,
        WatchlistBrowsePreferencesStore.storageKey,
        DiscoverFiltersStore.storageKey,
        NavigationStyleSettingsStore.discoverInSearchKey,
        LibraryPresentationSettingsStore.storageKey,
        "com.plozz.homeLayout.v2",
        "home-content",
        "com.plozz.musicLandingLayout",
        "com.plozz.themeMusicSettings",
        "com.plozz.seriesTrackPreferences",
        "musicShowTrackDetails",
        "musicLyricsEnabled",
        "musicPlayerAppearance",
    ]

    public static func capture(
        namespace: String?,
        defaults: UserDefaults = .standard
    ) -> [String: Data] {
        capture(namespace: namespace, defaults: defaults, keys: transferableBaseKeys)
    }

    private static func capture(namespace: String?, defaults: UserDefaults, keys: [String]) -> [String: Data] {
        var entries: [String: Data] = [:]
        for base in keys {
            let key = SettingsKey.scoped(base, namespace: namespace)
            guard let value = defaults.object(forKey: key) else { continue }
            // Sync compares encoded bytes, so changing dictionary key order alone can
            // make devices republish the same settings indefinitely.
            let canonical = canonicalize(value, baseKey: base)
            if let data = encodePropertyList(canonical) {
                entries[base] = data
            }
        }
        return entries
    }

    private static func encodePropertyList(_ value: Any) -> Data? {
        let wrapped = [value]
        // Binary plists do not stabilize dictionary order, but XML can lose fractional date
        // precision. Use XML only if the value survives a round trip.
        if value is [String: Any] || value is [Any],
           let xml = try? PropertyListSerialization.data(fromPropertyList: wrapped, format: .xml, options: 0),
           let decoded = try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil) as? [Any],
           NSArray(array: wrapped).isEqual(to: decoded) {
            return xml
        }
        return try? PropertyListSerialization.data(fromPropertyList: wrapped, format: .binary, options: 0)
    }

    static func canonicalize(_ value: Any, baseKey: String? = nil) -> Any {
        if baseKey == DetailPageSettingsStore.baseKey, var detail = value as? [String: Any] {
            detail.removeValue(forKey: "seasonPickerStyle")
            return detail
        }
        guard let data = value as? Data else { return value }
        guard var object = try? JSONSerialization.jsonObject(
            with: data, options: [.fragmentsAllowed]) else { return value }
        if baseKey == "com.plozz.playbackSettings", var playback = object as? [String: Any] {
            playback.removeValue(forKey: "externalPlayer")
            object = playback
        }
        if baseKey == "com.plozz.heroSettings", var hero = object as? [String: Any],
           let libraries = hero["randomLibraryKeys"] as? [String] {
            hero["randomLibraryKeys"] = Set(libraries).sorted()
            object = hero
        }
        guard let canonical = try? JSONSerialization.data(
                withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed])
        else { return value }
        return canonical
    }

    public static func apply(
        _ entries: [String: Data],
        namespace: String?,
        defaults: UserDefaults = .standard
    ) {
        for base in transferableBaseKeys {
            guard let data = entries[base] else { continue }
            applyOne(baseKey: base, blob: data, namespace: namespace, defaults: defaults)
        }
    }

    public static func applyOne(
        baseKey: String, blob: Data, namespace: String?, defaults: UserDefaults = .standard
    ) {
        guard transferableBaseKeys.contains(baseKey) else { return }
        guard let unwrapped = try? PropertyListSerialization.propertyList(
            from: blob, options: [], format: nil) as? [Any], let value = unwrapped.first else { return }
        if baseKey == DetailPageSettingsStore.baseKey {
            DetailPageSettingsStore(defaults: defaults, namespace: namespace).preserveLegacyPicker()
        }
        defaults.set(canonicalize(value, baseKey: baseKey), forKey: SettingsKey.scoped(baseKey, namespace: namespace))
    }

    public static func removeOne(
        baseKey: String, namespace: String?, defaults: UserDefaults = .standard
    ) {
        guard transferableBaseKeys.contains(baseKey) else { return }
        let key = SettingsKey.scoped(baseKey, namespace: namespace)
        if baseKey == DetailPageSettingsStore.baseKey {
            DetailPageSettingsStore(defaults: defaults, namespace: namespace).preserveLegacyPicker()
        }
        if baseKey == ArtworkSettingsStore.storageKey || baseKey == CardCaptionSettingsStore.storageKey {
            // Mark even an inactive profile as migrated so its first store load cannot
            // undo a synced reset by importing legacy settings.
            defaults.set(true, forKey: key + ".migrated")
        }
        defaults.removeObject(forKey: key)
    }
}

extension ClientDevice {
    package var navigationSyncFamily: String? {
        switch self {
        case .appleTV: "tv"
        case .iPhone: "phone"
        case .iPad: "pad"
        case .mac: "mac"
        case .unknown: nil
        }
    }
}

extension ProfileSettingsTransfer {
    package static let observedCloudKeys = transferableBaseKeys + [NavigationLibraryLayoutStore.storageKey]
        + (ClientDevice.current == .appleTV ? [NavigationStyle.storageKey] : [])

    private static let homeKey = HomeLibraryVisibilityStore.storageKey
    private static let sharedKeys = transferableBaseKeys.filter { $0 != homeKey }
    private static let logger = Logger(subsystem: "com.plozz.app", category: "sync")

    package static func captureCloud(
        profileID: String, namespace: String?, defaults: UserDefaults, device: ClientDevice,
        fallback: [SyncRecordID: Data], into records: inout [SyncRecordID: Data]
    ) {
        func name(_ key: String, family: String? = nil) -> String {
            SyncRecordKey(kind: .setting, id: profileID, subkey: key, deviceFamily: family).recordName
        }
        for (key, value) in capture(namespace: namespace, defaults: defaults, keys: sharedKeys) {
            records[name(key)] = value
        }
        let family = device.navigationSyncFamily
        do {
            let home = try CloudHome(defaults.data(forKey: SettingsKey.scoped(homeKey, namespace: namespace)))
            if let family, let title = home.watchlistName {
                records[name("watchlistName", family: family)] = CanonicalJSON.encode(title)
            }
            let shared = try home.sharedData()
            let key = name(homeKey)
            if let prior = fallback[key], let baseline = try? CloudHome(record: prior),
               try baseline.sharedData() == shared {
                records[key] = prior
            } else if let shared {
                records[key] = encodePropertyList(shared)
            }
        } catch {
            logger.error("Could not read Home preferences; retaining the sync baseline")
            records[name(homeKey)] = fallback[name(homeKey)]
            if let family {
                let key = name("watchlistName", family: family)
                records[key] = fallback[key]
            }
        }
        guard let family else { return }
        let layoutKey = SettingsKey.scoped(NavigationLibraryLayoutStore.storageKey, namespace: namespace)
        if let data = defaults.data(forKey: layoutKey) {
            let key = name("layout", family: family)
            if let layout = CanonicalJSON.decode(NavigationLibraryLayout.self, from: data) {
                records[key] = CanonicalJSON.encode(layout)
            } else {
                logger.error("Could not read navigation layout; retaining the sync baseline")
                records[key] = fallback[key]
            }
        }
        if device == .appleTV,
           let style = defaults.string(forKey: SettingsKey.scoped(NavigationStyle.storageKey, namespace: namespace)) {
            records[name("style", family: family)] = CanonicalJSON.encode(style)
        }
    }

    package static func applyCloud(
        _ key: SyncRecordKey, value: Data?, namespace: String?, defaults: UserDefaults, device: ClientDevice
    ) -> Bool {
        let localHome = SettingsKey.scoped(homeKey, namespace: namespace)
        do {
            if let family = key.deviceFamily {
                guard family == device.navigationSyncFamily else { return false }
                switch key.subkey {
                case "layout":
                    if let value { _ = try JSONDecoder().decode(NavigationLibraryLayout.self, from: value) }
                    defaults.set(value, forKey: SettingsKey.scoped(NavigationLibraryLayoutStore.storageKey, namespace: namespace))
                case "style" where device == .appleTV:
                    let style = try value.map { try JSONDecoder().decode(NavigationStyle.self, from: $0) }
                    defaults.set(style?.rawValue, forKey: SettingsKey.scoped(NavigationStyle.storageKey, namespace: namespace))
                case "watchlistName":
                    var home = try CloudHome(defaults.data(forKey: localHome))
                    home.watchlistName = try value.map { try JSONDecoder().decode(String.self, from: $0) }
                    defaults.set(try home.encoded(), forKey: localHome)
                default: return false
                }
            } else if key.subkey == homeKey {
                var home = try CloudHome(record: value)
                home.watchlistName = try CloudHome(defaults.data(forKey: localHome)).watchlistName
                defaults.set(try home.encoded(), forKey: localHome)
            } else if let value {
                applyOne(baseKey: key.subkey, blob: value, namespace: namespace, defaults: defaults)
            } else {
                removeOne(baseKey: key.subkey, namespace: namespace, defaults: defaults)
            }
            return true
        } catch {
            logger.error("Could not apply synced preferences; retaining local values")
            return false
        }
    }

    private struct CloudHome {
        private static let watchlist = HomeRowID.global(.watchlist).presentationID
        private var fields: [String: Any] = [:]

        init(record: Data?) throws {
            try self.init(record.map { blob in
                let wrapped = try PropertyListDecoder().decode([Data].self, from: blob)
                guard let data = wrapped.first else { throw CocoaError(.fileReadCorruptFile) }
                return data
            })
        }

        init(_ data: Data?) throws {
            guard let data else { return }
            guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            self.fields = fields
        }

        var watchlistName: String? {
            get { (fields["homeRowNames"] as? [String: Any])?[Self.watchlist] as? String }
            set {
                var names = fields["homeRowNames"] as? [String: Any] ?? [:]
                names[Self.watchlist] = newValue
                fields["homeRowNames"] = names.isEmpty ? nil : names
            }
        }

        func encoded() throws -> Data? {
            fields.isEmpty ? nil : try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
        }

        func sharedData() throws -> Data? {
            var shared = self
            shared.watchlistName = nil
            return try shared.encoded()
        }
    }
}
