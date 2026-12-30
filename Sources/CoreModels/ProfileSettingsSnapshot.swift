import Foundation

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
        "com.plozz.playback.preferredVersions",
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
        "com.plozz.homeLibraryVisibility",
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
        var entries: [String: Data] = [:]
        for base in transferableBaseKeys {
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
