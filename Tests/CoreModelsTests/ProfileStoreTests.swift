import XCTest
@testable import CoreModels

final class ProfileStoreTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "ProfileStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    // MARK: Migration

    @MainActor
    func testFailedParentalPINWritesPreserveTheConfirmedPINAndRevision() throws {
        let defaults = makeDefaults()
        let secure = InMemorySecureStoringDouble()
        let model = ProfilesModel(store: ProfileStore(defaults: defaults, secureStore: secure))
        let original = try XCTUnwrap(ParentalPIN.make(pin: "1234", iterations: 1))
        let replacement = try XCTUnwrap(ParentalPIN.make(pin: "5678", iterations: 1))
        XCTAssertTrue(model.setParentalPIN(original))
        let confirmed = model.profiles
        secure.failedWriteKeys = ["com.plozz.profiles.v1"]
        XCTAssertFalse(model.setParentalPIN(replacement))
        XCTAssertFalse(model.setParentalPIN(nil))
        XCTAssertFalse(model.setParentalPIN(original))
        XCTAssertEqual(model.profiles, confirmed)
        XCTAssertTrue(model.matchesParentalPIN("1234"))
        let restarted = ProfilesModel(store: ProfileStore(defaults: defaults, secureStore: secure))
        XCTAssertEqual(restarted.profiles, confirmed)
    }

    @MainActor
    func testUnverifiedParentalPINIsEnforcedAndNeverRemoved() throws {
        let secure = InMemorySecureStoringDouble()
        let model = ProfilesModel(store: ProfileStore(defaults: makeDefaults(), secureStore: secure))
        secure.unreadableRoster = true
        XCTAssertFalse(model.setParentalPIN(try XCTUnwrap(ParentalPIN.make(pin: "1234", iterations: 1))))
        XCTAssertTrue(model.matchesParentalPIN("1234"), "It may have been saved, so don't leave a gap until relaunch")
        XCTAssertFalse(model.setParentalPIN(nil))
        XCTAssertTrue(model.matchesParentalPIN("1234"))
    }

    @MainActor
    func testFailedParentalPINMigrationAndRemovalKeepLegacyPINAcrossRestart() throws {
        let defaults = makeDefaults()
        let secure = InMemorySecureStoringDouble()
        let store = ProfileStore(defaults: defaults, secureStore: secure)
        let roster = store.migrateLegacyIfNeeded(defaultName: "Me", defaultActiveAccountIDs: [])
        let original = try XCTUnwrap(ParentalPIN.make(pin: "1234", iterations: 1))
        store.setParentalPIN(original)
        secure.failedWriteKeys = ["com.plozz.profiles.v1"]
        let model = ProfilesModel(store: store)
        XCTAssertEqual(model.profiles, roster)
        XCTAssertFalse(model.setParentalPIN(nil))
        XCTAssertTrue(model.matchesParentalPIN("1234"))
        let reopened = ProfileStore(defaults: defaults, secureStore: secure)
        let restarted = ProfilesModel(store: reopened)
        XCTAssertTrue(restarted.matchesParentalPIN("1234"))
        XCTAssertEqual(reopened.parentalPIN(), original)
    }

    func testInstallationProbeDoesNotCreateOrMigrateProfiles() throws {
        let defaults = makeDefaults()
        let secure = InMemorySecureStoringDouble()
        let store = ProfileStore(defaults: defaults, secureStore: secure)
        XCTAssertFalse(try store.hasPersistedProfiles())
        XCTAssertNil(secure.string(for: "com.plozz.profiles.v1"))
        let legacy = ProfileStore(defaults: defaults)
        _ = legacy.migrateLegacyIfNeeded(defaultName: "Original", defaultActiveAccountIDs: [])
        XCTAssertTrue(try store.hasPersistedProfiles())
        XCTAssertNil(secure.string(for: "com.plozz.profiles.v1"))
        XCTAssertNotNil(defaults.data(forKey: "com.plozz.profiles.v1"))
        _ = store.loadProfiles()
        XCTAssertTrue(try ProfileStore(defaults: makeDefaults(), secureStore: secure).hasPersistedProfiles())
    }

    func testMigrationCreatesSingleDefaultProfile() {
        let store = ProfileStore(defaults: makeDefaults())
        let profiles = store.migrateLegacyIfNeeded(defaultName: "Me", defaultActiveAccountIDs: ["a1"])
        XCTAssertEqual(profiles.count, 1)
        XCTAssertEqual(profiles.first?.id, ProfileStore.defaultProfileID)
        XCTAssertEqual(profiles.first?.name, "Me")
        // Migration creates a profile without selecting it for this user.
        XCTAssertNil(store.activeProfileID())
        XCTAssertEqual(store.activeAccountIDs(forProfile: ProfileStore.defaultProfileID), ["a1"])
    }

    func testMigrationIsIdempotent() {
        let defaults = makeDefaults()
        let store = ProfileStore(defaults: defaults)
        _ = store.migrateLegacyIfNeeded(defaultName: "Me", defaultActiveAccountIDs: [])
        // A second run (or a fresh store over the same defaults) must not add a
        // duplicate default profile.
        let again = ProfileStore(defaults: defaults)
            .migrateLegacyIfNeeded(defaultName: "Other", defaultActiveAccountIDs: ["x"])
        XCTAssertEqual(again.count, 1)
        XCTAssertEqual(again.first?.name, "Me")
    }

    // MARK: Round-trips

    func testProfilesRoundTripInCreatedOrder() {
        let defaults = makeDefaults()
        let store = ProfileStore(defaults: defaults)
        let a = Profile(name: "A", createdAt: Date(timeIntervalSince1970: 10))
        let b = Profile(name: "B", createdAt: Date(timeIntervalSince1970: 20))
        store.saveProfiles([b, a]) // saved out of order
        let loaded = ProfileStore(defaults: defaults).loadProfiles()
        XCTAssertEqual(loaded.map(\.name), ["A", "B"])
    }

    func testActiveProfileIDDroppedWhenProfileGone() {
        let defaults = makeDefaults()
        let store = ProfileStore(defaults: defaults)
        let p = Profile(name: "Kid")
        store.saveProfiles([p])
        store.setActiveProfileID(p.id)
        XCTAssertEqual(store.activeProfileID(), p.id)
        // Removing the profile invalidates the stored active id.
        store.saveProfiles([])
        XCTAssertNil(store.activeProfileID())
    }

    func testPerProfileActiveAccountsAreIsolated() {
        let defaults = makeDefaults()
        let store = ProfileStore(defaults: defaults)
        store.setActiveAccountIDs(["j1"], forProfile: "p1")
        store.setActiveAccountIDs(["x1", "x2"], forProfile: "p2")
        XCTAssertEqual(store.activeAccountIDs(forProfile: "p1"), ["j1"])
        XCTAssertEqual(store.activeAccountIDs(forProfile: "p2"), ["x1", "x2"])
        XCTAssertNil(store.activeAccountIDs(forProfile: "unknown"))
    }

    func testThrowingMembershipReadDistinguishesAbsenceEmptyAndCorruption() throws {
        let secure = InMemorySecureStoringDouble()
        let store = ProfileStore(defaults: makeDefaults(), secureStore: secure)
        XCTAssertNil(try store.readActiveAccountIDs(forProfile: "p"))
        store.setActiveAccountIDs([], forProfile: "p")
        XCTAssertEqual(try store.readActiveAccountIDs(forProfile: "p"), [])
        secure.unreadableMembershipIDs = ["p"]
        XCTAssertThrowsError(try store.readActiveAccountIDs(forProfile: "p"))
        secure.unreadableMembershipIDs = []
        try secure.setString("not JSON", for: "com.plozz.profile.activeAccounts.p")
        XCTAssertThrowsError(try store.readActiveAccountIDs(forProfile: "p"))
    }

    // MARK: Shared (user-independent Keychain) backing

    func testProfilesPersistInSecureStoreNotDefaults() {
        let defaults = makeDefaults()
        let secure = InMemorySecureStoringDouble()
        let store = ProfileStore(defaults: defaults, secureStore: secure)
        let p = Profile(name: "Mom")
        store.saveProfiles([p])
        store.setActiveAccountIDs(["a1"], forProfile: p.id)
        // Shared bits live in the secure store, never UserDefaults.
        XCTAssertNotNil(secure.string(for: "com.plozz.profiles.v1"))
        XCTAssertNil(defaults.data(forKey: "com.plozz.profiles.v1"))
        // A new store over a *different* (per-user) defaults but the same shared
        // secure store still sees the household profiles + account subsets.
        let other = ProfileStore(defaults: makeDefaults(), secureStore: secure)
        XCTAssertEqual(other.loadProfiles().map(\.name), ["Mom"])
        XCTAssertEqual(other.activeAccountIDs(forProfile: p.id), ["a1"])
    }

    func testMigratesExistingProfilesFromDefaultsToSecureStore() throws {
        let defaults = makeDefaults()
        // Seed an existing (pre-entitlement) install's profiles in UserDefaults.
        let legacy = ProfileStore(defaults: defaults)
        let p = legacy.migrateLegacyIfNeeded(defaultName: "Me", defaultActiveAccountIDs: ["acc"]).first!
        XCTAssertNotNil(defaults.data(forKey: "com.plozz.profiles.v1"))

        // First launch with the shared store wired migrates them across.
        let secure = InMemorySecureStoringDouble()
        let migrated = ProfileStore(defaults: defaults, secureStore: secure)
        XCTAssertEqual(migrated.loadProfiles().map(\.id), [p.id])
        XCTAssertEqual(migrated.activeAccountIDs(forProfile: p.id), ["acc"])
        // Old UserDefaults copies are retired so they don't linger per-user.
        XCTAssertNil(defaults.data(forKey: "com.plozz.profiles.v1"))
        XCTAssertNotNil(secure.string(for: "com.plozz.profiles.v1"))
    }

    func testFailedSharedMigrationRetainsProfilesAndMembershipForRetry() throws {
        let defaults = makeDefaults()
        let legacy = ProfileStore(defaults: defaults)
        let profile = legacy.migrateLegacyIfNeeded(
            defaultName: "Original", defaultActiveAccountIDs: ["account"]
        )[0]
        let secure = InMemorySecureStoringDouble()
        secure.failWrites = true
        let migrated = ProfileStore(defaults: defaults, secureStore: secure)
        XCTAssertEqual(migrated.loadProfiles(), [profile])
        XCTAssertEqual(try migrated.readActiveAccountIDs(forProfile: profile.id), ["account"])
        XCTAssertEqual(migrated.migrateLegacyIfNeeded(defaultName: "Replacement", defaultActiveAccountIDs: []), [profile])

        XCTAssertNotNil(defaults.data(forKey: "com.plozz.profiles.v1"))
        XCTAssertNotNil(defaults.data(forKey: "com.plozz.profile.activeAccounts.\(profile.id)"))
        secure.failWrites = false
        XCTAssertEqual(migrated.loadProfiles(), [profile])
        XCTAssertEqual(migrated.activeAccountIDs(forProfile: profile.id), ["account"])
    }

    func testInterruptedSharedMigrationKeepsLocalEditsAndRetriesAfterRestart() throws {
        let defaults = makeDefaults()
        let legacy = ProfileStore(defaults: defaults)
        var profile = legacy.migrateLegacyIfNeeded(defaultName: "Original", defaultActiveAccountIDs: ["account"])[0]
        let secure = InMemorySecureStoringDouble()
        secure.failedWriteKeys = ["com.plozz.profiles.v1"]
        let migrated = ProfileStore(defaults: defaults, secureStore: secure)
        XCTAssertEqual(migrated.loadProfiles(), [profile])
        XCTAssertNotNil(secure.string(for: "com.plozz.profile.activeAccounts.\(profile.id)"))
        XCTAssertNil(secure.string(for: "com.plozz.profiles.v1"), "A partial membership copy must not commit the roster.")

        profile.name = "Renamed"
        migrated.saveProfiles([profile])
        migrated.clearActiveAccountIDs(forProfile: profile.id)
        XCTAssertEqual(migrated.loadProfiles(), [profile])
        XCTAssertNil(try migrated.readActiveAccountIDs(forProfile: profile.id))

        secure.failedWriteKeys = []
        let restarted = ProfileStore(defaults: defaults, secureStore: secure)
        XCTAssertEqual(restarted.loadProfiles(), [profile])
        XCTAssertNil(try restarted.readActiveAccountIDs(forProfile: profile.id),
                     "A partially migrated membership must not reappear after it was removed.")
        XCTAssertNil(defaults.data(forKey: "com.plozz.profiles.v1"))
    }

    func testSharedReadFailureDoesNotOverwriteExistingRosterWithLegacyProfiles() throws {
        let defaults = makeDefaults()
        let legacy = ProfileStore(defaults: defaults)
        let original = legacy.migrateLegacyIfNeeded(defaultName: "Legacy", defaultActiveAccountIDs: ["old"])[0]
        let shared = Profile(name: "Shared")
        let secure = InMemorySecureStoringDouble()
        try secure.setString(String(decoding: JSONEncoder().encode([shared]), as: UTF8.self),
                             for: "com.plozz.profiles.v1")
        secure.unreadableRoster = true
        let store = ProfileStore(defaults: defaults, secureStore: secure)
        store.saveProfiles([original])
        XCTAssertNotNil(defaults.data(forKey: "com.plozz.profiles.v1"))
        secure.unreadableRoster = false
        XCTAssertEqual(store.loadProfiles(), [shared])
    }

    func testTransientMigrationReadFailureDoesNotSeedOverRecoveredProfiles() {
        let defaults = makeDefaults()
        let legacy = ProfileStore(defaults: defaults)
        let original = [
            Profile(id: ProfileStore.defaultProfileID, name: "Original"),
            Profile(name: "Another person")
        ].sorted { $0.createdAt < $1.createdAt }
        legacy.saveProfiles(original)
        let secure = InMemorySecureStoringDouble()
        secure.rosterReadsToFail = 1
        let store = ProfileStore(defaults: defaults, secureStore: secure)
        XCTAssertTrue(store.migrateLegacyIfNeeded(defaultName: "Replacement", defaultActiveAccountIDs: []).isEmpty)
        XCTAssertNotNil(defaults.data(forKey: "com.plozz.profiles.v1"))
        XCTAssertEqual(store.migrateLegacyIfNeeded(defaultName: "Replacement", defaultActiveAccountIDs: []), original)
        XCTAssertEqual(store.loadProfiles(), original)
    }

    func testPendingMembershipArrivingBeforeProfileSurvivesMigrationRecovery() throws {
        let defaults = makeDefaults()
        let legacy = ProfileStore(defaults: defaults)
        _ = legacy.migrateLegacyIfNeeded(defaultName: "Original", defaultActiveAccountIDs: ["account"])
        let secure = InMemorySecureStoringDouble()
        secure.failedWriteKeys = ["com.plozz.profiles.v1"]
        let store = ProfileStore(defaults: defaults, secureStore: secure)
        store.setActiveAccountIDs([], forProfile: "pending-empty")
        store.setActiveAccountIDs(["chosen"], forProfile: "pending-subset")
        store.setActiveAccountIDs(["old"], forProfile: "pending-clear")
        _ = store.loadProfiles()
        XCTAssertNotNil(secure.string(for: "com.plozz.profile.activeAccounts.pending-clear"))
        store.clearActiveAccountIDs(forProfile: "pending-clear")

        secure.failedWriteKeys = []
        let restarted = ProfileStore(defaults: defaults, secureStore: secure)
        _ = restarted.loadProfiles()
        XCTAssertEqual(try restarted.readActiveAccountIDs(forProfile: "pending-empty"), [])
        XCTAssertEqual(try restarted.readActiveAccountIDs(forProfile: "pending-subset"), ["chosen"])
        XCTAssertNil(try restarted.readActiveAccountIDs(forProfile: "pending-clear"))
        XCTAssertNil(defaults.data(forKey: "com.plozz.profile.activeAccounts.pending-empty"))
        XCTAssertNil(defaults.object(forKey: "com.plozz.profiles.pendingSharedMembershipKeys"))
    }

    func testResetRetiresPendingMigrationWithoutRestoringProfilesOrMemberships() throws {
        for syncErasure in [false, true] {
            let defaults = makeDefaults()
            let legacy = ProfileStore(defaults: defaults)
            _ = legacy.migrateLegacyIfNeeded(defaultName: "Original", defaultActiveAccountIDs: ["account"])
            let secure = InMemorySecureStoringDouble()
            secure.failedWriteKeys = ["com.plozz.profiles.v1"]
            let store = ProfileStore(defaults: defaults, secureStore: secure)
            store.setActiveAccountIDs([], forProfile: "pending")
            _ = store.loadProfiles()
            if syncErasure { try store.resetForSyncErasure() }
            else { store.resetForDebugging() }
            secure.failedWriteKeys = []
            let restarted = ProfileStore(defaults: defaults, secureStore: secure)
            XCTAssertTrue(restarted.loadProfiles().isEmpty)
            XCTAssertNil(try restarted.readActiveAccountIDs(forProfile: "pending"))
            XCTAssertNil(defaults.object(forKey: "com.plozz.profiles.pendingSharedMembershipKeys"))
        }
    }
}

