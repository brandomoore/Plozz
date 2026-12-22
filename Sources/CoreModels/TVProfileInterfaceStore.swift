#if os(tvOS)
import Foundation
import OSLog

/// tvOS restarts the app with a different defaults domain when the system user
/// changes. Keep the existing settings stores and cloud paths reading that domain,
/// but restore the household's interface choices before building any view models.
@MainActor
final class TVProfileInterfaceStore {
    nonisolated static let storageKey = "com.plozz.profiles.interface.v1"
    private static let pendingKey = storageKey + ".pending"
    private static let logger = Logger(subsystem: "com.plozz.app", category: "profiles")

    // Deliberately independent of cross-device transfer. TV navigation and
    // density belong here; account grants, cached content and Top Shelf do not.
    private static let baseKeys = [
        NavigationStyle.storageKey, "com.plozz.navigationLibraryLayout", "preventsAccidentalExit",
        NavigationStyleSettingsStore.discoverInSearchKey, "com.plozz.homeLibraryVisibility",
        "com.plozz.uiDensity", "com.plozz.appTheme", ThemeSettingsStore.gradientStorageKey,
        TransparencyPreference.storageKey, "com.plozz.cardStyle", "com.plozz.cardFocusStyle",
        CardCaptionSettingsStore.storageKey, ArtworkSettingsStore.storageKey,
        "com.plozz.watchStatusIndicator", WatchStatusIndicatorSettingsStore.episodeCountStorageKey,
        WatchStatusIndicatorSettingsStore.episodeCountStyleStorageKey,
        WatchStatusIndicatorSettingsStore.progressBarsStorageKey, WatchStatusIndicatorSettingsStore.colorStorageKey,
        ContentRatingSettingsStore.storageKey, "com.plozz.heroSettings", "com.plozz.heroBackgroundSettings",
        DetailPageSettingsStore.baseKey, LibraryPresentationSettingsStore.storageKey, "com.plozz.musicLandingLayout"
    ]

    // A missing entry can still migrate from another user's legacy defaults.
    // An empty array is an explicit reset and must win over a stale local value.
    private typealias Settings = [String: [NSObject]]
    private var saved: [String: Settings] = [:]
    private var keys: [String: [String: String]] = [:]
    private let defaults: UserDefaults
    private let household: any SecureStoring
    private var observation: UserDefaultsObservation?
    private var pending: Set<String>
    private var updating = false

    init?(defaults: UserDefaults, household: any SecureStoring, profiles: [Profile], root: String?) throws {
        self.defaults = defaults
        self.household = household
        pending = Set(defaults.stringArray(forKey: Self.pendingKey) ?? [])
        if let encoded = try household.readString(for: Self.storageKey) {
            do {
                guard let data = Data(base64Encoded: encoded),
                      let values = try PropertyListSerialization.propertyList(from: data, format: nil)
                        as? [String: Settings] else { throw CocoaError(.fileReadCorruptFile) }
                saved = values
            } catch {
                Self.logger.error("Unreadable household interface preferences; leaving shared and local values untouched")
                return nil
            }
        }
        updateProfiles(profiles, root: root)
        observation = UserDefaultsObservation(defaults: defaults) { [weak self] in self?.saveChanges() }
    }

    func updateProfiles(_ profiles: [Profile], root: String?) {
        let ids = Set(profiles.lazy.filter { $0.pendingSyncedDeletion != true }.map(\.id))
        guard ids != Set(keys.keys) else { return }
        var migrations: [String] = []
        updating = true
        keys = keys.filter { ids.contains($0.key) }
        for profile in profiles where ids.contains(profile.id) && keys[profile.id] == nil {
            let namespace = profile.settingsNamespace(isDefault: profile.id == root)
            let migrationKey = SettingsKey.scoped(Self.storageKey + ".migrated", namespace: namespace)
            let migrated = defaults.bool(forKey: migrationKey)
            var scoped: [String: String] = [:]
            for base in Self.baseKeys {
                let key = SettingsKey.scoped(base, namespace: namespace)
                scoped[base] = key
                guard !pending.contains(key) else { continue }
                let local = defaults.object(forKey: key) as? NSObject
                guard let entry = saved[profile.id]?[base] else {
                    // After a household erase, another system user's old defaults
                    // must not seed the new household a second time.
                    if migrated && local != nil { defaults.removeObject(forKey: key) }
                    continue
                }
                if entry.isEmpty && ProfileSettingsTransfer.transferableBaseKeys.contains(base) {
                    ProfileSettingsTransfer.removeOne(baseKey: base, namespace: namespace, defaults: defaults)
                } else if entry.first != local {
                    defaults.set(entry.first, forKey: key)
                }
            }
            keys[profile.id] = scoped
            if !migrated { migrations.append(migrationKey) }
        }
        updating = false
        saveChanges()
        for key in migrations { defaults.set(true, forKey: key) }
    }

    func reset() {
        updating = true
        for scoped in keys.values {
            for key in scoped.values { defaults.removeObject(forKey: key) }
        }
        saved.removeAll()
        keys.removeAll()
        pending.removeAll()
        defaults.removeObject(forKey: Self.pendingKey)
        updating = false
    }

    private func saveChanges() {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        var next = saved
        for id in saved.keys where keys[id] == nil { next[id] = nil }
        var changed: Set<String> = []
        for (id, scoped) in keys {
            for (base, key) in scoped {
                let value = defaults.object(forKey: key) as? NSObject
                guard value != saved[id]?[base]?.first else { continue }
                next[id, default: [:]][base] = value.map { [$0] } ?? []
                changed.insert(key)
            }
        }
        do {
            if !changed.isEmpty || next.count != saved.count {
                let data = try PropertyListSerialization.data(fromPropertyList: next, format: .binary, options: 0)
                try household.setString(data.base64EncodedString(), for: Self.storageKey)
                saved = next
            }
            if !pending.isEmpty {
                pending.removeAll()
                defaults.removeObject(forKey: Self.pendingKey)
            }
        } catch {
            // Do not let an older household value undo a failed edit on relaunch.
            if pending != changed {
                pending = changed
                defaults.set(changed.sorted(), forKey: Self.pendingKey)
            }
            Self.logger.error("Could not save household interface preferences; retaining local edits for retry")
        }
    }
}
#endif
