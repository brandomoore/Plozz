import Foundation
import Observation
#if canImport(OSLog)
import OSLog
#endif

/// Persists the household's `Profile`s, the active profile selection, and each
/// profile's chosen subset of the shared account pool.
///
/// All data here is **non-secret** and lives in `UserDefaults` (mirroring the
/// other settings stores). Tokens and the account pool itself stay
/// household-global in `FeatureAuth.AccountStore`; a profile only records *which*
/// `Account.id`s it uses.
///
/// The first/default profile is the one created by `migrateLegacyIfNeeded()` on
/// upgrade. It uses a `nil` settings namespace (see `Profile.settingsNamespace`)
/// so an existing install keeps its theme/spoiler/caption/diagnostics settings
/// without a copy step, and falls back to the legacy global active-account set
/// when it has no explicitly-stored one.
public protocol ProfilePersisting: Sendable {
    /// All profiles, in stable (created-at) order.
    func loadProfiles() -> [Profile]
    func readProfiles() throws -> [Profile]
    /// Replaces the full profile list.
    func saveProfiles(_ profiles: [Profile])
    func readSourceMigration() throws -> ProfileSourceMigration?
    func writeSourceMigration(_ migration: ProfileSourceMigration) throws
    /// The selected profile id, if one was persisted.
    func activeProfileID() -> String?
    func activeProfileID(in roster: [Profile]) -> String?
    /// Persists (or clears) the selected profile id.
    func setActiveProfileID(_ id: String?)
    /// When each profile was last opened **on this device**, keyed by profile id.
    /// Missing entries mean "never opened here".
    func lastUsedDates() -> [String: Date]
    /// Stamps a profile as opened on this device, now.
    func markProfileUsed(_ profileID: String, at date: Date)
    /// The account-id subset this profile uses, or `nil` if it never set one
    /// (callers then fall back to the household default).
    func activeAccountIDs(forProfile profileID: String) -> [String]?
    /// Only a confirmed absent selection returns nil; storage/decoding failures throw.
    func readActiveAccountIDs(forProfile profileID: String) throws -> [String]?
    /// Records the account-id subset for a profile.
    func setActiveAccountIDs(_ ids: [String], forProfile profileID: String)
    /// Remove a profile's explicit account selection (revert to "never chose" = all).
    func clearActiveAccountIDs(forProfile profileID: String)
    /// One-time bootstrap: if no profiles exist yet, create a single default
    /// profile (seeded from `defaultName`/`defaultActiveAccountIDs`) and make it
    /// active. Idempotent; returns the profile list after running.
    @discardableResult
    func migrateLegacyIfNeeded(defaultName: String, defaultActiveAccountIDs: [String]) -> [Profile]

    // MARK: Household preferences
    //
    // These live alongside the shared profile list. Startup sign-in is a
    // separate device preference owned by AppRuntime.

    /// Which profile owns the UN-NAMESPACED settings keys, or `nil` when nobody
    /// does.
    ///
    /// Settings are stored per profile as `base.<profileID>`, except for one
    /// profile whose keys are the bare `base` (see ``SettingsKey/scoped(_:namespace:)``).
    /// Which profile that is used to be DERIVED — the sentinel default, else
    /// whichever profile happened to sort first — so deleting the first profile
    /// would have silently handed its stored settings to whoever became first
    /// next. That is why deletion was refused outright.
    ///
    /// Recording the owner makes it stable: the answer no longer moves when the
    /// list does, so any profile can be deleted without another inheriting its
    /// settings.
    func rootNamespaceOwnerID() -> String?
    /// Persists (or clears with `nil`) the owner of the un-namespaced keys.
    func setRootNamespaceOwnerID(_ id: String?)

    /// Whether the one-time first-run profile setup (seed the default profile
    /// from the first sign-in, then confirm it) has completed. Household-wide,
    /// so signing out of everything and re-adding a server never re-seeds a
    /// profile the user has since customized.
    func firstRunProfileSetupComplete() -> Bool
    /// Persists whether the one-time first-run profile setup has completed.
    func setFirstRunProfileSetupComplete(_ value: Bool)

    /// The household's Parental PIN, or `nil` when none is set (the default).
    ///
    /// Household-wide by design — see ``ParentalPIN``. Stored beside the profile
    /// list so every Apple TV system user sees the same value.
    func parentalPIN() -> ParentalPIN?
    /// Persists (or clears with `nil`) the household's Parental PIN.
    func setParentalPIN(_ value: ParentalPIN?)

    /// Debug-only: wipes all household profile state (profiles, the active
    /// selection, household preference overrides, and the first-run flag) so
    /// the next launch behaves like a brand-new install.
    func resetForDebugging()
    func resetForSyncErasure() throws
}

extension ProfilePersisting {
    public func readProfiles() throws -> [Profile] { loadProfiles() }
    public func activeProfileID(in roster: [Profile]) -> String? {
        guard let id = activeProfileID(), roster.contains(where: { $0.id == id }) else { return nil }
        return id
    }
    public func readSourceMigration() throws -> ProfileSourceMigration? { nil }
    public func writeSourceMigration(_ migration: ProfileSourceMigration) throws {
        throw ProfilesModel.AccountSelectionError.unavailable
    }
    // Default no-op implementations so optional stores (tests/previews) do not
    // need to opt into the household-preferences additions to keep compiling.
    public func firstRunProfileSetupComplete() -> Bool { false }
    public func setFirstRunProfileSetupComplete(_ value: Bool) {}
    public func parentalPIN() -> ParentalPIN? { nil }
    public func setParentalPIN(_ value: ParentalPIN?) {}
    public func resetForDebugging() {}
    public func resetForSyncErasure() throws { resetForDebugging() }
    public func clearActiveAccountIDs(forProfile profileID: String) {}
    public func rootNamespaceOwnerID() -> String? { nil }
    public func setRootNamespaceOwnerID(_ id: String?) {}
    public func readActiveAccountIDs(forProfile profileID: String) throws -> [String]? {
        activeAccountIDs(forProfile: profileID)
    }
}

/// Installation-local cutover evidence. IDs only; never credentials or source URLs.
public struct ProfileSourceMigration: Codable, Equatable, Sendable {
    var pending: [String: [String]]
    var recoveryProfileID: String?
    var recoveryAccountIDs: Set<String>
}

public final class ProfileStore: ProfilePersisting, @unchecked Sendable {
    private let defaults: UserDefaults
    /// When non-nil, the **shared** bits (profile list + per-profile active
    /// accounts) live here instead of `UserDefaults`. In production this is the
    /// user-independent Keychain so the household's profile set is visible to
    /// every Apple TV system user; the active *selection* stays per-user in
    /// `UserDefaults`. `nil` (tests/previews) keeps the all-`UserDefaults`
    /// behavior.
    private let secureStore: SecureStoring?
    private let lock = NSLock()
    /// Guards the one-time `UserDefaults` → shared store migration.
    private var didMigrateShared = false
    #if canImport(OSLog)
    private static let logger = Logger(subsystem: "com.plozz.app", category: "profiles")
    #endif

    private let profilesKey = "com.plozz.profiles.v1"
    private let sourceMigrationKey = "com.plozz.profiles.sourceMembership.v1"
    private let pendingSharedMembershipKeysKey = "com.plozz.profiles.pendingSharedMembershipKeys"
    private let activeProfileIDKey = "com.plozz.profiles.activeID"
    private let perProfileActiveAccountsPrefix = "com.plozz.profile.activeAccounts."
    /// Retired picker preference, retained only for the debug reset.
    private let legacyAskOnStartupKey = "com.plozz.profiles.askOnStartup"
    /// Per-device recency map, so the picker can lead with whoever watches here.
    ///
    /// Deliberately NOT on `Profile` and NOT synced: "who used this Apple TV
    /// last" is a fact about this device, and syncing it would also mean every
    /// profile switch published a record — churn on a channel whose whole design
    /// depends on writes being genuine edits.
    private let lastUsedKey = "com.plozz.profiles.lastUsed"
    /// Retired household flag ("Profiles are turned on"). Profiles are now always
    /// on, so nothing reads this — it's kept only so `resetForDebugging` purges
    /// the value left behind by older installs.
    private let legacyProfilesEnabledKey = "com.plozz.profiles.enabled"
    private let firstRunSetupKey = "com.plozz.profiles.firstRunSetupComplete"
    private let parentalPINKey = "com.plozz.profiles.parentalPIN"
    private let rootNamespaceOwnerKey = "com.plozz.profiles.rootNamespaceOwner"
    /// Stable id assigned to the migrated default profile so its identity is the
    /// same across launches and its `isDefault` status is unambiguous.
    public static let defaultProfileID = "com.plozz.profile.default"

    public init(defaults: UserDefaults = .standard, secureStore: SecureStoring? = nil) {
        self.defaults = defaults
        self.secureStore = secureStore
    }

    #if os(tvOS)
    @MainActor
    fileprivate func prepareInterface(for profiles: [Profile], root: String?) throws -> TVProfileInterfaceStore? {
        guard let secureStore, lock.withLock({ didMigrateShared }) else { return nil }
        return try TVProfileInterfaceStore(defaults: defaults, household: secureStore, profiles: profiles, root: root)
    }
    #endif