/// In-memory `SecureStoring` double for exercising the shared-store path.
private final class InMemorySecureStoringDouble: SecureStoring, @unchecked Sendable {
    private var storage: [String: String] = [:]
    private(set) var reads = 0
    var failWrites = false
    var failedWriteKeys: Set<String> = []
    var unreadableRoster = false
    var rosterReadsToFail = 0
    var failRemovals = false
    var unreadableMembershipIDs: Set<String> = []
    var membershipReadsToFail = 0
    var failNextMembershipReadback = false
    func setString(_ value: String, for key: String) throws {
        if failWrites || failedWriteKeys.contains(key) { throw CocoaError(.fileWriteUnknown) }
        storage[key] = value
        if failNextMembershipReadback, key.hasPrefix("com.plozz.profile.activeAccounts.") {
            membershipReadsToFail += 1
            failNextMembershipReadback = false
        }
    }
    func string(for key: String) -> String? {
        reads += 1
        return storage[key]
    }
    func readString(for key: String) throws -> String? {
        if key == "com.plozz.profiles.v1", rosterReadsToFail > 0 {
            rosterReadsToFail -= 1
            throw CocoaError(.fileReadUnknown)
        }
        if unreadableRoster, key == "com.plozz.profiles.v1" { throw CocoaError(.fileReadUnknown) }
        let value = string(for: key)
        let prefix = "com.plozz.profile.activeAccounts."
        if key.hasPrefix(prefix) {
            if membershipReadsToFail > 0 {
                membershipReadsToFail -= 1
                throw CocoaError(.fileReadUnknown)
            }
            if unreadableMembershipIDs.contains(String(key.dropFirst(prefix.count))) {
                throw CocoaError(.fileReadUnknown)
            }
        }
        return value
    }
    func removeValue(for key: String) throws {
        if failRemovals { throw CocoaError(.fileWriteNoPermission) }
        storage[key] = nil
    }
}

