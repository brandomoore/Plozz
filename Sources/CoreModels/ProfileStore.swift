import Foundation
import Observation
#if canImport(OSLog)
import OSLog
#endif

public protocol ProfilePersisting: Sendable {
    func loadProfiles() -> [Profile]
    func readProfiles() throws -> [Profile]
    func saveProfiles(_ profiles: [Profile])
    func readSourceMigration() throws -> ProfileSourceMigration?
    func writeSourceMigration(_ migration: ProfileSourceMigration) throws
    func activeProfileID() -> String?
    func activeProfileID(in roster: [Profile]) -> String?
    func setActiveProfileID(_ id: String?)
    func lastUsedDates() -> [String: Date]
    func markProfileUsed(_ profileID: String, at date: Date)
    func activeAccountIDs(forProfile profileID: String) -> [String]?
    func readActiveAccountIDs(forProfile profileID: String) throws -> [String]?
    func setActiveAccountIDs(_ ids: [String], forProfile profileID: String)
    func clearActiveAccountIDs(forProfile profileID: String)
    @discardableResult
    func migrateLegacyIfNeeded(defaultName: String, defaultActiveAccountIDs: [String]) -> [Profile]

    // MARK: Household preferences

    func rootNamespaceOwnerID() -> String?
    func setRootNamespaceOwnerID(_ id: String?)

    func firstRunProfileSetupComplete() -> Bool
    func setFirstRunProfileSetupComplete(_ value: Bool)

    func parentalPIN() -> ParentalPIN?
    func setParentalPIN(_ value: ParentalPIN?)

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

public struct ProfileSourceMigration: Codable, Equatable, Sendable {
    var pending: [String: [String]]
    var recoveryProfileID: String?
    var recoveryAccountIDs: Set<String>
}

public final class ProfileStore: ProfilePersisting, @unchecked Sendable {
    private let defaults: UserDefaults
    /// Apple TV partitions UserDefaults by system user. Share the household roster and
    /// memberships through Keychain, but keep the active selection per user.
    private let secureStore: SecureStoring?
    private let lock = NSLock()
    private var didMigrateShared = false
    private var decodedProfiles: (data: Data, profiles: [Profile])?
    #if canImport(OSLog)
    private static let logger = Logger(subsystem: "com.plozz.app", category: "profiles")
    #endif

    private let profilesKey = "com.plozz.profiles.v1"
    private let sourceMigrationKey = "com.plozz.profiles.sourceMembership.v1"
    private let pendingSharedMembershipKeysKey = "com.plozz.profiles.pendingSharedMembershipKeys"
    private let activeProfileIDKey = "com.plozz.profiles.activeID"
    private let perProfileActiveAccountsPrefix = "com.plozz.profile.activeAccounts."
    private let legacyAskOnStartupKey = "com.plozz.profiles.askOnStartup"
    private let lastUsedKey = "com.plozz.profiles.lastUsed"
    private let legacyProfilesEnabledKey = "com.plozz.profiles.enabled"
    private let firstRunSetupKey = "com.plozz.profiles.firstRunSetupComplete"
    private let parentalPINKey = "com.plozz.profiles.parentalPIN"
    private let rootNamespaceOwnerKey = "com.plozz.profiles.rootNamespaceOwner"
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
        guard let data = try readProfileDataLocked(profilesKey) else { return [] }
        if let decodedProfiles, decodedProfiles.data == data { return decodedProfiles.profiles }
        let profiles = try JSONDecoder().decode([Profile].self, from: data)
        decodedProfiles = (data, profiles)
        return profiles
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
        let roster = loadProfilesLocked()
        let keys = sharedMigrationMembershipKeys(for: roster)
            .union([profilesKey, sourceMigrationKey, legacyAskOnStartupKey, legacyProfilesEnabledKey, firstRunSetupKey, parentalPINKey])
        for key in keys.sorted() {
            if let secureStore { try secureStore.removeValue(for: key) }
            defaults.removeObject(forKey: key)
        }
        let root = defaults.string(forKey: rootNamespaceOwnerKey)
        let namespaces: [String?] = [nil] + roster.filter { $0.id != root }.map(\.id)
        for ns in namespaces {
            defaults.removeObject(forKey: SettingsKey.scoped(NavigationLibraryLayoutStore.storageKey, namespace: ns))
            defaults.removeObject(forKey: SettingsKey.scoped(NavigationStyle.storageKey, namespace: ns))
            defaults.removeObject(forKey: SettingsKey.scoped(HomeLibraryVisibilityStore.storageKey, namespace: ns))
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
            // A failed shared read is not an empty household. Retrying during a save
            // can overwrite a recovered roster with a new default.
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
            avatarEmoji: Profile.randomAvatarEmoji()
        )
        profile.avatarPhotoDeclined = false
        saveProfilesLocked([profile])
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

