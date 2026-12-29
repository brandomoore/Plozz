import Foundation

/// A serialized copy of one profile's transferable per-profile settings, moved
/// device→device by Sync & Setup so a newly set-up device mirrors the source's
/// preferences (theme, playback, subtitles, etc.) rather than starting at
/// defaults. NON-SECRET: these are user preference values only.
///
/// Values are captured straight from the profile-namespaced `UserDefaults` keys
/// the settings stores already use, so this stays in lockstep with them without
/// re-encoding each settings type. Only the base keys in
/// `ProfileSettingsTransfer.transferableBaseKeys` travel — device- and
/// platform-specific settings (UI density, navigation style, accidental-exit
/// prevention), device-local debug (diagnostics), the sync feature flag itself,
/// and device-capability flags are deliberately kept local.
public struct ProfileSettingsSnapshot: Codable, Hashable, Sendable {
    public var profileID: String
    /// base settings key → property-list-encoded value blob.
    public var entries: [String: Data]

    public init(profileID: String, entries: [String: Data]) {
        self.profileID = profileID
        self.entries = entries
    }
}

public enum ProfileSettingsTransfer {
    /// The per-profile preference base keys that are safe and meaningful to carry
    /// across devices. Curated allow-list (explicit on purpose): a new setting is
    /// device-local until it's deliberately added here.
    ///
    /// Deliberately EXCLUDED:
    ///  - `com.plozz.uiDensity` (touch vs. TV density — platform-specific)
    ///  - `com.plozz.nightShift` (each profile configures Circadian Mode per device)
    ///  - `com.plozz.seasonPickerStyle` (season navigation varies by device)
    ///  - `navigationStyle` (tab bar vs. sidebar — platform-specific)
    ///  - `preventsAccidentalExit` (tvOS remote behavior — platform-specific)
    ///  - `detailZoomEnabled` (retired title-transition preference)
    ///  - `com.plozz.diagnosticsSettings` (device-local debugging)
    ///  - `com.plozz.syncSetup.enabled` (the sync flag itself — must not propagate)
    ///  - `com.plozz.musicAvailability` (a per-device capability, not a preference)
    ///  - `com.plozz.deviceExternalPlayer` (shared by viewers on this device only)
    ///  - `com.plozz.deviceTopShelf` (current Apple TV system user's Top Shelf preferences)
    ///  - `com.plozz.losslessSurround` (connected audio setup, shared by viewers on this device)
    ///  - `com.plozz.spatialAudioLayout` (retired device-local rendering layout)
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

    /// Capture the transferable settings for one profile namespace (`nil` = the
    /// default profile's un-suffixed keys). Missing keys are skipped, so only
    /// values the user actually set travel.
    public static func capture(
        namespace: String?,
        defaults: UserDefaults = .standard
    ) -> [String: Data] {
        var entries: [String: Data] = [:]
        for base in transferableBaseKeys {
            let key = SettingsKey.scoped(base, namespace: namespace)
            guard let value = defaults.object(forKey: key) else { continue }
            // Canonicalize so the SAME logical value always yields the SAME bytes.
            // Without this, a value stored as a JSON `Data` blob whose Codable type
            // has `Dictionary` properties re-encodes with NON-DETERMINISTIC key
            // order every time a settings model's `didSet` re-saves it (e.g. when
            // applying a remote change rebuilds the active profile's models). That
            // made `capture` return different bytes for unchanged settings, so the
            // sync mirror saw a phantom "change", re-stamped the record, and the
            // devices ping-ponged republishes forever — starving real fetches and
            // producing the "works maybe once, then wildly inconsistent" behavior.
            // Wrap in an array so scalar values (Bool/Int/String) are valid
            // top-level property-list roots too.
            let canonical = canonicalize(value, baseKey: base)
            if let data = encodePropertyList(canonical) {
                entries[base] = data
            }
        }
        return entries
    }

    private static func encodePropertyList(_ value: Any) -> Data? {
        let wrapped = [value]
        // Binary plists do not canonicalize native dictionary order. XML does,
        // but must round-trip losslessly (fractional dates may not, for example).
        if value is [String: Any] || value is [Any],
           let xml = try? PropertyListSerialization.data(fromPropertyList: wrapped, format: .xml, options: 0),
           let decoded = try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil) as? [Any],
           NSArray(array: wrapped).isEqual(to: decoded) {
            return xml
        }
        return try? PropertyListSerialization.data(fromPropertyList: wrapped, format: .binary, options: 0)
    }

    /// Normalize a persisted settings value into a byte-stable form. A `Data` blob
    /// that is really JSON (the common case — most settings stores persist
    /// `JSONEncoder().encode(...)` output) is re-serialized with SORTED keys so
    /// dictionary ordering can't vary run-to-run. Known set-valued fields are
    /// sorted without changing ordered arrays. Everything else is returned
    /// unchanged: native collections use lossless sorted XML during capture,
    /// while a non-JSON `Data` blob is left as its (stable) bytes.
    static func canonicalize(_ value: Any, baseKey: String? = nil) -> Any {
        if baseKey == DetailPageSettingsStore.baseKey, var detail = value as? [String: Any] {
            detail.removeValue(forKey: "seasonPickerStyle")
            return detail
        }
        guard let data = value as? Data else { return value }
        guard var object = try? JSONSerialization.jsonObject(
            with: data, options: [.fragmentsAllowed]) else { return value }
        if baseKey == "com.plozz.playbackSettings", var playback = object as? [String: Any] {
            // Old clients/snapshots still contain the retired profile field.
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

    /// Reinstall captured settings into a profile namespace on this device.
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

    /// Write ONE captured setting (a single base key's blob, as produced by `capture`)
    /// into a profile namespace. Used by the V3 per-setting record sync so an exact
    /// remote change writes exactly that key.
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

    /// Remove ONE setting key from a profile namespace (a synced deletion → this
    /// device reverts that key to its default).
    public static func removeOne(
        baseKey: String, namespace: String?, defaults: UserDefaults = .standard
    ) {
        guard transferableBaseKeys.contains(baseKey) else { return }
        let key = SettingsKey.scoped(baseKey, namespace: namespace)
        if baseKey == DetailPageSettingsStore.baseKey {
            DetailPageSettingsStore(defaults: defaults, namespace: namespace).preserveLegacyPicker()
        }
        if baseKey == ArtworkSettingsStore.storageKey || baseKey == CardCaptionSettingsStore.storageKey {
            // An inactive profile may never have loaded these stores. A synced
            // reset is authoritative, not permission to import legacy settings again.
            defaults.set(true, forKey: key + ".migrated")
        }
        defaults.removeObject(forKey: key)
    }
}