@MainActor
final class ProfilesModelTests: XCTestCase {
    #if os(tvOS)
    func testInterfaceFollowsPlozzProfilesAcrossAppleTVUsers() throws {
        let household = InMemorySecureStoringDouble()
        let first = makeDefaults()
        let second = makeDefaults()
        func launch(_ defaults: UserDefaults) throws -> ProfilesModel {
            try ProfilesModel(preparingForLaunch: ProfileStore(defaults: defaults, secureStore: household))
        }
        let primary = NavigationLibraryLayout(
            order: [NavigationLibraryLayout.searchKey, NavigationLibraryLayout.homeKey, "plex:films"],
            hiddenKeys: [NavigationLibraryLayout.upcomingKey, NavigationLibraryLayout.liveTVKey,
                         NavigationLibraryLayout.allLibrariesKey]
        )
        NavigationLibraryLayoutStore(defaults: first).save(primary)
        HomeLibraryVisibilityStore(defaults: first).save(.init(disabledKeys: ["plex:kids"]))
        first.set(true, forKey: TopShelfSettingsModel.storageKey)
        let otherLayout = NavigationLibraryLayout(order: ["jellyfin:series"], hiddenKeys: ["plex:films"])
        let viewerID: String
        do {
            let profiles = try launch(first)
            viewerID = profiles.add(name: "Viewer", activeAccountIDs: ["jellyfin"]).id
            profiles.select(viewerID)
            let ns = profiles.activeNamespace
            NavigationLibraryLayoutStore(defaults: first, namespace: ns).save(otherLayout)
            HomeLibraryVisibilityStore(defaults: first, namespace: ns).save(.init(disabledKeys: ["jellyfin:movies"]))
            UIDensitySettingsStore(defaults: first, namespace: ns).save(.compact)
            XCTAssertEqual(profiles.activeProfileID, viewerID)
        }
        do {
            let profiles = try launch(second)
            XCTAssertFalse(profiles.hasRememberedSelection)
            XCTAssertNil(second.object(forKey: TopShelfSettingsModel.storageKey))
            XCTAssertEqual(NavigationLibraryLayoutStore(defaults: second).load(), primary)
            XCTAssertEqual(HomeLibraryVisibilityStore(defaults: second).load().disabledKeys, ["plex:kids"])
            profiles.select(viewerID)
            let ns = profiles.activeNamespace
            XCTAssertEqual(profiles.storedActiveAccountIDs(for: viewerID), ["jellyfin"])
            XCTAssertEqual(NavigationLibraryLayoutStore(defaults: second, namespace: ns).load(), otherLayout)
            XCTAssertEqual(HomeLibraryVisibilityStore(defaults: second, namespace: ns).load().disabledKeys, ["jellyfin:movies"])
            XCTAssertEqual(UIDensitySettingsStore(defaults: second, namespace: ns).load(), .compact)
            NavigationStyleSettingsStore(defaults: second, namespace: ns).save(.tabBar)
            NavigationLibraryLayoutStore(defaults: second, namespace: ns).save(.default)
            profiles.select(ProfileStore.defaultProfileID)
        }
        let returning = try launch(first)
        XCTAssertEqual(returning.activeProfileID, viewerID)
        XCTAssertEqual(NavigationStyleSettingsStore(defaults: first, namespace: returning.activeNamespace).load(), .tabBar)
        XCTAssertEqual(NavigationLibraryLayoutStore(defaults: first, namespace: returning.activeNamespace).load(), .default)
        XCTAssertEqual(NavigationLibraryLayoutStore(defaults: first).load(), primary)
    }