    private func isMigratedProfileKey(_ key: String) -> Bool {
        key == profilesKey || key.hasPrefix(perProfileActiveAccountsPrefix)
    }

    private func sharedMigrationMembershipKeys(for profiles: [Profile]) -> Set<String> {
        Set(profiles.map { accountsKey($0.id) })
            .union(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(perProfileActiveAccountsPrefix) })
            .union((defaults.stringArray(forKey: pendingSharedMembershipKeysKey) ?? [])
                .filter { $0.hasPrefix(perProfileActiveAccountsPrefix) })
    }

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
            defaults.set(membershipKeys.sorted(), forKey: pendingSharedMembershipKeysKey)
            for key in membershipKeys.sorted() {
                if let accData = try defaultsDataLocked(key) {
                    _ = try JSONDecoder().decode([String].self, from: accData)
                    try secureStore.setString(String(decoding: accData, as: UTF8.self), for: key)
                } else {
                    try secureStore.removeValue(for: key)
                }
            }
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
    /// Cloud deletions can arrive before the rest of the roster. Publishing a temporarily
    /// retained profile would recreate its deleted record.
    public var profilesForSync: [Profile] { profiles.filter { $0.pendingSyncedDeletion != true } }
    public var pendingSyncedDeletionProfileIDs: Set<String> {
        Set(profiles.filter { $0.pendingSyncedDeletion == true }.map(\.id))
    }
    private var accountSelections: [String: [String]] = [:]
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

    public func noteProfileUnlocked(_ id: String) {
        unlockedProfileLocks[id] = profiles.first(where: { $0.id == id })?.lock
    }

    public func forgetProfileUnlock(_ id: String) {
        unlockedProfileLocks[id] = nil
    }
    public private(set) var hasRememberedSelection: Bool
    public var parentalPIN: ParentalPIN? {
        profiles.first?.parentalPIN ?? legacyLocalParentalPIN
    }

    @ObservationIgnored private var legacyLocalParentalPIN: ParentalPIN?