    // MARK: Profiles

    /// Read-only installation evidence, before bootstrap creates a default.
    public func hasPersistedProfiles() throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        if try defaultsDataLocked(profilesKey) != nil { return true }
        return try secureStore?.readString(for: profilesKey) != nil
    }

    public func loadProfiles() -> [Profile] {
        lock.lock(); defer { lock.unlock() }
        return loadProfilesLocked()
    }

    public func readProfiles() throws -> [Profile] {
        lock.lock(); defer { lock.unlock() }
        let data = try readProfileDataLocked(profilesKey)
        return try data.map { try JSONDecoder().decode([Profile].self, from: $0) } ?? []
    }

    public func saveProfiles(_ profiles: [Profile]) {
        lock.lock(); defer { lock.unlock() }
        saveProfilesLocked(profiles)
    }

    public func readSourceMigration() throws -> ProfileSourceMigration? {
        lock.lock(); defer { lock.unlock() }
        let data: Data?
        if let secureStore {
            data = try secureStore.readString(for: sourceMigrationKey).map { Data($0.utf8) }
        } else {
            data = try defaultsDataLocked(sourceMigrationKey)
        }
        return try data.map { try JSONDecoder().decode(ProfileSourceMigration.self, from: $0) }
    }

    public func writeSourceMigration(_ migration: ProfileSourceMigration) throws {
        lock.lock(); defer { lock.unlock() }
        let data = try JSONEncoder().encode(migration)
        if let secureStore {
            // Until the shared roster has committed, the per-user defaults still
            // own its memberships. Never publish a household-wide cutover then.
            guard ensureSharedMigratedLocked() == nil, didMigrateShared else {
                throw CocoaError(.fileWriteUnknown)
            }
            try secureStore.setString(String(decoding: data, as: UTF8.self), for: sourceMigrationKey)
        } else {
            defaults.set(data, forKey: sourceMigrationKey)
        }
    }

    public func activeProfileID() -> String? {
        lock.lock(); defer { lock.unlock() }
        return activeProfileIDLocked(in: loadProfilesLocked())
    }

    public func activeProfileID(in roster: [Profile]) -> String? {
        lock.lock(); defer { lock.unlock() }
        return activeProfileIDLocked(in: roster)
    }

    private func activeProfileIDLocked(in roster: [Profile]) -> String? {
        guard let id = defaults.string(forKey: activeProfileIDKey),
              roster.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    public func lastUsedDates() -> [String: Date] {
        lock.lock(); defer { lock.unlock() }
        guard let raw = defaults.dictionary(forKey: lastUsedKey) as? [String: Double] else { return [:] }
        return raw.mapValues { Date(timeIntervalSince1970: $0) }
    }

    public func markProfileUsed(_ profileID: String, at date: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        var raw = (defaults.dictionary(forKey: lastUsedKey) as? [String: Double]) ?? [:]
        raw[profileID] = date.timeIntervalSince1970
        // Drop entries for profiles that no longer exist so the map can't grow
        // without bound across a long-lived install.
        let known = Set(loadProfilesLocked().map(\.id))
        raw = raw.filter { known.contains($0.key) }
        defaults.set(raw, forKey: lastUsedKey)
    }

    public func setActiveProfileID(_ id: String?) {
        lock.lock(); defer { lock.unlock() }
        if let id {
            defaults.set(id, forKey: activeProfileIDKey)
        } else {
            defaults.removeObject(forKey: activeProfileIDKey)
        }
    }

    // MARK: Per-profile active accounts

    public func activeAccountIDs(forProfile profileID: String) -> [String]? {
        lock.lock(); defer { lock.unlock() }
        guard let data = sharedData(forKey: accountsKey(profileID)),
              let ids = try? JSONDecoder().decode([String].self, from: data) else {
            return nil
        }
        return ids
    }

    public func readActiveAccountIDs(forProfile profileID: String) throws -> [String]? {
        lock.lock(); defer { lock.unlock() }
        guard let data = try readProfileDataLocked(accountsKey(profileID)) else { return nil }
        return try JSONDecoder().decode([String].self, from: data)
    }

    private func readProfileDataLocked(_ key: String) throws -> Data? {
        if let secureStore {
            if ensureSharedMigratedLocked() == nil {
                guard didMigrateShared else { throw CocoaError(.fileReadUnknown) }
                return try secureStore.readString(for: key).map { Data($0.utf8) }
            }
        }
        return try defaultsDataLocked(key)
    }

    private func defaultsDataLocked(_ key: String) throws -> Data? {
        guard let value = defaults.object(forKey: key) else { return nil }
        guard let data = value as? Data else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    public func setActiveAccountIDs(_ ids: [String], forProfile profileID: String) {
        lock.lock(); defer { lock.unlock() }
        if let data = try? JSONEncoder().encode(ids) {
            setSharedData(data, forKey: accountsKey(profileID))
        }
    }

    public func clearActiveAccountIDs(forProfile profileID: String) {
        lock.lock(); defer { lock.unlock() }
        removeSharedData(forKey: accountsKey(profileID))
    }

    // MARK: Household preferences

    public func rootNamespaceOwnerID() -> String? {
        lock.lock(); defer { lock.unlock() }
        return defaults.string(forKey: rootNamespaceOwnerKey)
    }

    public func setRootNamespaceOwnerID(_ id: String?) {
        lock.lock(); defer { lock.unlock() }
        if let id, !id.isEmpty {
            defaults.set(id, forKey: rootNamespaceOwnerKey)
        } else {
            defaults.removeObject(forKey: rootNamespaceOwnerKey)
        }
    }

    public func firstRunProfileSetupComplete() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return readSharedBool(forKey: firstRunSetupKey) ?? false
    }

    public func setFirstRunProfileSetupComplete(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        writeSharedBool(value, forKey: firstRunSetupKey)
    }

    /// Stored beside the profile list (the shared/secure store), so the whole
    /// household sees one PIN rather than one per Apple TV system user.
    public func parentalPIN() -> ParentalPIN? {
        try? readParentalPIN()
    }

    package func householdPIN(in roster: [Profile]) throws -> ParentalPIN? {
        if let anchor = roster.first, anchor.effectiveParentalPINRevision != nil { return anchor.parentalPIN }
        return try readParentalPIN()
    }

    fileprivate func readParentalPIN() throws -> ParentalPIN? {
        lock.lock(); defer { lock.unlock() }
        let data: Data?
        if let secureStore {
            data = try secureStore.readString(for: parentalPINKey).map { Data($0.utf8) }
        } else {
            data = try defaultsDataLocked(parentalPINKey)
        }
        return try data.map { try JSONDecoder().decode(ParentalPIN.self, from: $0) }
    }

    public func setParentalPIN(_ value: ParentalPIN?) {
        lock.lock(); defer { lock.unlock() }
        guard let value else {
            removeShared(forKey: parentalPINKey)
            return
        }
        guard let data = try? JSONEncoder().encode(value) else { return }
        setSharedData(data, forKey: parentalPINKey)
    }

    public func resetForDebugging() {
        lock.lock(); defer { lock.unlock() }
        #if os(tvOS)
        removeShared(forKey: TVProfileInterfaceStore.storageKey)
        #endif
        for key in sharedMigrationMembershipKeys(for: loadProfilesLocked()).union([profilesKey, sourceMigrationKey]) {
            removeShared(forKey: key)
            defaults.removeObject(forKey: key)
        }
        defaults.removeObject(forKey: pendingSharedMembershipKeysKey)
        defaults.removeObject(forKey: activeProfileIDKey)
        defaults.removeObject(forKey: lastUsedKey)
        defaults.removeObject(forKey: rootNamespaceOwnerKey)
        writeSharedBool(nil, forKey: legacyAskOnStartupKey)
        writeSharedBool(nil, forKey: legacyProfilesEnabledKey)
        writeSharedBool(nil, forKey: firstRunSetupKey)
        removeShared(forKey: parentalPINKey)
        didMigrateShared = false
    }

    public func resetForSyncErasure() throws {
        lock.lock(); defer { lock.unlock() }
        #if os(tvOS)
        try secureStore?.removeValue(for: TVProfileInterfaceStore.storageKey)
        #endif
        let keys = sharedMigrationMembershipKeys(for: loadProfilesLocked())
            .union([profilesKey, sourceMigrationKey, legacyAskOnStartupKey, legacyProfilesEnabledKey, firstRunSetupKey, parentalPINKey])
        for key in keys.sorted() {
            if let secureStore { try secureStore.removeValue(for: key) }
            defaults.removeObject(forKey: key)
        }
        for key in [activeProfileIDKey, lastUsedKey, rootNamespaceOwnerKey, pendingSharedMembershipKeysKey] {
            defaults.removeObject(forKey: key)
        }
        didMigrateShared = false
    }

    private func removeShared(forKey key: String) {
        if let secureStore {
            try? secureStore.removeValue(for: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private func readSharedBool(forKey key: String) -> Bool? {
        guard let data = sharedData(forKey: key),
              let raw = String(data: data, encoding: .utf8) else { return nil }
        switch raw {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }

    private func writeSharedBool(_ value: Bool?, forKey key: String) {
        guard let value else {
            // Clearing: best-effort. Defaults path stores plain Data, secure
            // path stores a string — wipe whichever applies.
            if let secureStore {
                try? secureStore.removeValue(for: key)
            } else {
                defaults.removeObject(forKey: key)
            }
            return
        }
        let json = value ? "true" : "false"
        if let data = json.data(using: .utf8) {
            setSharedData(data, forKey: key)
        }
    }

    // MARK: Migration

    @discardableResult
    public func migrateLegacyIfNeeded(defaultName: String, defaultActiveAccountIDs: [String]) -> [Profile] {
        lock.lock(); defer { lock.unlock() }
        let existing: [Profile]
        if let secureStore {
            let legacyData = ensureSharedMigratedLocked()
            // An unavailable shared read is not an empty household. In particular,
            // do not retry during save and replace a newly recovered roster.
            guard didMigrateShared || legacyData != nil else { return [] }
            do {
                let data = try legacyData ?? secureStore.readString(for: profilesKey).map { Data($0.utf8) }
                existing = try data.map { try JSONDecoder().decode([Profile].self, from: $0) } ?? []
            } catch {
                #if canImport(OSLog)
                Self.logger.error("Profile bootstrap could not read the household; no replacement was saved")
                #endif
                return []
            }
        } else {
            do {
                existing = try defaultsDataLocked(profilesKey).map {
                    try JSONDecoder().decode([Profile].self, from: $0)
                } ?? []
            } catch { return [] }
        }
        guard existing.isEmpty else { return existing.sorted { $0.createdAt < $1.createdAt } }

        var profile = Profile(
            id: Self.defaultProfileID,
            name: defaultName,
            createdAt: Date(timeIntervalSince1970: 0), // sorts first, ahead of any later profile
            // A fresh household's first profile gets a fun random emoji rather
            // than a plain symbol (a signed-in account photo, when present, is
            // layered on later by `seedDefaultProfileIdentity` and wins).
            avatarEmoji: Profile.randomAvatarEmoji()
        )
        profile.avatarPhotoDeclined = false
        saveProfilesLocked([profile])
        // Intentionally does *not* persist `activeProfileIDKey`: creating the
        // default profile is not an explicit user pick. The active id is only
        // stored when a system user actually selects a profile, so a fresh
        // Apple TV user still gets the launch picker (no "remembered" selection).
        if !defaultActiveAccountIDs.isEmpty {
            if let data = try? JSONEncoder().encode(defaultActiveAccountIDs) {
                setSharedData(data, forKey: accountsKey(profile.id))
            }
        }
        return [profile]
    }

    // MARK: Locked helpers

    private func accountsKey(_ profileID: String) -> String { perProfileActiveAccountsPrefix + profileID }

    private func loadProfilesLocked() -> [Profile] {
        guard let data = sharedData(forKey: profilesKey),
              let profiles = try? JSONDecoder().decode([Profile].self, from: data) else {
            return []
        }
        return profiles.sorted { $0.createdAt < $1.createdAt }
    }

    private func saveProfilesLocked(_ profiles: [Profile]) {
        let ordered = profiles.sorted { $0.createdAt < $1.createdAt }
        if let data = try? JSONEncoder().encode(ordered) {
            setSharedData(data, forKey: profilesKey)
        }
    }

    // MARK: Shared-store routing

    /// Reads a shared blob from the `SecureStoring` (production) or `UserDefaults`
    /// (tests/previews, when no secure store is injected).
    private func sharedData(forKey key: String) -> Data? {
        if let secureStore {
            if isMigratedProfileKey(key), ensureSharedMigratedLocked() != nil {
                return defaults.data(forKey: key)
            }
            return secureStore.string(for: key)?.data(using: .utf8)
        }
        return defaults.data(forKey: key)
    }

    private func setSharedData(_ data: Data, forKey key: String) {
        if let secureStore {
            if isMigratedProfileKey(key) {
                if ensureSharedMigratedLocked() != nil {
                    // Until the roster commits, the retained legacy copy remains authoritative.
                    defaults.set(data, forKey: key)
                    return
                }
                guard didMigrateShared else { return }
            }
            if let json = String(data: data, encoding: .utf8) {
                try? secureStore.setString(json, for: key)
            }
        } else {
            defaults.set(data, forKey: key)
        }
    }

    private func removeSharedData(forKey key: String) {
        if secureStore != nil, isMigratedProfileKey(key) {
            if ensureSharedMigratedLocked() != nil {
                defaults.removeObject(forKey: key)
                return
            }
            guard didMigrateShared else { return }
        }
        if let secureStore { try? secureStore.removeValue(for: key) }
        else { defaults.removeObject(forKey: key) }
    }

    /// One-time copy of an existing install's profile set from per-user
    /// `UserDefaults` into the shared `SecureStoring`, so every Apple TV system
    /// user sees the same household profiles once the `user-management`
    /// entitlement starts partitioning `UserDefaults`. The active *selection*
    /// stays per-user and is intentionally not migrated. Caller holds `lock`.
    private func isMigratedProfileKey(_ key: String) -> Bool {
        key == profilesKey || key.hasPrefix(perProfileActiveAccountsPrefix)
    }

    private func sharedMigrationMembershipKeys(for profiles: [Profile]) -> Set<String> {
        Set(profiles.map { accountsKey($0.id) })
            .union(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(perProfileActiveAccountsPrefix) })
            .union((defaults.stringArray(forKey: pendingSharedMembershipKeysKey) ?? [])
                .filter { $0.hasPrefix(perProfileActiveAccountsPrefix) })
    }

    /// Returns the authoritative legacy roster if shared writes are unavailable.
    /// A failed shared read is not proof of absence and must never start migration.
    private func ensureSharedMigratedLocked() -> Data? {
        guard !didMigrateShared, let secureStore else { return nil }
        var legacyData: Data?
        do {
            if try secureStore.readString(for: profilesKey) != nil {
                didMigrateShared = true
                return nil
            }
            guard let data = try defaultsDataLocked(profilesKey) else {
                didMigrateShared = true
                return nil
            }
            let profiles = try JSONDecoder().decode([Profile].self, from: data)
            legacyData = data
            let membershipKeys = sharedMigrationMembershipKeys(for: profiles)
            // Includes memberships delivered before their profile and pending clears
            // of partial writes. Keep the key journal until the roster commits.
            defaults.set(membershipKeys.sorted(), forKey: pendingSharedMembershipKeysKey)
            for key in membershipKeys.sorted() {
                if let accData = try defaultsDataLocked(key) {
                    _ = try JSONDecoder().decode([String].self, from: accData)
                    try secureStore.setString(String(decoding: accData, as: UTF8.self), for: key)
                } else {
                    // A retry must also clear a partially copied selection removed locally.
                    try secureStore.removeValue(for: key)
                }
            }
            // Commit the roster last: its presence means all memberships were copied.
            try secureStore.setString(String(decoding: data, as: UTF8.self), for: profilesKey)
            didMigrateShared = true
            for key in membershipKeys { defaults.removeObject(forKey: key) }
            defaults.removeObject(forKey: profilesKey)
            defaults.removeObject(forKey: pendingSharedMembershipKeysKey)
            return nil
        } catch {
            #if canImport(OSLog)
            Self.logger.error("Shared profile migration failed; retained local data for retry")
            #endif
            return legacyData
        }
    }
}

/// Observable wrapper the app's composition root holds. It exposes the profile
/// list + the active profile and the household mutations (add/rename/remove/
/// select), persisting every change through a `ProfilePersisting`.
///
/// It does **not** own settings or accounts — `AppState` reacts to
/// `activeProfile` changes to rebuild the per-profile settings models and
/// recompute the active account subset.
@MainActor
@Observable
public final class ProfilesModel {
    #if os(tvOS)
    @ObservationIgnored private var interfaceStore: TVProfileInterfaceStore?
    #endif
    public private(set) var profiles: [Profile] {
        didSet {
            #if os(tvOS)
            interfaceStore?.updateProfiles(profiles, root: rootNamespaceOwnerID)
            #endif
        }
    }
    /// A last-known profile held during split cloud delivery must not recreate
    /// its deleted cloud record while the remaining roster is still arriving.
    public var profilesForSync: [Profile] { profiles.filter { $0.pendingSyncedDeletion != true } }
    public var pendingSyncedDeletionProfileIDs: Set<String> {
        Set(profiles.filter { $0.pendingSyncedDeletion == true }.map(\.id))
    }
    private var accountSelections: [String: [String]] = [:]
    /// A failed write is not recovered by reading the *old* grant successfully.
    private var unconfirmedEdits: [String: [String]] = [:]
    private var unconfirmedClears: Set<String> = []
    private var sourceMigration: ProfileSourceMigration?
    public var sourceMembershipsPrepared: Bool { sourceMigration?.pending.isEmpty == true }
    public private(set) var unconfirmedAccountSelectionProfileIDs: Set<String> = []

    public enum AccountSelectionError: Error, Equatable, LocalizedError {
        case unavailable

        public var errorDescription: String? {
            String(localized: "Profile server selections couldn't be read. Try again before transferring setup.") // l10n:content - LocalizedError requires resolved text; recomputed on each access.
        }
    }

    #if canImport(OSLog)
    private static let logger = Logger(subsystem: "com.plozz.app", category: "profiles")
    #endif

    /// Which profile owns the un-namespaced settings keys, or `nil` when that
    /// profile has been deleted and nobody does.
    /// See ``ProfilePersisting/rootNamespaceOwnerID()``.
    @ObservationIgnored
    public private(set) var rootNamespaceOwnerID: String?
    public private(set) var activeProfileID: String {
        didSet {
            if activeProfileID != oldValue {
                unlockedProfileLocks.removeAll()
                selectionGeneration += 1
            }
        }
    }
    @ObservationIgnored public private(set) var selectionGeneration = 0
    private var unlockedProfileLocks: [String: ProfileLock] = [:]

    public func isProfileUnlocked(_ id: String) -> Bool {
        guard let lock = profiles.first(where: { $0.id == id })?.lock else { return false }
        return unlockedProfileLocks[id] == lock
    }

    /// Keeps proof only until the active profile changes, including sync/deletion fallbacks.
    public func noteProfileUnlocked(_ id: String) {
        unlockedProfileLocks[id] = profiles.first(where: { $0.id == id })?.lock
    }

    public func forgetProfileUnlock(_ id: String) {
        unlockedProfileLocks[id] = nil
    }
    /// Whether the current Apple TV system user already has a *stored* profile
    /// pick (vs. the in-memory default). Drives the launch picker: with system
    /// multi-user support, a user with no remembered pick still sees the picker
    /// even though `activeProfile` resolves to a sensible default.
    public private(set) var hasRememberedSelection: Bool
    /// The household's Parental PIN, or `nil` when none is set.
    ///
    /// Its presence is the single switch between the two things a Kids Profile
    /// can be: without it, Kids is *curation* (a simpler page, household
    /// settings hidden) and nothing is gated; with it, Kids is *enforcement*.
    /// Deriving both behaviours from one optional is what stops a setting ever
    /// being locked behind a key nobody holds.
    ///
    /// Read from the household's FIRST profile, which is where it's stored so it
    /// syncs — see ``Profile/parentalPIN``. Falls back to the device-local store
    /// for a PIN written before it synced, so upgrading doesn't silently unlock
    /// a household.
    public var parentalPIN: ParentalPIN? {
        profiles.first?.parentalPIN ?? legacyLocalParentalPIN
    }

    /// A Parental PIN written by a build that kept it device-local. Migrated onto
    /// the first profile the next time one is set, and read until then.
    @ObservationIgnored private var legacyLocalParentalPIN: ParentalPIN?

    private let store: ProfilePersisting

    /// - Parameters:
    ///   - defaultName: name for the default profile created on first run.
    ///   - defaultActiveAccountIDs: the household's existing active account set,
    ///     inherited by the default profile.
    public convenience init(
        store: ProfilePersisting = ProfileStore(),
        defaultName: String = "Me",
        defaultActiveAccountIDs: [String] = []
    ) {
        let migrated = store.migrateLegacyIfNeeded(
            defaultName: defaultName,
            defaultActiveAccountIDs: defaultActiveAccountIDs
        )
        self.init(store: store, migrated: migrated, legacyPIN: store.parentalPIN())
    }

    public convenience init(preparingForLaunch store: ProfileStore) throws {
        let roster = store.migrateLegacyIfNeeded(defaultName: "Me", defaultActiveAccountIDs: [])
        guard let anchor = roster.first else { throw AccountSelectionError.unavailable }
        // A revision (including an explicit removal) supersedes the legacy PIN.
        // Without one, a failed legacy read cannot be treated as an absent PIN.
        let pin = anchor.effectiveParentalPINRevision == nil ? try store.readParentalPIN() : store.parentalPIN()
        self.init(store: store, migrated: roster, legacyPIN: pin)
        #if os(tvOS)
        interfaceStore = try store.prepareInterface(for: roster, root: rootNamespaceOwnerID)
        #endif
    }

    private init(store: ProfilePersisting, migrated: [Profile], legacyPIN: ParentalPIN?) {
        self.store = store
        self.profiles = migrated
        let remembered = store.activeProfileID(in: migrated)
        self.hasRememberedSelection = remembered != nil
        self.activeProfileID = remembered ?? migrated.first?.id ?? ProfileStore.defaultProfileID
        // Capture who owns the un-namespaced keys, ONCE, and keep it.
        //
        // Seeded with the answer the old derived rule would have given — the
        // sentinel default if the household has it, else whichever profile sorts
        // first — so every existing profile keeps reading exactly the settings it
        // was already reading. No keys move; only the question "who owns them"
        // stops being recomputed from list position.
        if let stored = store.rootNamespaceOwnerID(),
           migrated.contains(where: { $0.id == stored && $0.pendingSyncedDeletion != true }) {
            self.rootNamespaceOwnerID = stored
        } else if store.rootNamespaceOwnerID() == nil {
            let inherited = migrated.first(where: { $0.id == ProfileStore.defaultProfileID })
                ?? migrated.first
            self.rootNamespaceOwnerID = inherited?.id
            if let id = inherited?.id { store.setRootNamespaceOwnerID(id) }
        } else {
            // A stored owner that is no longer in the household: it was deleted.
            // Nobody inherits it — the bare keys stay abandoned rather than
            // becoming some other profile's settings.
            self.rootNamespaceOwnerID = nil
        }
        self.legacyLocalParentalPIN = legacyPIN
        refreshAccountSelections()
        // Intentionally does *not* persist a defaulted selection: leaving it
        // unstored is what lets a fresh Apple TV system user get the picker.
        migrateLocalParentalPINIfNeeded()
    }

    /// Moves a Parental PIN written by a build that kept it device-local onto the
    /// synced anchor, so it starts reaching the household's other devices.
    ///
    /// Without this the PIN would sit in local storage forever and only sync if
    /// someone happened to set it again — the household would look protected on
    /// one device and be wide open on the rest, which is the worst of both.
    private func migrateLocalParentalPINIfNeeded() {
        guard let local = legacyLocalParentalPIN, var anchor = profiles.first else { return }

        // A revision means the household has already DECIDED about the PIN —
        // set it, changed it, or deliberately removed it. `parentalPIN == nil`
        // alone can't tell "never had one" from "removed", so migrating on that
        // would resurrect a PIN the user had just deleted (and, because the
        // migration advances the revision, it would beat the deletion on every
        // other device too).
        guard anchor.parentalPIN == nil, anchor.effectiveParentalPINRevision == nil else {
            // The decision has been made elsewhere; this copy is now noise.
            legacyLocalParentalPIN = nil
            store.setParentalPIN(nil)
            return
        }

        anchor.replaceParentalPIN(with: local)
        update(anchor)

        // Only drop the local copy once the PIN is DURABLE. Checking the
        // in-memory `profiles` proves nothing — it's the value we just assigned —
        // and `saveProfiles` swallows a Keychain failure, so a failed write would
        // otherwise leave the household with no PIN anywhere.
        guard store.loadProfiles().first?.parentalPIN != nil else { return }
        legacyLocalParentalPIN = nil
        store.setParentalPIN(nil)
    }

    /// The currently-selected profile (falls back to the first profile).
    public var activeProfile: Profile {
        profiles.first { $0.id == activeProfileID } ?? profiles.first
            ?? Profile(id: ProfileStore.defaultProfileID, name: "Me")
    }

    // MARK: Parental controls

    /// Sets or clears the household's Parental PIN.
    ///
    /// Written to the first profile so it syncs to every device — a parental
    /// control that applied on one device only wouldn't control anything.
    /// Advances a field-level revision so an unrelated edit arriving from a
    /// stale device can't erase it.
    ///
    /// Clearing it doesn't touch any Kids Profile: those stay on, they simply
    /// stop being enforced. That's deliberate — "I don't need the PIN any more"
    /// shouldn't silently hand a child the household settings back.
    /// - Returns: `false` when there was no profile to anchor the PIN to, so a
    ///   caller can't report success while leaving the household unprotected.
    @discardableResult
    public func setParentalPIN(_ pin: ParentalPIN?) -> Bool {
        guard var anchor = profiles.first else { return false }
        anchor.replaceParentalPIN(with: pin)
        update(anchor)
        // The device-local copy is now redundant; clear it so the synced value is
        // the only source and a stale local one can't resurrect a removed PIN.
        legacyLocalParentalPIN = nil
        store.setParentalPIN(nil)
        return true
    }

    /// Whether `pin` is the household's Parental PIN. `false` when none is set,
    /// so a caller can never be tricked into treating "no PIN" as "any PIN".
    public func matchesParentalPIN(_ pin: String) -> Bool {
        guard let parentalPIN else { return false }
        return parentalPIN.matches(pin: pin)
    }

    /// Whether a Kids Profile's restrictions are actually being enforced.
    ///
    /// The single rule the whole feature turns on: a Kids Profile restricts
    /// nothing until the household has a Parental PIN. Without one there is no
    /// key, so gating a setting would strand it — and the child could switch to
    /// an unlocked grown-up profile anyway, which makes the gate theatre.
    public var enforcesKidsRestrictions: Bool { parentalPIN != nil }

    /// Whether profile MANAGEMENT — creating, editing or deleting profiles — is
    /// currently withheld.
    ///
    /// True only from inside an enforced Kids Profile. Creating a profile
    /// *switches into it*, so an ungated "Add Profile" was a complete bypass:
    /// a child could make an ordinary profile and land in it unrestricted,
    /// never touching the switch gate. Editing is withheld for the same reason —
    /// the editor reaches the Kids flag, the profile lock and Delete.
    ///
    /// A grown-up manages profiles from their own profile; getting there already
    /// costs the Parental PIN, so nothing is unreachable — it just can't be
    /// reached from inside the child's profile.
    public var managementRequiresParentalPIN: Bool {
        activeProfile.isKids && enforcesKidsRestrictions
    }

    /// Whether `profile` may change who it watches as, which libraries it sees,
    /// its own Kids flag, and its own Profile Lock.
    ///
    /// The one predicate every surface asks, so a new screen can't accidentally
    /// expose an escalation route the others close.
    public func canEditRestrictedSettings(of profile: Profile) -> Bool {
        Self.canEditRestrictedSettings(of: profile, parentalPIN: parentalPIN)
    }

    package static func canEditRestrictedSettings(of profile: Profile, parentalPIN: ParentalPIN?) -> Bool {
        !(profile.isKids && parentalPIN != nil)
    }

    /// Whether switching from `from` to `to` has to be authorised first.
    ///
    /// Only leaving a Kids Profile asks. Switching between grown-up profiles
    /// stays free, so the PIN costs the adults nothing in normal use while still
    /// closing the one route that matters: the child walking out of their own
    /// profile into an unrestricted one.
    public func requiresParentalPIN(switchingFrom from: Profile, to: Profile) -> Bool {
        Self.requiresParentalPIN(switchingFrom: from, to: to, parentalPIN: parentalPIN)
    }

    package static func requiresParentalPIN(switchingFrom from: Profile, to: Profile, parentalPIN: ParentalPIN?) -> Bool {
        parentalPIN != nil && from.isKids && !to.isKids
    }

    /// Whether `profile` is the default/primary one (drives `nil`-namespaced
    /// settings so the original keys are reused).
    /// Whether this profile owns the un-namespaced settings keys.
    ///
    /// A stored answer, not a derived one. It used to be "the sentinel default,
    /// or else whoever sorts first", which made the owner move when the list
    /// did: deleting the first profile would have handed its settings to the
    /// next one. See ``ProfilePersisting/rootNamespaceOwnerID()``.
    public func isDefault(_ profile: Profile) -> Bool {
        profile.id == rootNamespaceOwnerID
    }

    /// The settings namespace for the active profile.
    public var activeNamespace: String? {
        activeProfile.settingsNamespace(isDefault: isDefault(activeProfile))
    }

    /// Switches the active profile (no-op for an unknown id).
    public func select(_ id: String) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        activeProfileID = id
        hasRememberedSelection = true
        store.setActiveProfileID(id)
        store.markProfileUsed(id, at: Date())
    }

    /// Profiles ordered for pickers/settings: the restored active profile is
    /// always first, then everyone else by most-recent use, then never-used
    /// profiles in creation order.
    ///
    /// Recency beats creation order because the picker's job is to make the
    /// likely choice the nearest one — on a shared Apple TV that's whoever used
    /// it last, and tvOS opens focus on the leading tile.
    public var profilesByRecency: [Profile] {
        let used = store.lastUsedDates()
        return profiles.enumerated().sorted { lhs, rhs in
            if lhs.element.id == activeProfileID { return true }
            if rhs.element.id == activeProfileID { return false }
            switch (used[lhs.element.id], used[rhs.element.id]) {
            case let (l?, r?): return l > r
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    /// Adds a profile and returns it. New profiles are *not* auto-selected.
    @discardableResult
    public func add(
        name: String,
        avatarSymbol: String = Profile.defaultAvatarSymbols[0],
        colorIndex: Int = 0,
        linkedAccountID: String? = nil,
        activeAccountIDs: [String] = [],
        plexHomeUserID: String? = nil,
        plexHomeUserName: String? = nil,
        plexHomeUserAccountID: String? = nil,
        plexHomeUserRequiresPIN: Bool? = nil,
        plexHomeUserAvatarURL: String? = nil,
        plexHomeUserBindings: [String: PlexHomeUserBinding]? = nil,
        avatarImageURL: String? = nil,
        avatarPhotoSource: ProfilePhotoSource? = nil,
        avatarEmoji: String? = nil,
        avatarEmojiColorIndex: Int? = nil,
        avatarPhotoDeclined: Bool? = nil,
        /// Set at CREATION, not by a follow-up `update`, so the profile is never
        /// durably present without it. A second write can fail (or the app can be
        /// killed between the two), and a persisted profile with no gate inherits
        /// every server and imports the household's watchlist on next launch —
        /// the exact leak the gate exists to stop. See `Profile.isAwaitingSetup`.
        isAwaitingSetup: Bool? = nil,
        isKidsProfile: Bool? = nil,
        plexHomeImportIdentity: PlexHomeImportIdentity? = nil
    ) -> Profile {
        var profile = Profile(
            name: name,
            avatarSymbol: avatarSymbol,
            colorIndex: colorIndex,
            linkedAccountID: linkedAccountID,
            plexHomeUserID: plexHomeUserID,
            plexHomeUserName: plexHomeUserName,
            plexHomeUserAccountID: plexHomeUserAccountID,
            plexHomeUserRequiresPIN: plexHomeUserRequiresPIN,
            plexHomeUserAvatarURL: plexHomeUserAvatarURL,
            plexHomeUserBindings: plexHomeUserBindings,
            avatarImageURL: avatarImageURL,
            avatarPhotoSource: avatarPhotoSource,
            avatarEmoji: avatarEmoji,
            avatarEmojiColorIndex: avatarEmojiColorIndex,
            plexHomeImportIdentity: plexHomeImportIdentity
        )
        profile.avatarPhotoDeclined = avatarPhotoDeclined
        profile.isAwaitingSetup = isAwaitingSetup
        profile.excludesLegacySourceInheritance = true
        // Through the revisioned setter, so a profile is never born with a Kids
        // flag that a stale peer could clear.
        profile.replaceKidsProfile(with: isKidsProfile)
        // Store even an empty selection before publishing the profile. A new
        // locally created profile must never be mistaken for an inherited one.
        setActiveAccountIDs(activeAccountIDs, for: profile.id)
        guard !unconfirmedAccountSelectionProfileIDs.contains(profile.id) else { return profile }
        let previousRoster = profiles
        profiles.append(profile)
        profiles.sort { $0.createdAt < $1.createdAt }
        store.saveProfiles(profiles)
        guard (try? store.readProfiles()) == profiles else {
            profiles = previousRoster
            unconfirmedAccountSelectionProfileIDs.insert(profile.id)
            return profile
        }
        if profiles.contains(where: { $0.pendingSyncedDeletion == true }) {
            applySyncedProfileDTOs([:], deletions: [])
        }
        return profiles.first(where: { $0.id == profile.id }) ?? profile
    }

    /// Merge in profiles received from another device (by pairing/sync), preserving
    /// each profile's id so per-profile account scoping stays consistent. Existing
    /// ids are kept as-is; only genuinely new profiles are added.
    public func importProfiles(_ incoming: [Profile]) {
        guard !incoming.isEmpty else { return }
        // Incoming profiles win by id: this both ADDS new profiles and UPDATES
        // existing ones so a transferred profile's avatar/emoji/color actually
        // replaces the receiver's pristine default instead of being dropped as a
        // duplicate id.
        //
        // Clobber guard: the ONE id that legitimately collides across devices is
        // the shared default profile (`defaultProfileID`); every other id is a
        // UUID that only matches when it's genuinely the same profile. On a FRESH
        // receiver (first-run not yet complete) overwriting the default is exactly
        // what we want — it inherits the source's cosmetics. But once the receiver
        // has completed setup, its default is a real, user-owned profile (its own
        // name/photo, Plex Home mapping, downloads namespace); silently replacing
        // it with a synced default would lose that. So on an already-configured
        // receiver we keep the local default and skip the incoming one.
        let receiverConfigured = firstRunProfileSetupComplete
        var byID: [String: Profile] = [:]
        var order: [String] = []
        for p in profiles {
            if byID[p.id] == nil { order.append(p.id) }
            byID[p.id] = p
        }
        for p in incoming {
            if p.id == ProfileStore.defaultProfileID, receiverConfigured, let local = byID[p.id] {
                // Keep the receiver's own default, but NOT at the cost of the
                // household Parental PIN: that rides this record and nothing else
                // carries it, so skipping wholesale handed the receiver every Kids
                // Profile with nothing enforcing them — silently, badge and all.
                // Merged under the same revision rule the sync path uses.
                // Resolved by the one shared rule rather than a second copy of
                // it: everything else stays local, and only the PIN is offered.
                var merged = local
                merged.parentalPIN = p.parentalPIN
                // The EFFECTIVE revision, so a sender whose PIN predates
                // revisions still competes on its synthesized baseline instead of
                // arriving revisionless and always losing to the receiver.
                merged.parentalPINRevision = p.effectiveParentalPINRevision
                merged.resolveSecurityFields(against: local)
                byID[p.id] = merged
                continue // otherwise don't clobber a configured receiver's own default
            }
            if byID[p.id] == nil { order.append(p.id) }
            // Incoming wins — except for the three fields that decide what a
            // child can do, which are resolved by revision so a stale sender
            // can't clear a Profile Lock, a Kids flag, or the Parental PIN.
            var incoming = p
            incoming.excludesLegacySourceInheritance = byID[p.id]?.excludesLegacySourceInheritance
            if byID[p.id] == nil { incoming.excludesLegacySourceInheritance = true }
            if let local = byID[p.id] { incoming.resolveSecurityFields(against: local) }
            byID[p.id] = incoming
        }
        profiles = order.compactMap { byID[$0] }
        profiles.sort { $0.createdAt < $1.createdAt }
        store.saveProfiles(profiles)
        refreshAccountSelections()
    }

    /// Apply profiles arriving from ongoing CloudKit sync. Unlike `importProfiles`
    /// (pairing), this UPDATES every existing profile by id — INCLUDING the shared
    /// default profile — so an edit to the default's name/avatar/color on one device
    /// converges on the others. New ids are added. Nothing is removed here (profile
    /// deletions propagate separately). The record-level last-writer-wins in the
    /// sync mirror already decided the winner, so applying the incoming value is
    /// safe: a stale remote never reaches this method (its snapshot is unchanged).
    public func mergeSyncedProfiles(_ incoming: [Profile]) {
        guard !incoming.isEmpty else { return }
        var byID: [String: Profile] = [:]
        var order: [String] = []
        for p in profiles {
            if byID[p.id] == nil { order.append(p.id) }
            byID[p.id] = p
        }
        var changed = false
        for var p in incoming {
            p.excludesLegacySourceInheritance = byID[p.id]?.excludesLegacySourceInheritance
            if byID[p.id] == nil { p.excludesLegacySourceInheritance = true }
            if byID[p.id] != p { changed = true }   // add or update (default included)
            if byID[p.id] == nil { order.append(p.id) }
            byID[p.id] = p
        }
        guard changed else { return }
        profiles = order.compactMap { byID[$0] }
        profiles.sort { $0.createdAt < $1.createdAt }
        store.saveProfiles(profiles)
        refreshAccountSelections()
    }

    /// V3 exact apply: merge incoming cosmetic profile DTOs (upserts) and apply
    /// deletions, in one pass. Merging preserves every DEVICE-LOCAL field (Plex Home /
    /// Seerr / bindings) — only name/avatar/color/createdAt travel — so a re-capture
    /// reproduces the exact same canonical bytes (the round-trip invariant). The
    /// original/default profile follows the same deletion rules as every other
    /// profile. A last-known deletion waits for the rest of a split cloud roster.
    public func applySyncedProfileDTOs(_ upserts: [String: ProfileSyncDTO], deletions: Set<String>,
                                       photoSources: ProfilePhotoSourceSyncMap = .identity) {
        // Captured before the apply, so the fall-through below can tell whether
        // the profile leaving was a restricted one.
        let outgoingActive = activeProfile
        let deletions = deletions.union(profiles.filter { $0.pendingSyncedDeletion == true }.map(\.id))
        var byID: [String: Profile] = [:]
        var order: [String] = []
        for p in profiles {
            if byID[p.id] == nil { order.append(p.id) }
            byID[p.id] = p
        }
        var changed = false
        for (id, dto) in upserts {
            guard !deletions.contains(id) else { continue }
            if let existing = byID[id] {
                let merged = dto.merged(into: existing, photoSources: photoSources)
                if merged != existing { byID[id] = merged; changed = true }
            } else {
                var profile = dto.makeProfile(photoSources: photoSources)
                profile.excludesLegacySourceInheritance = true
                byID[id] = profile; order.append(id); changed = true
            }
        }
        for id in deletions {
            if byID[id] != nil { byID[id] = nil; changed = true }
        }
        guard changed else { return }
        var next = order.compactMap { byID[$0] }
        next.sort { $0.createdAt < $1.createdAt }
        if next.isEmpty {
            next = profiles.map {
                var profile = $0
                profile.pendingSyncedDeletion = true
                return profile
            }
            LiveTVSourceDiagnostics.shared.record(
                .profileDeletionDeferred, counts: [.profiles: next.count]
            )
        } else {
            preserveHouseholdPIN(in: &next)
        }
        profiles = next
        if let owner = rootNamespaceOwnerID, deletions.contains(owner) {
            rootNamespaceOwnerID = nil
        }
        store.saveProfiles(profiles)
        for id in deletions {
            LiveTVSourceDiagnostics.shared.record(
                .profileRemoved, identities: [.profile: id], flags: [.capture: false]
            )
        }
        refreshAccountSelections()
        if !profiles.contains(where: { $0.id == activeProfileID }) {
            activeProfileID = fallbackProfile(leaving: outgoingActive)?.id
                ?? ProfileStore.defaultProfileID
            store.setActiveProfileID(activeProfileID)
        }
    }

    /// Updates an existing profile's editable fields in place.
    public func update(_ profile: Profile) {
        guard let idx = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[idx] = profile
        store.saveProfiles(profiles)
    }

    public func setSourceName(_ name: String, accountID: String, for profileID: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard activeProfileID == profileID, !name.isEmpty, name.utf8.count <= 512,
              let index = profiles.firstIndex(where: { $0.id == profileID }),
              try confirmedSourceMembership(for: profileID).contains(accountID),
              try store.readProfiles() == profiles else { throw AccountSelectionError.unavailable }
        var updated = profiles
        var names = updated[index].sourceNames ?? [:]
        names[accountID] = name
        updated[index].sourceNames = names
        store.saveProfiles(updated)
        guard try store.readProfiles() == updated else { throw AccountSelectionError.unavailable }
        profiles = updated
    }

    /// `relinks` claims a source this device can't resolve (written by another
    /// device's account) when it names the same server user as `source`.
    public func applyServerPhoto(_ url: URL?, source: ProfilePhotoSource, publicURL: URL? = nil,
                                 relinks: (ProfilePhotoSource) -> Bool = { _ in false },
                                 restores: (Profile) -> Bool = { _ in false },
                                 legacySource: (String?) -> ProfilePhotoSource?) throws {
        var updated = profiles
        for index in updated.indices where updated[index].pendingSyncedDeletion != true {
            let current = updated[index]
            // A profile whose photo was lost (not removed) still knows its server
            // user, so that user's current photo is restored.
            let matches = current.avatarPhotoSource.map { $0 == source || relinks($0) }
                ?? (legacySource(current.avatarImageURL) == source
                    || (url != nil && current.awaitsServerPhoto && restores(current)))
            if matches {
                updated[index].setAvatarPhoto(url?.absoluteString, source: source,
                                              publicURL: url == nil ? nil : publicURL?.absoluteString)
            }
        }
        guard updated != profiles else { return }
        guard try store.readProfiles() == profiles else { throw AccountSelectionError.unavailable }
        store.saveProfiles(updated)
        guard try store.readProfiles() == updated else { throw AccountSelectionError.unavailable }
        profiles = updated
    }

    // MARK: First-run setup

    /// Whether the one-time first-run profile setup has completed.
    ///
    /// True when the local flag is set OR the household already has more than the
    /// default profile and at least one profile has completed setup. Plex Home
    /// import marks every profile as pending until the viewer finishes first-run.
    /// A configured household still skips this on a new device even when its
    /// other imported profiles have not finished their own setup.
    public var firstRunProfileSetupComplete: Bool {
        store.firstRunProfileSetupComplete()
            || (profiles.count > 1 && profiles.contains { !$0.needsSetup })
    }

    /// Marks the one-time first-run profile setup as done so it never runs
    /// again — even if the user later signs out of every server and re-adds one.
    public func markFirstRunProfileSetupComplete() {
        if var profile = profiles.first(where: { $0.id == activeProfileID }), profile.needsSetup {
            profile.needsSetup = false
            update(profile)
        }
        store.setFirstRunProfileSetupComplete(true)
    }

    /// Seeds the default profile's identity (name + optional real photo) from
    /// the first signed-in account, so a brand-new install's profile looks like
    /// whoever just signed in. Only the default profile is touched, and empty
    /// values are ignored. Returns the updated profile (`nil` if none exists).
    @discardableResult
    public func seedDefaultProfileIdentity(name: String, avatarImageURL: String?,
                                           photoSource: ProfilePhotoSource? = nil) -> Profile? {
        guard var profile = profiles.first else { return nil }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { profile.name = trimmedName }
        let photoURL = avatarImageURL.flatMap {
            $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0
        }
        if profile.awaitsServerPhoto || (photoSource != nil && profile.avatarPhotoSource == photoSource && profile.avatarImageURL == nil) {
            profile.setAvatarPhoto(photoURL, source: photoSource)
        }
        update(profile)
        return profile
    }

    /// Debug-only: collapses back to a single pristine default profile ("Me")
    /// and clears the first-run flag + household preferences, so the next
    /// add-server reproduces a genuine first run and the launch picker won't
    /// interfere.
    public func resetToPristineDefaultForDebugging() {
        store.resetForDebugging()
        reloadPristineDefault()
    }

    public func resetToPristineDefaultAfterSyncErasure() throws {
        try store.resetForSyncErasure()
        reloadPristineDefault()
    }

    private func reloadPristineDefault() {
        #if os(tvOS)
        interfaceStore?.reset()
        #endif
        sourceMigration = nil
        unconfirmedEdits = [:]
        unconfirmedClears = []
        let migrated = store.migrateLegacyIfNeeded(defaultName: "Me", defaultActiveAccountIDs: [])
        profiles = migrated
        refreshAccountSelections()
        let remembered = store.activeProfileID(in: migrated)
        hasRememberedSelection = remembered != nil
        activeProfileID = remembered ?? migrated.first?.id ?? ProfileStore.defaultProfileID
    }


    /// The profile to fall back to when `outgoing` stops existing.
    ///
    /// Prefers another Kids Profile when the one leaving was a Kids Profile and
    /// the household enforces restrictions. The fall-through is written to disk
    /// immediately, while the shells' in-memory parental hold is not — so a child
    /// who force-quits after a synced deletion would relaunch straight into an
    /// unrestricted profile. Keeping the DURABLE choice restricted closes that
    /// without a second, persisted piece of state to keep in step.
    private func fallbackProfile(leaving outgoing: Profile?) -> Profile? {
        if let outgoing, outgoing.isKids, enforcesKidsRestrictions,
           let sibling = profiles.first(where: { $0.isKids }) {
            return sibling
        }
        return profiles.first
    }

    /// Removes a profile while keeping at least one. Removing the
    /// active profile falls selection back to the first remaining profile.
    public func remove(_ id: String) {
        // The only thing that must never happen is a household with no profiles.
        // This used to also refuse the sentinel default and whatever profile
        // sorted first, because the un-namespaced settings keys followed list
        // position — deleting the first profile handed its stored settings to
        // the next one. Ownership is recorded now, so that cannot happen, and an
        // ordinary profile is no longer undeletable for being first in a list.
        guard profiles.count > 1, profiles.contains(where: { $0.id == id }) else { return }
        let outgoing = profiles.first { $0.id == id }
        var next = profiles.filter { $0.id != id }
        preserveHouseholdPIN(in: &next)
        profiles = next
        accountSelections[id] = nil
        unconfirmedEdits[id] = nil
        unconfirmedClears.remove(id)
        unconfirmedAccountSelectionProfileIDs.remove(id)
        store.saveProfiles(profiles)
        // Keep the persisted former owner's ID as an abandonment marker. Clearing
        // it would rerun ownership migration on restart and hand its keys to a survivor.
        if rootNamespaceOwnerID == id {
            rootNamespaceOwnerID = nil
        }
        LiveTVSourceDiagnostics.shared.record(
            .profileRemoved, identities: [.profile: id], flags: [.capture: true]
        )
        if activeProfileID == id {
            activeProfileID = fallbackProfile(leaving: outgoing)?.id ?? ProfileStore.defaultProfileID
            store.setActiveProfileID(activeProfileID)
        }
    }

    private func preserveHouseholdPIN(in survivors: inout [Profile]) {
        guard let anchor = profiles.first, !survivors.isEmpty,
              !survivors.contains(where: { $0.id == anchor.id }),
              let revision = anchor.effectiveParentalPINRevision else { return }
        if let survivorRevision = survivors[0].effectiveParentalPINRevision, survivorRevision >= revision { return }
        survivors[0].parentalPIN = anchor.parentalPIN
        survivors[0].parentalPINRevision = revision
    }

    // MARK: Per-profile active accounts

    /// Device Setup transfers explicit choices only. Omission preserves the
    /// receiver's selection; an explicit empty list revokes every source.
    package func applySetupMemberships(from snapshot: SyncConfigSnapshot, receiverWasConfigured: Bool,
                                       restrictToAccountID: String? = nil) {
        guard restrictToAccountID == nil else { return }
        let accounts = Set(snapshot.accounts.map(\.id))
        let local = Set(profilesForSync.map(\.id))
        for profile in snapshot.profiles {
            guard local.contains(profile.id),
                  !receiverWasConfigured || profile.id != ProfileStore.defaultProfileID,
                  let ids = snapshot.profileMemberships[profile.id] else { continue }
            setActiveAccountIDs(ids.filter(accounts.contains), for: profile.id)
        }
    }

    /// Absence no longer authorizes a live household fallback. Legacy sets are
    /// frozen once by the account hub before it admits any source mutation.
    public func activeAccountIDs(for profileID: String, fallback: [String]) -> [String] {
        storedActiveAccountIDs(for: profileID) ?? []
    }

    /// The profile's *explicit* stored selection, or `nil` when it never chose
    /// one. Unlike ``activeAccountIDs(for:fallback:)`` this preserves the
    /// distinction between the absent wire value and an explicit empty list.
    /// Neither grants access after cutover.
    /// Unreadable selections deny all accounts until a non-rendering retry succeeds;
    /// use `confirmedAccountMemberships()` for transfer instead of serializing that denial.
    public func storedActiveAccountIDs(for profileID: String) -> [String]? {
        unconfirmedAccountSelectionProfileIDs.contains(profileID) ? [] : accountSelections[profileID]
    }

    public func setActiveAccountIDs(_ ids: [String], for profileID: String) {
        do {
            try writeMembership(ids, for: profileID, replacing: true)
        } catch {
            unconfirmedAccountSelectionProfileIDs.insert(profileID)
        }
    }

    /// A synced deletion represents no source access, not an invitation to
    /// inherit accounts. Preserve the absent wire value for sync round trips.
    public func clearActiveAccountIDs(for profileID: String) {
        // An early synced clear must not be reinterpreted as legacy inheritance
        // when an interrupted cutover resumes. Mark the existing profile before
        // removing its wire value; unrecognized incoming profiles never inherit.
        if sourceMigration?.pending.isEmpty != true,
           var local = profiles.first(where: { $0.id == profileID }),
           local.excludesLegacySourceInheritance != true {
            local.excludesLegacySourceInheritance = true
            update(local)
            do { try confirmPersistedProfile(local) } catch {
                setActiveAccountIDs([], for: profileID)
                return
            }
        }
        unconfirmedEdits[profileID] = nil
        unconfirmedClears.insert(profileID)
        store.clearActiveAccountIDs(forProfile: profileID)
        refreshAccountSelection(for: profileID)
    }

    public func confirmPersistedProfile(_ profile: Profile) throws {
        guard try store.readProfiles().contains(profile), profiles.contains(profile),
              profile.pendingSyncedDeletion != true else { throw AccountSelectionError.unavailable }
    }

    public func confirmedSourceRoster() throws -> [Profile] {
        let durable = try store.readProfiles()
        let ids = Set(durable.map(\.id))
        guard !ids.isEmpty, !ids.contains(""), ids.count == durable.count, ids == Set(profiles.map(\.id)) else {
            throw AccountSelectionError.unavailable
        }
        return durable
    }

    private func writeMembership(_ ids: [String], for id: String, replacing: Bool = false) throws {
        unconfirmedClears.remove(id)
        do {
            // An explicit replacement needs no prior value. A failed readback
            // still suspends access until the requested selection is confirmed.
            if try replacing || store.readActiveAccountIDs(forProfile: id) != ids {
                store.setActiveAccountIDs(ids, forProfile: id)
            }
            guard try store.readActiveAccountIDs(forProfile: id) == ids else {
                throw AccountSelectionError.unavailable
            }
            accountSelections[id] = ids
            unconfirmedEdits[id] = nil
            unconfirmedAccountSelectionProfileIDs.remove(id)
        } catch {
            unconfirmedEdits[id] = ids
            unconfirmedAccountSelectionProfileIDs.insert(id)
            throw AccountSelectionError.unavailable
        }
    }

    /// Receives the complete, pre-mutation legacy household selection, never an
    /// error-shaped empty array. Persist the plan first: interrupted conversions
    /// can only retry the original IDs, even if the account roster later grows.
    public func prepareSourceMemberships(
        legacy: () throws -> (active: [String], playlists: Set<String>)
    ) throws {
        if sourceMigration?.pending.isEmpty == true { return }
        let roster = try confirmedSourceRoster()
        var plan: ProfileSourceMigration
        if let saved = try store.readSourceMigration() {
            plan = saved
            // Another model may have completed the cutover since our initial
            // read. Adopt its durable grants AND removals, not our older cache.
            if saved.pending.isEmpty { refreshAccountSelections() }
        } else {
            let snapshot = try legacy()
            let eligible = roster.filter { $0.excludesLegacySourceInheritance != true && $0.pendingSyncedDeletion != true }
            let singleViewer = roster.count == 1 && eligible.count == 1
            // Freeze the roster and limits BEFORE reading any memberships. An
            // unreadable peer can delay conversion but never enlarge its scope.
            plan = ProfileSourceMigration(
                pending: Dictionary(eligible.map { ($0.id, snapshot.active) }, uniquingKeysWith: { first, _ in first }),
                recoveryProfileID: singleViewer ? roster[0].id : nil,
                recoveryAccountIDs: singleViewer ? snapshot.playlists.intersection(snapshot.active) : []
            )
            try persistSourcePlan(plan)
        }
        if !plan.pending.isEmpty {
            for profile in roster where plan.pending[profile.id] != nil {
                let id = profile.id
                guard profile.excludesLegacySourceInheritance != true, profile.pendingSyncedDeletion != true,
                      let ids = plan.pending[id] else {
                    if plan.recoveryProfileID == id { plan.recoveryAccountIDs = [] }
                    continue
                }
                if unconfirmedEdits[id] != nil || unconfirmedClears.contains(id) {
                    // Retry an interrupted conversion only against its frozen
                    // target. Never restore an unrelated failed user edit.
                    guard unconfirmedEdits[id] == ids else { throw AccountSelectionError.unavailable }
                    try writeMembership(ids, for: id)
                }
                if let explicit = try store.readActiveAccountIDs(forProfile: id) {
                    if plan.recoveryProfileID == id { plan.recoveryAccountIDs.subtract(explicit) }
                    accountSelections[id] = explicit
                    unconfirmedAccountSelectionProfileIDs.remove(id)
                } else {
                    try writeMembership(ids, for: id)
                    if plan.recoveryProfileID == id { plan.recoveryAccountIDs = [] }
                }
            }
            plan.pending = [:]
            try persistSourcePlan(plan)
        }
        sourceMigration = plan
    }

    private func persistSourcePlan(_ plan: ProfileSourceMigration) throws {
        try store.writeSourceMigration(plan)
        guard try store.readSourceMigration() == plan else { throw AccountSelectionError.unavailable }
    }

    /// Verified read/modify/write retains absent IDs saved for reconnection.
    public func addSourceMemberships(_ ids: [String], for profileID: String) throws {
        try updateSourceMemberships(adding: ids, removing: [], for: profileID)
    }

    public func confirmedSourceMembership(for profileID: String) throws -> [String] {
        do {
            let saved = try store.readActiveAccountIDs(forProfile: profileID)
            guard reflectsRequestedMembership(saved, for: profileID) else { throw AccountSelectionError.unavailable }
            return saved ?? []
        } catch {
            unconfirmedAccountSelectionProfileIDs.insert(profileID)
            throw AccountSelectionError.unavailable
        }
    }

    public func updateSourceMemberships(adding: [String], removing: Set<String>, for profileID: String) throws {
        guard sourceMigration?.pending.isEmpty == true,
              let profile = profiles.first(where: { $0.id == profileID }) else {
            throw AccountSelectionError.unavailable
        }
        try confirmPersistedProfile(profile)
        let previous: [String]
        do {
            let durable = try store.readActiveAccountIDs(forProfile: profileID) ?? []
            previous = unconfirmedClears.contains(profileID) ? []
                : unconfirmedEdits[profileID].map { durable.filter(Set($0).contains) } ?? durable
        } catch {
            unconfirmedAccountSelectionProfileIDs.insert(profileID)
            throw AccountSelectionError.unavailable
        }
        try applySourceChanges(adding: adding, removing: removing, previous: previous, for: profileID)
    }

    /// A profile editor has an explicit selection, not a legacy household fallback.
    /// Never apply a stale draft over a membership changed by another device.
    package func editSourceMemberships(adding: [String], removing: Set<String>, for profile: Profile,
                                       expected: [String]) throws {
        try confirmPersistedProfile(profile)
        guard try store.readActiveAccountIDs(forProfile: profile.id) == expected,
              storedActiveAccountIDs(for: profile.id) == expected else { throw AccountSelectionError.unavailable }
        try applySourceChanges(adding: adding, removing: removing, previous: expected, for: profile.id)
    }

    private func applySourceChanges(adding: [String], removing: Set<String>, previous: [String], for profileID: String) throws {
        var next = previous.filter { !removing.contains($0) }
        for id in adding where !next.contains(id) { next.append(id) }
        try writeMembership(next, for: profileID)
    }

    public var legacyPlaylistRecoveryIDs: Set<String> {
        guard let plan = sourceMigration, plan.recoveryProfileID == activeProfileID,
              profiles.count == 1, !activeProfile.isKids, !activeProfile.needsSetup,
              !unconfirmedAccountSelectionProfileIDs.contains(activeProfileID) else { return [] }
        return plan.recoveryAccountIDs.subtracting(accountSelections[activeProfileID] ?? [])
    }

    public func restoreLegacyPlaylistMembership(_ id: String, for profileID: String) throws {
        guard activeProfileID == profileID, legacyPlaylistRecoveryIDs.contains(id),
              var plan = try store.readSourceMigration(), plan.recoveryProfileID == profileID,
              plan.recoveryAccountIDs.contains(id), try store.readProfiles() == profiles else {
            throw AccountSelectionError.unavailable
        }
        // Consume before granting. Even a crash must not keep an old recovery
        // authorization around after the viewer later removes this source.
        plan.recoveryAccountIDs.remove(id)
        try persistSourcePlan(plan)
        sourceMigration = plan
        try addSourceMemberships([id], for: profileID)
    }

    public func confirmedAccountMemberships() throws -> [String: [String]] {
        guard unconfirmedAccountSelectionProfileIDs.isEmpty else {
            throw AccountSelectionError.unavailable
        }
        let known = Set(profiles.map(\.id))
        return accountSelections.filter { known.contains($0.key) }
    }

    /// Refresh a long-lived sync projection after a local shell writes through ProfileStore.
    /// Never interpret an unavailable roster as an instruction to delete the household.
    package func refreshPersistedHousehold() throws {
        let current = try store.readProfiles()
        guard !current.isEmpty, Set(current.map(\.id)).count == current.count else {
            throw AccountSelectionError.unavailable
        }
        if current != profiles { profiles = current }
        let selected = store.activeProfileID(in: current)
        hasRememberedSelection = selected != nil
        if let id = selected ?? current.first?.id, activeProfileID != id { activeProfileID = id }
        rootNamespaceOwnerID = store.rootNamespaceOwnerID().flatMap { id in
            current.contains { $0.id == id && $0.pendingSyncedDeletion != true } ? id : nil
        }
        refreshAccountSelections()
        guard unconfirmedAccountSelectionProfileIDs.isEmpty else { throw AccountSelectionError.unavailable }
    }

    /// An unreadable or not-yet-migrated selection is not a peer edit.
    /// Fallback bytes are for sync only; they never authorize local access.
    public func captureAccountMembership(for profileID: String, fallback: Data?) -> Data? {
        guard let profile = profiles.first(where: { $0.id == profileID }) else { return nil }
        if !sourceMembershipsPrepared, profile.excludesLegacySourceInheritance != true {
            // A peer may have written an explicit choice while conversion was
            // blocked. Publish that choice, but never turn legacy absence into a delete.
            refreshAccountSelection(for: profileID)
            if accountSelections[profileID] == nil { return fallback }
        }
        if unconfirmedAccountSelectionProfileIDs.contains(profileID) { return fallback }
        return accountSelections[profileID].flatMap { CanonicalJSON.encode($0.sorted()) }
    }

    /// Called by account reload/foreground recovery, never by a rendering accessor.
    @discardableResult
    public func retryUnconfirmedAccountSelections() -> Bool {
        let pending = unconfirmedAccountSelectionProfileIDs
        for id in pending.sorted() { refreshAccountSelection(for: id) }
        return pending != unconfirmedAccountSelectionProfileIDs
    }

    /// Rendering and authorization identities use model state, never synchronous
    /// household Keychain reads. Membership writes read back the durable value.
    private func refreshAccountSelections() {
        let known = Set(profiles.map(\.id))
        accountSelections = accountSelections.filter { known.contains($0.key) }
        unconfirmedAccountSelectionProfileIDs.formIntersection(known)
        unconfirmedEdits = unconfirmedEdits.filter { known.contains($0.key) }
        unconfirmedClears.formIntersection(known)
        for profile in profiles { refreshAccountSelection(for: profile.id) }
    }

    private func refreshAccountSelection(for profileID: String) {
        do {
            let saved = try store.readActiveAccountIDs(forProfile: profileID)
            guard reflectsRequestedMembership(saved, for: profileID) else { throw AccountSelectionError.unavailable }
            accountSelections[profileID] = saved
            unconfirmedEdits[profileID] = nil
            unconfirmedClears.remove(profileID)
            unconfirmedAccountSelectionProfileIDs.remove(profileID)
        } catch {
            let newlyUnavailable = unconfirmedAccountSelectionProfileIDs.insert(profileID).inserted
            #if canImport(OSLog)
            if newlyUnavailable {
                Self.logger.error("Profile account selection unavailable; access is suspended until a successful retry")
            }
            #endif
        }
    }

    private func reflectsRequestedMembership(_ saved: [String]?, for profileID: String) -> Bool {
        if let requested = unconfirmedEdits[profileID] { return saved == requested }
        return !unconfirmedClears.contains(profileID) || saved == nil
    }

}