    func testInterfaceRetryAndSyncedResetWinOverStaleAppleTVDefaults() throws {
        let household = InMemorySecureStoringDouble()
        let first = makeDefaults()
        let second = makeDefaults()
        let visibility = HomeLibraryVisibilityStore(defaults: first)
        visibility.save(.init(disabledKeys: ["server:old"]))
        do {
            let profiles = try ProfilesModel(preparingForLaunch: ProfileStore(defaults: first, secureStore: household))
            household.failWrites = true
            visibility.save(.init(disabledKeys: ["server:new"]))
            XCTAssertNil(profiles.activeNamespace)
        }
        household.failWrites = false
        _ = try ProfilesModel(preparingForLaunch: ProfileStore(defaults: first, secureStore: household))
        XCTAssertEqual(visibility.load().disabledKeys, ["server:new"])
        do {
            let profiles = try ProfilesModel(preparingForLaunch: ProfileStore(defaults: second, secureStore: household))
            XCTAssertEqual(HomeLibraryVisibilityStore(defaults: second).load().disabledKeys, ["server:new"])
            ProfileSettingsTransfer.removeOne(baseKey: "com.plozz.homeLibraryVisibility", namespace: nil, defaults: second)
            XCTAssertNil(profiles.activeNamespace)
        }
        _ = try ProfilesModel(preparingForLaunch: ProfileStore(defaults: first, secureStore: household))
        XCTAssertEqual(visibility.load(), .default)
    }

    func testInterfaceUsesProfileIDWhenBareNamespaceOwnershipDiffers() throws {
        let household = InMemorySecureStoringDouble()
        let first = makeDefaults()
        let second = makeDefaults()
        let layout = NavigationLibraryLayout(order: [NavigationLibraryLayout.searchKey])
        do {
            let profiles = try ProfilesModel(preparingForLaunch: ProfileStore(defaults: first, secureStore: household))
            let survivor = profiles.add(name: "Survivor")
            NavigationLibraryLayoutStore(defaults: first).save(.init(hiddenKeys: [NavigationLibraryLayout.musicKey]))
            NavigationLibraryLayoutStore(defaults: first, namespace: survivor.id).save(layout)
            profiles.remove(ProfileStore.defaultProfileID)
            XCTAssertEqual(profiles.activeNamespace, survivor.id)
        }
        let other = try ProfilesModel(preparingForLaunch: ProfileStore(defaults: second, secureStore: household))
        XCTAssertNil(other.activeNamespace)
        XCTAssertEqual(NavigationLibraryLayoutStore(defaults: second).load(), layout)
        try other.resetToPristineDefaultAfterSyncErasure()
        XCTAssertNil(household.string(for: TVProfileInterfaceStore.storageKey))
        XCTAssertEqual(NavigationLibraryLayoutStore(defaults: second).load(), .default)
        let returning = try ProfilesModel(preparingForLaunch: ProfileStore(defaults: first, secureStore: household))
        XCTAssertEqual(NavigationLibraryLayoutStore(defaults: first, namespace: returning.activeNamespace).load(), .default)
        XCTAssertNil(household.string(for: TVProfileInterfaceStore.storageKey))
    }

    func testUnreadableInterfaceDoesNotBlockProfileEntryOrOverwriteEitherCopy() throws {
        let household = InMemorySecureStoringDouble()
        let local = makeDefaults()
        try household.setString("invalid", for: TVProfileInterfaceStore.storageKey)
        let visibility = HomeLibraryVisibilityStore(defaults: local)
        visibility.save(.init(disabledKeys: ["server:movies"]))
        let profiles = try ProfilesModel(preparingForLaunch: ProfileStore(defaults: local, secureStore: household))
        XCTAssertEqual(visibility.load().disabledKeys, ["server:movies"])
        profiles.select(profiles.activeProfileID)
        XCTAssertEqual(household.string(for: TVProfileInterfaceStore.storageKey), "invalid")
    }
    #endif

    func testRetryAfterAnotherModelFinishesCutoverUsesDurableViewerSelections() throws {
        let store = ProfileStore(defaults: makeDefaults())
        let viewer = Profile(name: "Existing")
        let removed = Profile(name: "Removed")
        store.saveProfiles([viewer, removed])
        store.setActiveAccountIDs(["old"], forProfile: removed.id)
        let waiting = ProfilesModel(store: store)
        XCTAssertThrowsError(try waiting.prepareSourceMemberships { throw CocoaError(.fileReadUnknown) })

        let writer = ProfilesModel(store: store)
        try writer.prepareSourceMemberships { (["plex"], []) }
        writer.clearActiveAccountIDs(for: removed.id)
        try waiting.prepareSourceMemberships { XCTFail("Must not inherit again"); return (["different"], []) }
        XCTAssertEqual(waiting.storedActiveAccountIDs(for: viewer.id), ["plex"])
        XCTAssertNil(waiting.storedActiveAccountIDs(for: removed.id))
        XCTAssertEqual(try waiting.confirmedAccountMemberships(), [viewer.id: ["plex"]])
        XCTAssertEqual(waiting.captureAccountMembership(for: viewer.id, fallback: nil), CanonicalJSON.encode(["plex"]))
        XCTAssertNil(waiting.captureAccountMembership(for: removed.id, fallback: nil))
    }

    func testAdoptingCompletedCutoverCannotRestoreAGrantPendingRemoval() throws {
        let secure = InMemorySecureStoringDouble()
        let store = ProfileStore(defaults: makeDefaults(), secureStore: secure)
        let waiting = ProfilesModel(store: store, defaultActiveAccountIDs: ["plex"])
        let id = waiting.activeProfileID
        let writer = ProfilesModel(store: store)
        secure.failWrites = true
        waiting.setActiveAccountIDs([], for: id)
        secure.failWrites = false
        try writer.prepareSourceMemberships { (["plex"], []) }
        try waiting.prepareSourceMemberships { XCTFail("Already converted"); return ([], []) }
        XCTAssertEqual(waiting.unconfirmedAccountSelectionProfileIDs, [id])
        XCTAssertEqual(waiting.storedActiveAccountIDs(for: id), [])
        XCTAssertNil(waiting.captureAccountMembership(for: id, fallback: nil))
        writer.setActiveAccountIDs([], for: id)
        XCTAssertTrue(waiting.retryUnconfirmedAccountSelections())
        XCTAssertEqual(waiting.captureAccountMembership(for: id, fallback: nil), CanonicalJSON.encode([String]()))
    }