    private let store: ProfilePersisting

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
        if let stored = store.rootNamespaceOwnerID(),
           migrated.contains(where: { $0.id == stored && $0.pendingSyncedDeletion != true }) {
            self.rootNamespaceOwnerID = stored
        } else if store.rootNamespaceOwnerID() == nil {
            let inherited = migrated.first(where: { $0.id == ProfileStore.defaultProfileID })
                ?? migrated.first
            self.rootNamespaceOwnerID = inherited?.id
            if let id = inherited?.id { store.setRootNamespaceOwnerID(id) }
        } else {
            self.rootNamespaceOwnerID = nil
        }
        self.legacyLocalParentalPIN = legacyPIN
        refreshAccountSelections()
        migrateLocalParentalPINIfNeeded()
    }

    private func migrateLocalParentalPINIfNeeded() {
        guard let local = legacyLocalParentalPIN, let anchor = profiles.first else { return }

        // A nil PIN with a revision records a deliberate removal. Importing a local PIN
        // would override that deletion across devices.
        guard anchor.parentalPIN == nil, anchor.effectiveParentalPINRevision == nil else {
            legacyLocalParentalPIN = nil
            store.setParentalPIN(nil)
            return
        }

        setParentalPIN(local)
    }

    public var activeProfile: Profile {
        profiles.first { $0.id == activeProfileID } ?? profiles.first
            ?? Profile(id: ProfileStore.defaultProfileID, name: "Me")
    }

    // MARK: Parental controls

    @discardableResult
    public func setParentalPIN(_ pin: ParentalPIN?) -> Bool {
        guard !profiles.isEmpty else { return false }
        var updated = profiles
        updated[0].replaceParentalPIN(with: pin)
        store.saveProfiles(updated)
        let saved: Profile?
        do {
            saved = try store.readProfiles().first
        } catch {
            // The new PIN may have been saved. Enforce it now rather than leave a gap until relaunch.
            if pin != nil { profiles = updated }
            return false
        }
        guard let saved, saved.id == updated[0].id,
              saved.parentalPIN == pin,
              saved.parentalPINRevision == updated[0].parentalPINRevision else { return false }
        profiles = updated
        legacyLocalParentalPIN = nil
        store.setParentalPIN(nil)
        return true
    }

    public func matchesParentalPIN(_ pin: String) -> Bool {
        guard let parentalPIN else { return false }
        return parentalPIN.matches(pin: pin)
    }

    public var enforcesKidsRestrictions: Bool { parentalPIN != nil }

    public var managementRequiresParentalPIN: Bool {
        activeProfile.isKids && enforcesKidsRestrictions
    }

    public func canEditRestrictedSettings(of profile: Profile) -> Bool {
        Self.canEditRestrictedSettings(of: profile, parentalPIN: parentalPIN)
    }

    package static func canEditRestrictedSettings(of profile: Profile, parentalPIN: ParentalPIN?) -> Bool {
        !(profile.isKids && parentalPIN != nil)
    }

    public func requiresParentalPIN(switchingFrom from: Profile, to: Profile) -> Bool {
        Self.requiresParentalPIN(switchingFrom: from, to: to, parentalPIN: parentalPIN)
    }

    package static func requiresParentalPIN(switchingFrom from: Profile, to: Profile, parentalPIN: ParentalPIN?) -> Bool {
        parentalPIN != nil && from.isKids && !to.isKids
    }

    public func isDefault(_ profile: Profile) -> Bool {
        profile.id == rootNamespaceOwnerID
    }

    public var activeNamespace: String? {
        activeProfile.settingsNamespace(isDefault: isDefault(activeProfile))
    }

    public func select(_ id: String) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        activeProfileID = id
        hasRememberedSelection = true
        store.setActiveProfileID(id)
        store.markProfileUsed(id, at: Date())
    }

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
        profile.replaceKidsProfile(with: isKidsProfile)
        // Persist even an empty selection before publishing the profile so it cannot be
        // mistaken for one that inherits household sources.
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

    public func importProfiles(_ incoming: [Profile]) {
        guard !incoming.isEmpty else { return }
        // Default profiles share an ID across devices even when they belong to different
        // people. Pairing must not replace a configured receiver's default.
        let receiverConfigured = firstRunProfileSetupComplete
        var byID: [String: Profile] = [:]
        var order: [String] = []
        for p in profiles {
            if byID[p.id] == nil { order.append(p.id) }
            byID[p.id] = p
        }
        for p in incoming {
            if p.id == ProfileStore.defaultProfileID, receiverConfigured, let local = byID[p.id] {
                // The default record also carries the household PIN, so skipping it
                // entirely can leave imported Kids profiles unenforced.
                var merged = local
                merged.parentalPIN = p.parentalPIN
                merged.parentalPINRevision = p.effectiveParentalPINRevision
                merged.resolveSecurityFields(against: local)
                byID[p.id] = merged
                continue // otherwise don't clobber a configured receiver's own default
            }
            if byID[p.id] == nil { order.append(p.id) }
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

    public func applySyncedProfileDTOs(_ upserts: [String: ProfileSyncDTO], deletions: Set<String>,
                                       photoSources: ProfilePhotoSourceSyncMap = .identity) {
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

    public func applyServerPhoto(_ url: URL?, source: ProfilePhotoSource, publicURL: URL? = nil,
                                 relinks: (ProfilePhotoSource) -> Bool = { _ in false },
                                 restores: (Profile) -> Bool = { _ in false },
                                 legacySource: (String?) -> ProfilePhotoSource?) throws {
        var updated = profiles
        for index in updated.indices where updated[index].pendingSyncedDeletion != true {
            let current = updated[index]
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

    public var firstRunProfileSetupComplete: Bool {
        store.firstRunProfileSetupComplete()
            || (profiles.count > 1 && profiles.contains { !$0.needsSetup })
    }

    public func markFirstRunProfileSetupComplete() {
        if var profile = profiles.first(where: { $0.id == activeProfileID }), profile.needsSetup {
            profile.needsSetup = false
            update(profile)
        }
        store.setFirstRunProfileSetupComplete(true)
    }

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

    public func resetToPristineDefaultForDebugging() {
        resetToPristineDefault(store.resetForDebugging)
    }

    public func resetToPristineDefaultAfterSyncErasure() throws {
        try resetToPristineDefault(store.resetForSyncErasure)
    }

    private func resetToPristineDefault(_ erase: () throws -> Void) rethrows {
        #if os(tvOS)
        if let interfaceStore {
            try interfaceStore.reset(whileErasing: erase)
        } else {
            try erase()
        }
        #else
        try erase()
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


    /// The fallback survives relaunch but the in-memory parental hold does not. Prefer another
    /// Kids profile to avoid reopening unrestricted after a synced deletion.
    private func fallbackProfile(leaving outgoing: Profile?) -> Profile? {
        if let outgoing, outgoing.isKids, enforcesKidsRestrictions,
           let sibling = profiles.first(where: { $0.isKids }) {
            return sibling
        }
        return profiles.first
    }

    public func remove(_ id: String) {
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
        // Keep the deleted owner's ID on disk or startup migration can assign its unscoped
        // settings to a surviving profile.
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

    /// Omitted membership preserves the receiver's choice; an explicit empty list revokes every
    /// source.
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

    public func activeAccountIDs(for profileID: String) -> [String] {
        storedActiveAccountIDs(for: profileID) ?? []
    }

    /// An unreadable selection denies local access but is not an explicit revocation. Transfer
    /// only confirmed memberships.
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

    public func clearActiveAccountIDs(for profileID: String) {
        // Mark the profile before clearing its membership so a resumed migration cannot
        // interpret a synced removal as permission to inherit sources.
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

    /// Persist the original household IDs before conversion so retries cannot grant access to
    /// servers added later.
    public func prepareSourceMemberships(
        legacy: () throws -> (active: [String], playlists: Set<String>)
    ) throws {
        if sourceMigration?.pending.isEmpty == true { return }
        let roster = try confirmedSourceRoster()
        var plan: ProfileSourceMigration
        if let saved = try store.readSourceMigration() {
            plan = saved
            if saved.pending.isEmpty { refreshAccountSelections() }
        } else {
            let snapshot = try legacy()
            let eligible = roster.filter { $0.excludesLegacySourceInheritance != true && $0.pendingSyncedDeletion != true }
            let singleViewer = roster.count == 1 && eligible.count == 1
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
        // Persist consumption before granting access so a crash cannot leave recovery
        // permission to undo a later removal.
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

    /// Fallback bytes preserve the sync record during a failed read or pending migration; they
    /// never authorize local access.
    public func captureAccountMembership(for profileID: String, fallback: Data?) -> Data? {
        guard let profile = profiles.first(where: { $0.id == profileID }) else { return nil }
        if !sourceMembershipsPrepared, profile.excludesLegacySourceInheritance != true {
            refreshAccountSelection(for: profileID)
            if accountSelections[profileID] == nil { return fallback }
        }
        if unconfirmedAccountSelectionProfileIDs.contains(profileID) { return fallback }
        return accountSelections[profileID].flatMap { CanonicalJSON.encode($0.sorted()) }
    }

    @discardableResult
    public func retryUnconfirmedAccountSelections() -> Bool {
        let pending = unconfirmedAccountSelectionProfileIDs
        for id in pending.sorted() { refreshAccountSelection(for: id) }
        return pending != unconfirmedAccountSelectionProfileIDs
    }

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