    func testInterruptedCutoverDoesNotSyncAnUnmigratedSelectionAsADeletion() throws {
        let secure = InMemorySecureStoringDouble()
        let store = ProfileStore(defaults: makeDefaults(), secureStore: secure)
        let viewer = Profile(name: "Existing")
        let optedOut = Profile(name: "Opted out")
        store.saveProfiles([viewer, optedOut])
        let model = ProfilesModel(store: store)
        secure.unreadableMembershipIDs = [viewer.id]
        XCTAssertThrowsError(try model.prepareSourceMemberships { (["plex"], []) })
        secure.unreadableMembershipIDs = []

        let membership = SyncRecordKey(kind: .membership, id: viewer.id).recordName
        let profile = SyncRecordKey(kind: .profile, id: viewer.id).recordName
        let bytes = try XCTUnwrap(CanonicalJSON.encode(["plex"]))
        let profileBytes = try XCTUnwrap(CanonicalJSON.encode(ProfileSyncDTO(profile: viewer)))
        var ledger = SyncLedger()
        _ = ledger.applyFetched(saved: [
            .init(recordName: membership, value: bytes, editedAt: 1, systemFields: Data()),
            .init(recordName: profile, value: profileBytes, editedAt: 1, systemFields: Data())
        ], deleted: [], now: 1)
        var capture = [profile: profileBytes]
        capture[membership] = model.captureAccountMembership(for: viewer.id, fallback: ledger.syncedValues()[membership])
        let plan = ledger.reconcileLocal(desired: capture, now: 2)
        XCTAssertTrue(plan.deletes.isEmpty)
        XCTAssertTrue(plan.uploads.isEmpty)
        XCTAssertEqual(capture[membership], bytes)
        XCTAssertTrue(model.activeAccountIDs(for: viewer.id).isEmpty)

        store.setActiveAccountIDs([], forProfile: optedOut.id)
        XCTAssertEqual(model.captureAccountMembership(for: optedOut.id, fallback: bytes), CanonicalJSON.encode([String]()))
        try model.prepareSourceMemberships { XCTFail("Must use the frozen plan"); return ([], []) }
        XCTAssertEqual(model.storedActiveAccountIDs(for: viewer.id), ["plex"])
        XCTAssertEqual(model.storedActiveAccountIDs(for: optedOut.id), [])
    }

    func testInterruptedCutoverFreezesLegacyScopeAndPreservesExplicitAndAbsentIDs() throws {
        let secure = InMemorySecureStoringDouble()
        let store = ProfileStore(defaults: makeDefaults(), secureStore: secure)
        let legacy = Profile(id: ProfileStore.defaultProfileID, name: "Original")
        let explicit = Profile(name: "Explicit")
        let cleared = Profile(name: "Cleared")
        store.saveProfiles([legacy, explicit, cleared])
        store.setActiveAccountIDs(["absent"], forProfile: explicit.id)
        let model = ProfilesModel(store: store)
        secure.unreadableMembershipIDs = [explicit.id]
        XCTAssertThrowsError(try model.prepareSourceMemberships { (["old"], []) })
        let added = model.add(name: "New")
        model.clearActiveAccountIDs(for: cleared.id)
        let fallback = try XCTUnwrap(CanonicalJSON.encode(["old"]))
        XCTAssertNil(model.captureAccountMembership(for: cleared.id, fallback: fallback))
        XCTAssertEqual(model.captureAccountMembership(for: added.id, fallback: fallback), CanonicalJSON.encode([String]()))
        secure.unreadableMembershipIDs = []
        let resumed = ProfilesModel(store: store)
        try resumed.prepareSourceMemberships { XCTFail("Must use the frozen snapshot"); return (["old", "new"], []) }
        XCTAssertEqual(try resumed.confirmedSourceMembership(for: legacy.id), ["old"])
        XCTAssertEqual(try resumed.confirmedSourceMembership(for: explicit.id), ["absent"])
        XCTAssertEqual(try resumed.confirmedSourceMembership(for: cleared.id), [])
        XCTAssertEqual(try resumed.confirmedSourceMembership(for: added.id), [])
        try resumed.addSourceMemberships(["new"], for: explicit.id)
        XCTAssertEqual(try resumed.confirmedSourceMembership(for: explicit.id), ["absent", "new"])
        XCTAssertEqual(try resumed.confirmedSourceMembership(for: legacy.id), ["old"])
        XCTAssertEqual(try resumed.confirmedSourceMembership(for: added.id), [])
        XCTAssertTrue(resumed.legacyPlaylistRecoveryIDs.isEmpty)
    }

    func testLegacyPlaylistRecoveryRequiresSingleExistingProfileAndExplicitConfirmation() throws {
        for multiple in [false, true] {
            let store = ProfileStore(defaults: makeDefaults())
            let model = ProfilesModel(store: store, defaultActiveAccountIDs: ["kept"])
            if multiple { _ = model.add(name: "Other") }
            try model.prepareSourceMemberships { (["kept", "playlist"], ["kept", "playlist", "inactive"]) }
            let id = model.activeProfileID
            XCTAssertEqual(try model.confirmedSourceMembership(for: id), ["kept"])
            if multiple {
                XCTAssertTrue(model.legacyPlaylistRecoveryIDs.isEmpty)
                XCTAssertThrowsError(try model.restoreLegacyPlaylistMembership("playlist", for: id))
            } else {
                XCTAssertEqual(model.legacyPlaylistRecoveryIDs, ["playlist"])
                XCTAssertThrowsError(try model.restoreLegacyPlaylistMembership("inactive", for: id))
                try model.restoreLegacyPlaylistMembership("playlist", for: id)
                XCTAssertEqual(try model.confirmedSourceMembership(for: id), ["kept", "playlist"])
                try model.updateSourceMemberships(adding: [], removing: ["playlist"], for: id)
                XCTAssertThrowsError(try model.restoreLegacyPlaylistMembership("playlist", for: id))
            }
        }
    }

    func testSyncErasureReportsSecureStoreFailureWithoutPretendingProfilesWereReset() throws {
        let suite = "ProfileErasure.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secure = InMemorySecureStoringDouble()
        let model = ProfilesModel(store: ProfileStore(defaults: defaults, secureStore: secure))
        model.seedDefaultProfileIdentity(name: "Original", avatarImageURL: nil)
        let before = model.profiles
        secure.failRemovals = true
        XCTAssertThrowsError(try model.resetToPristineDefaultAfterSyncErasure())
        XCTAssertEqual(model.profiles, before)
        secure.failRemovals = false
        try model.resetToPristineDefaultAfterSyncErasure()
        XCTAssertEqual(model.profiles.count, 1)
        XCTAssertEqual(model.profiles.first?.name, "Me")
        let reloaded = ProfilesModel(store: ProfileStore(defaults: defaults, secureStore: secure))
        XCTAssertEqual(reloaded.profiles, model.profiles)
    }

    func testReadbackFailureDeniesFallbackWithoutRenderingReadsAndRecovers() throws {
        let secure = InMemorySecureStoringDouble()
        let store = ProfileStore(defaults: makeDefaults(), secureStore: secure)
        let model = ProfilesModel(store: store, defaultActiveAccountIDs: ["account"])
        let id = model.activeProfileID
        secure.failNextMembershipReadback = true
        model.setActiveAccountIDs([], for: id)
        XCTAssertEqual(try store.readActiveAccountIDs(forProfile: id), [])
        XCTAssertEqual(model.unconfirmedAccountSelectionProfileIDs, [id])
        let reads = secure.reads
        for _ in 0..<20 {
            XCTAssertEqual(model.activeAccountIDs(for: id), [])
            XCTAssertEqual(model.storedActiveAccountIDs(for: id), [])
            _ = LiveTVSourceApprovalContext(profiles: model)
        }
        XCTAssertEqual(secure.reads, reads)
        XCTAssertThrowsError(try model.confirmedAccountMemberships())
        XCTAssertTrue(model.retryUnconfirmedAccountSelections())
        XCTAssertTrue(model.unconfirmedAccountSelectionProfileIDs.isEmpty)
        XCTAssertEqual(try model.confirmedAccountMemberships(), [id: []])
        let recoveredReads = secure.reads
        XCTAssertFalse(model.retryUnconfirmedAccountSelections())
        XCTAssertEqual(secure.reads, recoveredReads)
    }

    func testInitialReadFailureDoesNotBecomeInheritedMembership() throws {
        let secure = InMemorySecureStoringDouble()
        let store = ProfileStore(defaults: makeDefaults(), secureStore: secure)
        store.migrateLegacyIfNeeded(defaultName: "Profile", defaultActiveAccountIDs: ["selected"])
        secure.unreadableMembershipIDs = [ProfileStore.defaultProfileID]
        let model = ProfilesModel(store: store)
        let id = model.activeProfileID
        XCTAssertEqual(model.activeAccountIDs(for: id), [])
        XCTAssertFalse(model.retryUnconfirmedAccountSelections())
        secure.unreadableMembershipIDs = []
        XCTAssertTrue(model.retryUnconfirmedAccountSelections())
        XCTAssertEqual(model.storedActiveAccountIDs(for: id), ["selected"])
        XCTAssertEqual(try model.confirmedAccountMemberships(), [id: ["selected"]])
    }

    func testBulkRefreshFailurePreservesCloudBytesAndOtherProfiles() throws {
        let secure = InMemorySecureStoringDouble()
        let store = ProfileStore(defaults: makeDefaults(), secureStore: secure)
        let model = ProfilesModel(store: store, defaultActiveAccountIDs: ["first"])
        let id = model.activeProfileID
        let other = model.add(name: "Other", activeAccountIDs: ["second"])
        let fallback = Data("[ \"first\" ]".utf8)
        secure.unreadableMembershipIDs = [id]
        model.importProfiles([model.activeProfile])
        XCTAssertEqual(model.unconfirmedAccountSelectionProfileIDs, [id])
        XCTAssertEqual(model.activeAccountIDs(for: id), [])
        XCTAssertEqual(model.storedActiveAccountIDs(for: other.id), ["second"])
        XCTAssertEqual(model.captureAccountMembership(for: id, fallback: fallback), fallback)
        XCTAssertNil(model.captureAccountMembership(for: id, fallback: nil))
        XCTAssertEqual(
            model.captureAccountMembership(for: other.id, fallback: fallback),
            CanonicalJSON.encode(["second"])
        )
        XCTAssertThrowsError(try model.confirmedAccountMemberships())
        secure.unreadableMembershipIDs = []
        XCTAssertTrue(model.retryUnconfirmedAccountSelections())
        XCTAssertEqual(model.captureAccountMembership(for: id, fallback: fallback), CanonicalJSON.encode(["first"]))
        model.clearActiveAccountIDs(for: id)
        XCTAssertNil(model.captureAccountMembership(for: id, fallback: fallback))
    }

    func testClearReadbackFailureNeverInherits() {
        let secure = InMemorySecureStoringDouble()
        let store = ProfileStore(defaults: makeDefaults(), secureStore: secure)
        let model = ProfilesModel(store: store, defaultActiveAccountIDs: ["selected"])
        let id = model.activeProfileID
        secure.membershipReadsToFail = 1
        model.clearActiveAccountIDs(for: id)
        XCTAssertEqual(model.activeAccountIDs(for: id), [])
        XCTAssertTrue(model.retryUnconfirmedAccountSelections())
        XCTAssertNil(model.storedActiveAccountIDs(for: id))
        XCTAssertEqual(model.activeAccountIDs(for: id), [])
    }

    func testRemovingUnreadableProfileDropsItsPendingRecovery() throws {
        let secure = InMemorySecureStoringDouble()
        let model = ProfilesModel(store: ProfileStore(defaults: makeDefaults(), secureStore: secure))
        let other = model.add(name: "Other")
        secure.unreadableMembershipIDs = [other.id]
        model.setActiveAccountIDs(["account"], for: other.id)
        XCTAssertEqual(model.unconfirmedAccountSelectionProfileIDs, [other.id])
        model.remove(other.id)
        XCTAssertTrue(model.unconfirmedAccountSelectionProfileIDs.isEmpty)
        XCTAssertFalse(model.retryUnconfirmedAccountSelections())
        XCTAssertNil(model.captureAccountMembership(for: other.id, fallback: Data("[]".utf8)))
        XCTAssertTrue(try model.confirmedAccountMemberships().isEmpty)
    }

    func testAccountSelectionAndApprovalRenderingDoNotReadTheSecureStore() {
        let secure = InMemorySecureStoringDouble()
        let model = ProfilesModel(
            store: ProfileStore(defaults: makeDefaults(), secureStore: secure),
            defaultActiveAccountIDs: ["account"]
        )
        let reads = secure.reads
        for _ in 0..<20 {
            XCTAssertEqual(model.activeAccountIDs(for: model.activeProfileID), ["account"])
            XCTAssertEqual(model.storedActiveAccountIDs(for: model.activeProfileID), ["account"])
            _ = LiveTVSourceApprovalContext(profiles: model)
        }
        XCTAssertEqual(secure.reads, reads)

        model.setActiveAccountIDs([], for: model.activeProfileID)
        XCTAssertEqual(model.storedActiveAccountIDs(for: model.activeProfileID), [])
        model.clearActiveAccountIDs(for: model.activeProfileID)
        XCTAssertNil(model.storedActiveAccountIDs(for: model.activeProfileID))
        XCTAssertEqual(model.activeAccountIDs(for: model.activeProfileID), [])
    }

    func testFailedMembershipWritesDenyAccessUntilTheRequestedSelectionIsConfirmed() {
        let secure = InMemorySecureStoringDouble()
        let model = ProfilesModel(
            store: ProfileStore(defaults: makeDefaults(), secureStore: secure),
            defaultActiveAccountIDs: ["account"]
        )
        secure.failWrites = true
        model.setActiveAccountIDs(["unsaved"], for: model.activeProfileID)
        XCTAssertEqual(model.storedActiveAccountIDs(for: model.activeProfileID), [])
        XCTAssertFalse(model.retryUnconfirmedAccountSelections())
        XCTAssertThrowsError(try model.confirmedSourceMembership(for: model.activeProfileID))
        secure.failWrites = false
        model.setActiveAccountIDs(["unsaved"], for: model.activeProfileID)
        XCTAssertEqual(model.storedActiveAccountIDs(for: model.activeProfileID), ["unsaved"])
    }

    func testNewAndImportedProfileSelectionsSurviveModelSnapshots() {
        let store = ProfileStore(defaults: makeDefaults())
        let model = ProfilesModel(store: store)
        let added = model.add(name: "Added", activeAccountIDs: ["added-account"])
        XCTAssertEqual(model.storedActiveAccountIDs(for: added.id), ["added-account"])
        let imported = Profile(name: "Imported")
        store.setActiveAccountIDs([], forProfile: imported.id)
        model.importProfiles([imported])
        XCTAssertEqual(model.storedActiveAccountIDs(for: imported.id), [])
        model.remove(imported.id)
        XCTAssertNil(model.storedActiveAccountIDs(for: imported.id))
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "ProfilesModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testBootstrapsDefaultProfileActiveWithNilNamespace() {
        let model = ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        XCTAssertEqual(model.profiles.count, 1)
        XCTAssertTrue(model.isDefault(model.activeProfile))
        // The default profile must reuse the legacy (un-suffixed) settings keys.
        XCTAssertNil(model.activeNamespace)
    }

    func testAddSelectAndNamespaceForExtraProfile() {
        let model = ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        let kid = model.add(name: "Kid")
        XCTAssertEqual(model.profiles.count, 2)
        // Not auto-selected.
        XCTAssertTrue(model.isDefault(model.activeProfile))
        model.select(kid.id)
        XCTAssertEqual(model.activeProfile.id, kid.id)
        XCTAssertFalse(model.isDefault(model.activeProfile))
        // A non-default profile namespaces by its id so its settings are isolated.
        XCTAssertEqual(model.activeNamespace, kid.id)
    }

    func testRemoveActiveProfileFallsBackToDefault() {
        let model = ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        let kid = model.add(name: "Kid")
        model.select(kid.id)
        model.remove(kid.id)
        XCTAssertEqual(model.profiles.count, 1)
        XCTAssertTrue(model.isDefault(model.activeProfile))
    }

    func testDefaultProfileCannotBeRemoved() {
        let model = ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        let defaultID = model.activeProfile.id
        model.remove(defaultID)
        XCTAssertEqual(model.profiles.count, 1)
    }

    func testUnsetSelectionNeverFollowsALiveHouseholdSet() {
        let model = ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        let id = model.activeProfile.id
        XCTAssertEqual(model.activeAccountIDs(for: id), [])
        model.setActiveAccountIDs(["only"], for: id)
        XCTAssertEqual(model.activeAccountIDs(for: id), ["only"])
    }

    /// `storedActiveAccountIDs` must preserve the difference between "never
    /// chose" (`nil`) and "chose to watch nothing" (`[]`). AppState's
    /// `reloadAccounts()` relies on this so that turning the last server off
    /// on Settings → Your Servers & Libraries actually sticks instead of
    /// snapping back on.
    func testStoredActiveAccountIDsDistinguishesUnsetFromExplicitlyEmpty() {
        let model = ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        let id = model.activeProfile.id
        // Never chose → nil (the legacy migration distinguishes this from []).
        XCTAssertNil(model.storedActiveAccountIDs(for: id))
        // Explicitly turned everything off → an empty array, NOT nil.
        model.setActiveAccountIDs([], for: id)
        XCTAssertEqual(model.storedActiveAccountIDs(for: id), [])
        // A real selection round-trips too.
        model.setActiveAccountIDs(["s1"], for: id)
        XCTAssertEqual(model.storedActiveAccountIDs(for: id), ["s1"])
    }

    func testHasRememberedSelectionTracksAnExplicitPick() {
        let defaults = makeDefaults()
        // Fresh household: a default profile exists but no system user has picked.
        let model = ProfilesModel(store: ProfileStore(defaults: defaults))
        XCTAssertFalse(model.hasRememberedSelection)
        let kid = model.add(name: "Kid")
        model.select(kid.id)
        XCTAssertTrue(model.hasRememberedSelection)
        // The pick is persisted, so a relaunch (new model over same store) remembers it.
        let relaunched = ProfilesModel(store: ProfileStore(defaults: defaults))
        XCTAssertTrue(relaunched.hasRememberedSelection)
        XCTAssertEqual(relaunched.activeProfile.id, kid.id)
    }

    func testDefaultedSelectionIsNotRemembered() {
        let defaults = makeDefaults()
        // Relaunching must not turn the fallback into a stored selection.
        _ = ProfilesModel(store: ProfileStore(defaults: defaults))
        let relaunched = ProfilesModel(store: ProfileStore(defaults: defaults))
        XCTAssertFalse(relaunched.hasRememberedSelection)
    }

    func testDebugResetRemovesRetiredStartupPickerPreference() {
        let defaults = makeDefaults()
        let key = "com.plozz.profiles.askOnStartup"
        defaults.set(Data("false".utf8), forKey: key)
        let store = ProfileStore(defaults: defaults)
        store.resetForDebugging()
        XCTAssertNil(defaults.object(forKey: key))
    }

    // MARK: Plex Home user mapping

    func testAddPersistsPlexHomeUserFields() {
        let defaults = makeDefaults()
        let model = ProfilesModel(store: ProfileStore(defaults: defaults))
        let kid = model.add(
            name: "Kiddo",
            linkedAccountID: "acct-1",
            plexHomeUserID: "kid-uuid",
            plexHomeUserName: "Kiddo",
            plexHomeUserAccountID: "acct-1",
            plexHomeUserRequiresPIN: true
        )
        XCTAssertEqual(kid.plexHomeUserID, "kid-uuid")
        XCTAssertEqual(kid.plexHomeUserAccountID, "acct-1")
        XCTAssertEqual(kid.plexHomeUserRequiresPIN, true)
        // Survives a relaunch (re-decoded from the same store).
        let relaunched = ProfilesModel(store: ProfileStore(defaults: defaults))
        let stored = relaunched.profiles.first { $0.id == kid.id }
        XCTAssertEqual(stored?.plexHomeUserID, "kid-uuid")
        XCTAssertEqual(stored?.plexHomeUserName, "Kiddo")
        XCTAssertEqual(stored?.plexHomeUserRequiresPIN, true)
    }

    func testLegacyProfileJSONDecodesWithNilPlexFields() throws {
        // A profile persisted before Phase 2 has no Plex keys; decoding must
        // default them to nil rather than fail.
        let legacy = #"""
        {"id":"p1","name":"Me","avatarSymbol":"person.fill","colorIndex":0,"createdAt":0}
        """#
        let profile = try JSONDecoder().decode(Profile.self, from: Data(legacy.utf8))
        XCTAssertEqual(profile.name, "Me")
        XCTAssertNil(profile.plexHomeUserID)
        XCTAssertNil(profile.plexHomeUserName)
        XCTAssertNil(profile.plexHomeUserAccountID)
        XCTAssertNil(profile.plexHomeUserRequiresPIN)
        XCTAssertNil(profile.plexHomeUserBindings)
    }

    // MARK: Per-account Plex Home-user bindings

    func testHomeUserBindingFallsBackToLegacyFields() {
        // A profile encoded before per-account bindings shipped exposes its
        // single legacy mapping through the new helper.
        let profile = Profile(
            name: "Me",
            plexHomeUserID: "kid-uuid",
            plexHomeUserName: "Kiddo",
            plexHomeUserAccountID: "acct-1",
            plexHomeUserRequiresPIN: true,
            plexHomeUserAvatarURL: "https://plex.tv/u/k.png"
        )
        let binding = profile.homeUserBinding(forPlexAccount: "acct-1")
        XCTAssertEqual(binding?.homeUserID, "kid-uuid")
        XCTAssertEqual(binding?.name, "Kiddo")
        XCTAssertEqual(binding?.requiresPIN, true)
        XCTAssertEqual(binding?.avatarURL, "https://plex.tv/u/k.png")
        // A different Plex account on the same profile must NOT inherit it.
        XCTAssertNil(profile.homeUserBinding(forPlexAccount: "acct-2"))
    }

    func testSettingBindingsForTwoPlexAccountsKeepsBothDistinct() {
        var profile = Profile(name: "Me")
        let a = PlexHomeUserBinding(homeUserID: "uid-a", name: "A", requiresPIN: false)
        let b = PlexHomeUserBinding(homeUserID: "uid-b", name: "B", requiresPIN: true)
        profile = profile.settingHomeUserBinding(a, forPlexAccount: "acct-A")
        profile = profile.settingHomeUserBinding(b, forPlexAccount: "acct-B")
        XCTAssertEqual(profile.plexHomeUserBindings?.count, 2)
        XCTAssertEqual(profile.homeUserBinding(forPlexAccount: "acct-A")?.homeUserID, "uid-a")
        XCTAssertEqual(profile.homeUserBinding(forPlexAccount: "acct-B")?.homeUserID, "uid-b")
        // Round-trip through Codable.
        let data = try! JSONEncoder().encode(profile)
        let decoded = try! JSONDecoder().decode(Profile.self, from: data)
        XCTAssertEqual(decoded.homeUserBinding(forPlexAccount: "acct-A")?.homeUserID, "uid-a")
        XCTAssertEqual(decoded.homeUserBinding(forPlexAccount: "acct-B")?.homeUserID, "uid-b")
    }

    func testClearingOneBindingKeepsOthers() {
        var profile = Profile(name: "Me")
        profile = profile.settingHomeUserBinding(
            PlexHomeUserBinding(homeUserID: "uid-a", name: "A"),
            forPlexAccount: "acct-A"
        )
        profile = profile.settingHomeUserBinding(
            PlexHomeUserBinding(homeUserID: "uid-b", name: "B"),
            forPlexAccount: "acct-B"
        )
        profile = profile.settingHomeUserBinding(nil, forPlexAccount: "acct-A")
        XCTAssertNil(profile.homeUserBinding(forPlexAccount: "acct-A"))
        XCTAssertEqual(profile.homeUserBinding(forPlexAccount: "acct-B")?.homeUserID, "uid-b")
    }

    func testSettingBindingMigratesLegacySingleMapping() {
        // Profile starts with only the legacy fields set (as if loaded from
        // an older persisted blob); adding a binding for a NEW account must
        // preserve the legacy account's mapping in the new dict.
        var profile = Profile(
            name: "Me",
            plexHomeUserID: "legacy-uid",
            plexHomeUserName: "Legacy",
            plexHomeUserAccountID: "acct-legacy",
            plexHomeUserRequiresPIN: false
        )
        profile = profile.settingHomeUserBinding(
            PlexHomeUserBinding(homeUserID: "new-uid", name: "New"),
            forPlexAccount: "acct-new"
        )
        XCTAssertEqual(profile.homeUserBinding(forPlexAccount: "acct-legacy")?.homeUserID, "legacy-uid")
        XCTAssertEqual(profile.homeUserBinding(forPlexAccount: "acct-new")?.homeUserID, "new-uid")
    }
}

/// Verifies the per-profile namespacing of the settings stores, including the
/// crucial zero-migration guarantee: `namespace: nil` reads/writes the *legacy*
/// keys, so an upgrading install keeps its existing settings.
final class SettingsNamespaceTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "SettingsNamespaceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testNilNamespaceUsesLegacyThemeKey() {
        let defaults = makeDefaults()
        // Seed the legacy key directly, as an existing install would have.
        defaults.set(AppTheme.pureBlack.rawValue, forKey: "com.plozz.appTheme")
        XCTAssertEqual(ThemeSettingsStore(defaults: defaults, namespace: nil).load(), .pureBlack)
    }

    /// End-to-end zero-migration proof: an existing install's settings (written
    /// under the legacy un-suffixed keys) must be read by the *active default
    /// profile* after the profile system bootstraps. This ties the bootstrapped
    /// default profile's `activeNamespace` to the legacy keys explicitly.
    @MainActor
    func testDefaultProfileReadsPreExistingLegacyKeys() {
        let defaults = makeDefaults()
        // Seed several legacy keys as a pre-profiles install would have.
        defaults.set(AppTheme.pureBlack.rawValue, forKey: "com.plozz.appTheme")
        var spoilerOff = SpoilerSettings.default
        spoilerOff.isEnabled = false
        SpoilerSettingsStore(defaults: defaults, namespace: nil).save(spoilerOff)

        // Bootstrap the profile system over the same defaults (init migrates).
        let model = ProfilesModel(store: ProfileStore(defaults: defaults))

        // The active (default) profile must resolve to the legacy nil namespace.
        XCTAssertNil(model.activeNamespace)

        // Settings stores built from that namespace read the pre-existing values.
        let ns = model.activeNamespace
        XCTAssertEqual(ThemeSettingsStore(defaults: defaults, namespace: ns).load(), .pureBlack)
        XCTAssertFalse(SpoilerSettingsStore(defaults: defaults, namespace: ns).load().isEnabled)
    }

    func testDistinctNamespacesAreIsolated() {
        let defaults = makeDefaults()
        let a = ThemeSettingsStore(defaults: defaults, namespace: "p1")
        let b = ThemeSettingsStore(defaults: defaults, namespace: "p2")
        a.save(.pureBlack)
        b.save(.light)
        XCTAssertEqual(ThemeSettingsStore(defaults: defaults, namespace: "p1").load(), .pureBlack)
        XCTAssertEqual(ThemeSettingsStore(defaults: defaults, namespace: "p2").load(), .light)
        // The default (nil) namespace is independent of both.
        XCTAssertEqual(ThemeSettingsStore(defaults: defaults, namespace: nil).load(), .default)
    }

    func testSpoilerAndDiagnosticsNamespaceIsolation() {
        let defaults = makeDefaults()
        let spoilerDefault = SpoilerSettingsStore(defaults: defaults, namespace: nil)
        let spoilerKid = SpoilerSettingsStore(defaults: defaults, namespace: "kid")
        var off = SpoilerSettings.default
        off.isEnabled = false
        spoilerKid.save(off)
        // Mutating the kid profile must not disturb the default profile.
        XCTAssertEqual(spoilerDefault.load(), .default)
        XCTAssertFalse(SpoilerSettingsStore(defaults: defaults, namespace: "kid").load().isEnabled)
    }

    func testScopedKeyHelper() {
        XCTAssertEqual(SettingsKey.scoped("base", namespace: nil), "base")
        XCTAssertEqual(SettingsKey.scoped("base", namespace: ""), "base")
        XCTAssertEqual(SettingsKey.scoped("base", namespace: "abc"), "base.abc")
    }

    // MARK: importProfiles (Sync & Setup transfer)

    @MainActor
    func testImportProfilesOverwritesSharedIdDefaultCosmetics() {
        let model = ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        // The pristine local default profile.
        let localDefault = model.profiles.first { $0.id == ProfileStore.defaultProfileID }
        XCTAssertNotNil(localDefault)

        // An incoming default profile (same shared id) with different cosmetics —
        // e.g. transferred from another device where the user picked a sushi emoji.
        var incoming = Profile(id: ProfileStore.defaultProfileID, name: "Brandon")
        incoming.avatarEmoji = "🍣"
        incoming.colorIndex = 7
        model.importProfiles([incoming])

        let merged = model.profiles.first { $0.id == ProfileStore.defaultProfileID }
        XCTAssertEqual(merged?.avatarEmoji, "🍣", "incoming avatar must overwrite the pristine default")
        XCTAssertEqual(merged?.colorIndex, 7)
        XCTAssertEqual(merged?.name, "Brandon")
        XCTAssertEqual(model.profiles.filter { $0.id == ProfileStore.defaultProfileID }.count, 1,
                       "must not duplicate the default profile")
    }

    @MainActor
    func testImportProfilesDoesNotClobberConfiguredReceiversDefault() {
        let model = ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        // Receiver already finished setup and customized its own default profile.
        model.markFirstRunProfileSetupComplete()
        var localDefault = model.profiles.first { $0.id == ProfileStore.defaultProfileID }!
        localDefault.name = "My Real Profile"
        localDefault.avatarEmoji = "🎬"
        model.update(localDefault)

        // A pairing transfer brings a different default (same shared id).
        var incoming = Profile(id: ProfileStore.defaultProfileID, name: "Someone Else")
        incoming.avatarEmoji = "🍣"
        model.importProfiles([incoming])

        // The receiver's own default is preserved, not overwritten.
        let after = model.profiles.first { $0.id == ProfileStore.defaultProfileID }
        XCTAssertEqual(after?.name, "My Real Profile")
        XCTAssertEqual(after?.avatarEmoji, "🎬")
        XCTAssertEqual(model.profiles.filter { $0.id == ProfileStore.defaultProfileID }.count, 1)
    }
}
