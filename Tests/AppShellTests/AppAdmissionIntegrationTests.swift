import CoreModels
import CoreSecureStore
import FeatureAuth
import FeatureProfiles
import Foundation
import XCTest
@testable import TopShelfKit
@testable import AppRuntime
@testable import AppShell
@testable import FeatureSyncSetup
@testable import FeatureLiveTVCore

private struct OnboardingLibraryProvider: MediaProvider {
    let session: UserSession
    var kind: ProviderKind { .plex }
    func libraries() async throws -> [MediaLibrary] {
        guard session.accessToken == "viewer-server" else { throw AppError.unauthorized }
        return [.init(id: "movies", title: "Movies", kind: .movie)]
    }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        .init(items: [], startIndex: 0, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

@MainActor
final class AppAdmissionIntegrationTests: XCTestCase {
    private struct Harness {
        let state: AppState
        let accounts: AccountStore
        let profiles: ProfilesModel
        let defaults: UserDefaults
    }

    private final class AdmissionMembershipStore: SecureStoring, @unchecked Sendable {
        private let storage = InMemorySecureStore()
        var failMembershipReads = false
        var failMembershipWrites = false
        var failRosterReads = false
        var failRosterWrites = false
        var failLegacyPINReads = false
        var failBestEffortRosterReads = false

        func setString(_ value: String, for key: String) throws {
            if failMembershipWrites, key.hasPrefix("com.plozz.profile.activeAccounts.") {
                throw CocoaError(.fileWriteUnknown)
            }
            if failRosterWrites, key == "com.plozz.profiles.v1" { throw CocoaError(.fileWriteUnknown) }
            try storage.setString(value, for: key)
        }
        func string(for key: String) -> String? {
            if failBestEffortRosterReads, key == "com.plozz.profiles.v1" { return nil }
            return try? readString(for: key)
        }
        func readString(for key: String) throws -> String? {
            if failLegacyPINReads, key == "com.plozz.profiles.parentalPIN" { throw CocoaError(.fileReadUnknown) }
            if failRosterReads, key == "com.plozz.profiles.v1" { throw CocoaError(.fileReadUnknown) }
            if failMembershipReads, key.hasPrefix("com.plozz.profile.activeAccounts.") {
                throw CocoaError(.fileReadUnknown)
            }
            return try storage.readString(for: key)
        }
        func removeValue(for key: String) throws { try storage.removeValue(for: key) }
    }

    private func makeHarness(
        standalone: Bool = false,
        profileSetupComplete: Bool = false,
        withAccount: Bool = false,
        accountProvider: ProviderKind = .jellyfin,
        profileSecrets: (any SecureStoring)? = nil
    ) throws -> Harness {
        let suite = "AppAdmissionIntegrationTests.\(UUID().uuidString)"
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        let defaults = UserDefaults(suiteName: suite)!
        let secrets = InMemorySecureStore()
        let accounts = AccountStore(
            secureStore: secrets, mediaCredentialVault: MediaCredentialVault(secureStore: secrets),
            credentialJournal: try CredentialMutationJournal(
                store: DurableLocalStateStore(secureStore: InMemorySecureStore())
            )
        )
        if withAccount {
            try accounts.add(Account(
                id: "media-account",
                server: MediaServer(
                    id: "server",
                    name: "Server",
                    baseURL: URL(string: accountProvider == .mediaShare
                        ? "smb://server.example/media" : "https://server.example")!,
                    provider: accountProvider
                ),
                userID: "viewer",
                userName: "Viewer",
                deviceID: "device"
            ), token: "test-token")
        }
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults, secureStore: profileSecrets))
        if profileSetupComplete { profiles.markFirstRunProfileSetupComplete() }
        let admission = AppAdmissionStore(defaults: defaults)
        if standalone { admission.recordStandaloneChoice() }
        let state = AppState(
            accountStore: accounts,
            registry: ProviderRegistry(),
            profilesModel: profiles,
            homeLibraryVisibilityModel: HomeLibraryVisibilityModel(
                store: HomeLibraryVisibilityStore(defaults: defaults)
            ),
            navigationStyleModel: NavigationStyleSettingsModel(
                store: NavigationStyleSettingsStore(defaults: defaults),
                layoutStore: NavigationLibraryLayoutStore(defaults: defaults)
            ),
            appAdmissionStore: admission, setupCheckpoints: .init(defaults: defaults)
        )
        return Harness(state: state, accounts: accounts, profiles: profiles, defaults: defaults)
    }

    func testFreshZeroAccountInstallStillOnboards() throws {
        let harness = try makeHarness()
        harness.state.bootstrap()
        XCTAssertFalse(harness.state.canEnterApp)
        XCTAssertFalse(harness.state.pendingStandaloneLiveTVEntry)
        XCTAssertEqual(harness.state.state, .onboarding(.selectingServer, canReturnToApp: false))
        XCTAssertEqual(harness.profiles.activeProfile.name, "Me")
    }

    func testSourceBackEditsSameProfileAndCloseResumesWithoutInheritingSources() throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        let app = harness.state
        app.bootstrap()
        let viewer = app.createProfileForSetup(.init(id: nil, name: "Viewer", avatarSymbol: "person", colorIndex: 0), isKids: false)
        XCTAssertEqual(app.state, .onboarding(.selectingServer, canReturnToApp: true))
        XCTAssertEqual(app.accountsProviders.navigationAccounts, [])
        let generation = harness.profiles.selectionGeneration
        XCTAssertFalse(app.canSkipFirstProfileSource(generation: generation))
        app.skipFirstProfileSource(generation: generation)
        XCTAssertEqual(app.state, .onboarding(.selectingServer, canReturnToApp: true))
        app.cancelAuthentication()
        XCTAssertEqual(app.state, .ready)
        XCTAssertEqual(app.profileFlow.setupStep, .details)
        XCTAssertEqual(harness.profiles.activeProfileID, viewer.id)
        XCTAssertEqual(harness.profiles.activeProfile.name, viewer.name)
        let detailsVisit = app.profileFlow.setupVisit
        let draft = ProfileDraft(id: viewer.id, name: "Renamed", avatarSymbol: "star", colorIndex: 3,
                                 activeAccountIDs: ["media-account"], avatarEmoji: "⭐️")
        app.saveSetupDetails(draft, for: viewer.id, visit: detailsVisit)
        XCTAssertEqual(harness.profiles.profiles.count, 2)
        XCTAssertEqual(harness.profiles.activeProfileID, viewer.id)
        XCTAssertEqual(harness.profiles.activeProfile.avatarEmoji, "⭐️")
        XCTAssertEqual(harness.profiles.activeProfile.colorIndex, 3)
        XCTAssertEqual(harness.profiles.activeProfile.name, "Renamed")
        XCTAssertTrue(app.accountsProviders.navigationAccounts.isEmpty)
        app.closeProfileSetup(for: viewer.id, visit: detailsVisit)
        XCTAssertFalse(app.profileFlow.isChoosingProfile, "A dismissed details page cannot close its successor.")
        app.closeProfileSetup(for: viewer.id, visit: app.profileFlow.setupVisit)
        XCTAssertTrue(app.profileFlow.isChoosingProfile)
        XCTAssertNil(app.profileFlow.pendingSetupProfile)
        app.profileFlow.selectProfileFromPicker(to: viewer.id)
        app.beginFirstProfileSourceIfNeeded(for: viewer.id)
        XCTAssertTrue(app.isConnectingFirstProfileSource)
        XCTAssertTrue(harness.profiles.activeProfile.needsSetup)
    }

    func testStandaloneProfileCanPauseAndThenExplicitlyContinueWithoutASource() throws {
        let harness = try makeHarness(standalone: true, profileSetupComplete: true)
        let app = harness.state
        app.bootstrap()
        let viewer = app.createProfileForSetup(.init(id: nil, name: "Viewer", avatarSymbol: "person", colorIndex: 0), isKids: false)
        let first = harness.profiles.selectionGeneration
        XCTAssertTrue(app.canSkipFirstProfileSource(generation: first))
        app.closeProfileSetup(for: viewer.id, visit: app.profileFlow.setupVisit)
        XCTAssertTrue(app.profileFlow.isChoosingProfile)
        XCTAssertTrue(harness.profiles.activeProfile.needsSetup)
        XCTAssertFalse(app.canSkipFirstProfileSource(generation: first))
        app.profileFlow.selectProfileFromPicker(to: viewer.id)
        app.beginFirstProfileSourceIfNeeded(for: viewer.id)
        let current = harness.profiles.selectionGeneration
        app.skipFirstProfileSource(generation: current - 1)
        XCTAssertTrue(app.isConnectingFirstProfileSource)
        app.skipFirstProfileSource(generation: current)
        XCTAssertEqual(app.state, .ready)
        XCTAssertEqual(app.profileFlow.pendingSetupProfile?.id, viewer.id)
        XCTAssertFalse(harness.profiles.activeProfile.needsSetup)
        XCTAssertEqual(harness.profiles.storedActiveAccountIDs(for: viewer.id), [])
    }

    func testConnectedLibrariesBackAndLateStepRelaunchKeepSelectionsAndLock() async throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        let app = harness.state
        app.bootstrap()
        let viewer = app.createProfileForSetup(.init(id: nil, name: "Family", avatarSymbol: "star", colorIndex: 2), isKids: false)
        let server = MediaServer(id: "personal", name: "Personal", baseURL: URL(string: "https://personal.example")!, provider: .jellyfin)
        app.selectServer(server)
        let session = UserSession(server: server, userID: "mine", userName: "Mine", deviceID: "fixture", accessToken: "fixture")
        XCTAssertTrue(app.didAuthenticate(session))
        let id = Account.stableID(for: session)
        let visibility = app.profileSettings.homeLibraryVisibilityModel
        visibility.setEnabled(false, for: "\(id):movies")
        XCTAssertEqual(app.profileFlow.setupStep, .libraries)

        app.backInProfileSetup(for: viewer.id, visit: app.profileFlow.setupVisit)
        XCTAssertEqual(app.profileFlow.setupStep, .source)
        XCTAssertEqual(app.state, .ready)
        XCTAssertEqual(app.accountsProviders.navigationAccounts.map(\.id), [id])
        XCTAssertTrue(harness.profiles.activeProfile.needsSetup, "Back is not consent to finish Libraries.")
        func next() { app.advanceProfileSetup(for: viewer.id, visit: app.profileFlow.setupVisit) }
        next()
        XCTAssertEqual(app.profileFlow.setupStep, .libraries)
        XCTAssertFalse(visibility.isEnabled("\(id):movies"))
        next()
        XCTAssertFalse(harness.profiles.activeProfile.needsSetup)
        for expected in [ProfileSetupCheckpoint.theme, .navigation, .lockOffer] {
            next()
            XCTAssertEqual(app.profileFlow.setupStep, expected)
        }
        let outdated = app.profileFlow.setupVisit
        for expected in [ProfileSetupCheckpoint.navigation, .theme, .seerr, .libraries] {
            app.backInProfileSetup(for: viewer.id, visit: app.profileFlow.setupVisit)
            XCTAssertEqual(app.profileFlow.setupStep, expected)
        }
        app.finishProfileSetupFlow(for: viewer.id, visit: outdated)
        XCTAssertNotNil(app.profileFlow.pendingSetupProfile)
        let lock = try XCTUnwrap(ProfileLock.make(pin: "2468", iterations: 64))
        app.setLock(lock, forProfile: viewer.id)
        app.closeProfileSetup(for: viewer.id, visit: app.profileFlow.setupVisit)
        let restored = AppState(
            accountStore: harness.accounts, registry: ProviderRegistry(),
            profilesModel: ProfilesModel(store: ProfileStore(defaults: harness.defaults)),
            appAdmissionStore: AppAdmissionStore(defaults: harness.defaults), setupCheckpoints: .init(defaults: harness.defaults)
        )
        restored.bootstrap()
        restored.profileFlow.selectProfileFromPicker(to: viewer.id)
        XCTAssertNil(restored.profileFlow.pendingSetupProfile)
        XCTAssertEqual(restored.profileFlow.pendingLockedProfile?.id, viewer.id)
        let unlocked = await restored.profileFlow.submitProfileLockPIN("2468")
        XCTAssertTrue(unlocked)
        XCTAssertEqual(restored.profileFlow.setupStep, .lockOffer)
        restored.backInProfileSetup(for: viewer.id, visit: restored.profileFlow.setupVisit)
        XCTAssertEqual(restored.profileFlow.setupStep, .navigation)
        restored.advanceProfileSetup(for: viewer.id, visit: restored.profileFlow.setupVisit)
        restored.finishProfileSetupFlow(for: viewer.id, visit: restored.profileFlow.setupVisit)
        XCTAssertFalse(restored.profileFlow.hasResumableSetup)
        XCTAssertEqual(restored.profilesModel.activeProfile.lock, lock)
        XCTAssertEqual(restored.accountsProviders.navigationAccounts.map(\.id), [id])
    }

    func testProfileSourcePickerDoesNotReplaceExistingLibrariesOrBypassKidsRestrictions() throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        let app = harness.state
        let imported = harness.profiles.add(name: "Existing viewer", activeAccountIDs: ["media-account"], isAwaitingSetup: true)
        app.bootstrap()
        app.profileFlow.selectProfileFromPicker(to: imported.id)
        app.beginFirstProfileSourceIfNeeded(for: imported.id)
        XCTAssertEqual(app.state, .ready)
        XCTAssertEqual(app.accountsProviders.navigationAccounts.map(\.id), ["media-account"])

        harness.profiles.setParentalPIN(try XCTUnwrap(ParentalPIN.make(pin: "2468", iterations: 64)))
        let child = app.createProfileForSetup(.init(id: nil, name: "Child", avatarSymbol: "person", colorIndex: 0), isKids: true)
        app.beginFirstProfileSourceIfNeeded(for: child.id)
        XCTAssertEqual(app.state, .ready)
        XCTAssertTrue(app.profileFlow.managementRequiresParentalPIN)
        XCTAssertTrue(app.accountsProviders.navigationAccounts.isEmpty)
    }

    func testSkippingSourceInvalidatesAnInFlightPlexRosterLookup() async throws {
        let harness = try makeHarness(standalone: true, profileSetupComplete: true, withAccount: true, accountProvider: .plex)
        let app = harness.state
        app.bootstrap()
        let viewer = app.createProfileForSetup(.init(id: nil, name: "Viewer", avatarSymbol: "person", colorIndex: 0), isKids: false)
        let generation = harness.profiles.selectionGeneration
        app.plexHomeUsers.plexHomeUsersFetch = { _, _ in
            await MainActor.run { app.skipFirstProfileSource(generation: generation) }
            return []
        }
        let request = app.plexHomeUsers.beginOnboarding(accountIDs: ["media-account"], intent: .profileSetup)
        do {
            _ = try await app.plexHomeUsers.prepareOnboarding(request, isFirstRun: false)
            XCTFail("A Plex lookup that finishes after Not Now must not connect the account.")
        } catch is CancellationError {}
        XCTAssertEqual(app.state, .ready)
        XCTAssertFalse(harness.profiles.activeProfile.needsSetup)
        XCTAssertNil(app.plexHomeUsers.pendingPlexUserSelection)
        XCTAssertEqual(harness.profiles.storedActiveAccountIDs(for: viewer.id), [])
    }

    func testNewProfileCanConnectAnExistingPlexLoginWithoutDuplicatingTheViewer() async throws {
        try await checkNewProfilePlexLogin(connectAll: false)
    }

    func testAddingSavedInactivePlexFromSettingsContinuesToViewerSelection() async throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true, accountProvider: .plex)
        let app = harness.state
        let account = try XCTUnwrap(harness.accounts.loadAccounts().first)
        app.bootstrap()
        harness.profiles.clearActiveAccountIDs(for: harness.profiles.activeProfileID)
        app.accountsProviders.reloadAccounts()
        XCTAssertTrue(app.accountsProviders.activeAccountIDs.isEmpty)
        XCTAssertNil(harness.profiles.storedActiveAccountIDs(for: harness.profiles.activeProfileID))
        let viewer = PlexHomeUser(id: "viewer", name: "Viewer", requiresPIN: false)
        app.plexHomeUsers.plexHomeUsersFetch = { _, _ in [viewer] }
        app.addAccount(provider: .plex)
        XCTAssertTrue(app.didAuthenticate(account.session(token: "renewed")))
        let pending = try await waitForPlexChooser(in: app)
        XCTAssertEqual(pending.users, [viewer])
        XCTAssertEqual(pending.applyToAccountIDs, [account.id])
        XCTAssertEqual(harness.accounts.loadAccounts().count, 1)
        XCTAssertTrue(app.accountsProviders.activeAccountIDs.isEmpty)
    }

    func testAddingAnotherProfilesPlexServerFromSettingsConnectsTheCurrentViewer() async throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true, accountProvider: .plex)
        let app = harness.state
        let login = try XCTUnwrap(harness.accounts.loadAccounts().first)
        let original = harness.profiles.activeProfileID
        harness.profiles.setActiveAccountIDs([login.id], for: original)
        let profile = harness.profiles.add(name: "Local viewer", isAwaitingSetup: false)
        harness.profiles.clearActiveAccountIDs(for: profile.id)
        harness.profiles.select(profile.id)
        let viewer = PlexHomeUser(id: "managed", name: "Managed", requiresPIN: true)
        app.plexHomeUsers.plexHomeUsersFetch = { _, _ in [viewer] }
        app.plexHomeUsers.plexHomeUserSwitch = { _, pin, _, _ in
            XCTAssertEqual(pin, "2468")
            return "viewer-cloud"
        }
        app.plexHomeUsers.plexServerTokenResolve = { _, _, _ in "viewer-server" }
        app.bootstrap()
        app.addAccount()
        XCTAssertTrue(app.didAuthenticate(login.session(token: "test-token")))
        let choice = try await waitForPlexChooser(in: app)
        XCTAssertEqual(choice.applyToAccountIDs, [login.id])
        XCTAssertTrue(app.accountsProviders.navigationAccounts.isEmpty)
        XCTAssertTrue(app.selectPlexUserDuringOnboarding(viewer))
        await app.plexHomeUsers.waitForPlexPINRequirementCheck()
        XCTAssertEqual(app.state, .onboarding(.selectLibraries, canReturnToApp: true))
        XCTAssertNil(app.plexHomeUsers.resolvedToken(for: login.id))
        app.confirmLibrarySelection()
        XCTAssertEqual(app.pendingLibrarySelectionAccountIDs, [login.id])
        app.plexHomeUsers.submitPlexPIN("2468")
        await app.plexHomeUsers.waitForPlexPINRequirementCheck()
        app.confirmLibrarySelection()
        XCTAssertEqual(app.state, .ready)
        XCTAssertEqual(harness.profiles.activeProfileID, profile.id)
        XCTAssertEqual(try harness.profiles.confirmedSourceMembership(for: profile.id), [login.id])
        XCTAssertEqual(app.accountsProviders.navigationAccounts.map(\.id), [login.id])
        XCTAssertEqual(app.plexHomeUsers.resolvedToken(for: login.id), "viewer-server")
        XCTAssertEqual(try harness.profiles.confirmedSourceMembership(for: original), [login.id])
        XCTAssertNil(harness.profiles.profiles.first { $0.id == original }?.homeUserBinding(forPlexAccount: login.id))
        XCTAssertEqual(harness.accounts.loadAccounts().map(\.id), [login.id])
    }

    func testAddingPlexWhenCurrentProfileSharesAHomeUser() async throws {
        try await checkAddingPlexWithSharedHomeUser(currentSharesUser: true)
    }

    func testAddingPlexWhenOtherProfilesShareAnUnrelatedHomeUser() async throws {
        try await checkAddingPlexWithSharedHomeUser(currentSharesUser: false)
    }

    private func checkAddingPlexWithSharedHomeUser(currentSharesUser: Bool) async throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true, accountProvider: .plex)
        let app = harness.state
        let profiles = harness.profiles
        let account = try XCTUnwrap(harness.accounts.loadAccounts().first)
        let shared = PlexHomeUser(id: "shared", name: "Shared viewer", requiresPIN: true)
        let other = PlexHomeUser(id: "other", name: "Other viewer", requiresPIN: true)
        let binding = PlexHomeUserBinding(homeUserID: shared.id, name: shared.name, requiresPIN: true)
        let first = profiles.activeProfile.settingHomeUserBinding(binding, forPlexAccount: account.id)
        profiles.update(first)
        profiles.setActiveAccountIDs([account.id], for: first.id)
        let second = profiles.add(name: "Second", plexHomeUserBindings: [account.id: binding], isAwaitingSetup: false)
        let active = currentSharesUser ? second : profiles.add(name: "Local", isAwaitingSetup: false)
        profiles.select(active.id)
        let before = Set(profiles.profiles.map(\.id))
        app.plexHomeUsers.plexHomeUsersFetch = { _, _ in [shared, other] }
        app.bootstrap()
        app.addAccount()
        XCTAssertTrue(app.didAuthenticate(account.session(token: "test-token")))
        for _ in 0..<200 where app.plexHomeUsers.pendingPlexUserSelection == nil {
            if case .failed = app.state { break }
            await Task.yield()
        }
        guard case .onboarding(.selectPlexUser, _) = app.state else {
            return XCTFail("Expected Plex user selection, got \(app.state)")
        }
        let chosen = currentSharesUser ? shared : other
        XCTAssertTrue(app.selectPlexUserDuringOnboarding(chosen))
        await app.plexHomeUsers.waitForPlexPINRequirementCheck()
        XCTAssertEqual(app.state, .onboarding(.selectLibraries, canReturnToApp: true))
        XCTAssertEqual(profiles.activeProfileID, active.id)
        XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: account.id)?.homeUserID, chosen.id)
        XCTAssertNotNil(app.plexHomeUsers.pendingPlexPINRequest)
        XCTAssertNil(app.plexHomeUsers.resolvedToken(for: account.id))
        XCTAssertEqual(Set(profiles.profiles.map(\.id)), before)
        XCTAssertEqual(try profiles.confirmedSourceMembership(for: first.id), [account.id])
        if !currentSharesUser { XCTAssertEqual(try profiles.confirmedSourceMembership(for: second.id), []) }
    }

    func testFailedTransferMembershipWriteCannotFinishSetupOrReplacePreferences() throws {
        let secure = AdmissionMembershipStore()
        let harness = try makeHarness(profileSecrets: secure)
        let owner = harness.profiles.activeProfile
        harness.profiles.setActiveAccountIDs(["local"], for: owner.id)
        let key = "com.plozz.playback.speed"
        let blob = try PropertyListSerialization.data(fromPropertyList: [1.5], format: .binary, options: 0)
        let snapshot = SyncSetupCoordinator().exportSnapshot(
            accounts: [], profiles: [owner], profileSettings: [.init(profileID: owner.id, entries: [key: blob])],
            profileMemberships: [owner.id: []]
        )
        let transfer = SyncSetupService.ReceivedSetup(
            config: snapshot, secrets: nil,
            application: SyncSetupCoordinator().apply(snapshot: snapshot, existingAuthorizations: [:], thisDeviceID: "target")
        )
        secure.failMembershipWrites = true
        XCTAssertThrowsError(try transfer.install(in: harness.accounts, profiles: harness.profiles, defaults: harness.defaults) {}) {
            XCTAssertEqual($0 as? ProfilesModel.AccountSelectionError, .unavailable)
        }
        XCTAssertFalse(harness.profiles.firstRunProfileSetupComplete)
        XCTAssertNil(harness.defaults.object(forKey: key))
        secure.failMembershipWrites = false
        _ = try transfer.install(in: harness.accounts, profiles: harness.profiles, defaults: harness.defaults) {}
        XCTAssertEqual(try harness.profiles.confirmedSourceMembership(for: owner.id), [])
        XCTAssertEqual(harness.defaults.double(forKey: key), 1.5)
    }

    func testPlexEnrollmentAfterAnUnreadableLaunchPreservesTheHouseholdAndRequiresItsPIN() async throws {
        let secure = AdmissionMembershipStore()
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true, accountProvider: .plex, profileSecrets: secure)
        let login = try XCTUnwrap(harness.accounts.loadAccounts().first)
        let ownerID = harness.profiles.activeProfileID
        harness.profiles.setActiveAccountIDs([], for: ownerID)
        var viewer = harness.profiles.add(name: "Viewer", activeAccountIDs: [])
        viewer.lock = try XCTUnwrap(ProfileLock.make(pin: "2468", iterations: 64))
        harness.profiles.update(viewer)
        harness.profiles.select(viewer.id)
        let store = ProfileStore(defaults: harness.defaults, secureStore: secure)
        let flag = SyncSetupFeatureFlag(defaults: harness.defaults)
        flag.isEnabled = false
        func launch() -> ProfilesModel? {
            SyncSetupLaunchPreparation.prepareProfiles(flag: flag, profiles: store)
        }
        secure.failRosterReads = true
        XCTAssertNil(launch(), "Never start the shell with a synthetic viewer.")
        XCTAssertNil(launch(), "Retry must not guess a viewer while the roster is still unreadable.")
        secure.failRosterReads = false
        let profiles = try XCTUnwrap(launch())
        let app = AppState(accountStore: harness.accounts, registry: ProviderRegistry(), profilesModel: profiles)
        app.bootstrap()
        XCTAssertEqual(profiles.activeProfileID, viewer.id)
        XCTAssertEqual(profiles.rootNamespaceOwnerID, ownerID)
        app.profileFlow.selectProfileFromPicker(to: viewer.id)
        XCTAssertEqual(app.profileFlow.pendingLockedProfile?.id, viewer.id)
        XCTAssertFalse(app.permitsSourceSetup(generation: profiles.selectionGeneration))
        let unlocked = await app.profileFlow.submitProfileLockPIN("2468")
        XCTAssertTrue(unlocked)
        XCTAssertTrue(app.permitsSourceSetup(generation: profiles.selectionGeneration))
        app.plexHomeUsers.plexHomeUsersFetch = { _, _ in [.init(id: "managed", name: "Managed", requiresPIN: true)] }
        app.addAccount(provider: .plex)
        XCTAssertTrue(app.didAuthenticate(login.session(token: "renewed")))
        let choice = try await waitForPlexChooser(in: app)
        XCTAssertEqual(choice.applyToAccountIDs, [login.id])
        XCTAssertEqual(profiles.storedActiveAccountIDs(for: ownerID), [])
        XCTAssertEqual(profiles.storedActiveAccountIDs(for: viewer.id), [])
        XCTAssertEqual(harness.accounts.loadAccounts().map(\.id), [login.id])
    }

    func testUnreadableLegacyPINBlocksLaunchUntilKidsRestrictionsAreRestored() throws {
        let secure = AdmissionMembershipStore()
        let harness = try makeHarness(profileSecrets: secure)
        var kid = harness.profiles.add(name: "Kid", activeAccountIDs: [])
        kid.replaceKidsProfile(with: true)
        harness.profiles.update(kid)
        harness.profiles.select(kid.id)
        let store = ProfileStore(defaults: harness.defaults, secureStore: secure)
        let flag = SyncSetupFeatureFlag(defaults: harness.defaults)
        let legacyPIN = try XCTUnwrap(ParentalPIN.make(pin: "4821", iterations: 64))
        store.setParentalPIN(legacyPIN)
        secure.failLegacyPINReads = true
        XCTAssertNil(SyncSetupLaunchPreparation.prepareProfiles(flag: flag, profiles: store))
        secure.failLegacyPINReads = false
        let restored = try XCTUnwrap(SyncSetupLaunchPreparation.prepareProfiles(flag: flag, profiles: store))
        XCTAssertEqual(restored.activeProfileID, kid.id)
        XCTAssertTrue(restored.managementRequiresParentalPIN)
        XCTAssertEqual(restored.parentalPIN, legacyPIN)
        XCTAssertEqual(try store.readProfiles().first?.parentalPIN, legacyPIN)
        secure.failLegacyPINReads = true
        let migrated = try XCTUnwrap(SyncSetupLaunchPreparation.prepareProfiles(flag: flag, profiles: store))
        XCTAssertTrue(migrated.managementRequiresParentalPIN)
    }

    func testRememberedViewerIsResolvedAgainstTheLoadedRoster() throws {
        let secure = AdmissionMembershipStore()
        let harness = try makeHarness(profileSecrets: secure)
        let viewer = harness.profiles.add(name: "Viewer", activeAccountIDs: [])
        harness.profiles.select(viewer.id)
        secure.failBestEffortRosterReads = true
        let profiles = try XCTUnwrap(SyncSetupLaunchPreparation.prepareProfiles(
            flag: SyncSetupFeatureFlag(defaults: harness.defaults),
            profiles: ProfileStore(defaults: harness.defaults, secureStore: secure)
        ))
        XCTAssertTrue(profiles.hasRememberedSelection)
        XCTAssertEqual(profiles.activeProfileID, viewer.id)
    }

    func testFreshLaunchRetriesAnUnwrittenDefaultWithoutChangingTheCloudSetupChoice() throws {
        let secure = AdmissionMembershipStore()
        let suite = "PlexEnrollmentFreshLaunch.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let flag = SyncSetupFeatureFlag(defaults: defaults)
        let store = ProfileStore(defaults: defaults, secureStore: secure)
        secure.failRosterWrites = true
        XCTAssertNil(SyncSetupLaunchPreparation.prepareProfiles(flag: flag, profiles: store))
        XCTAssertTrue(flag.needsOnboardingChoice)
        secure.failRosterWrites = false
        let profiles = try XCTUnwrap(SyncSetupLaunchPreparation.prepareProfiles(flag: flag, profiles: store))
        XCTAssertEqual(try store.readProfiles(), [profiles.activeProfile])
        XCTAssertTrue(flag.needsOnboardingChoice)
        let app = AppState(accountStore: AccountStore(secureStore: InMemorySecureStore()), registry: ProviderRegistry(),
                           profilesModel: profiles, appAdmissionStore: AppAdmissionStore(defaults: defaults))
        app.bootstrap()
        XCTAssertEqual(app.state, .onboarding(.selectingServer, canReturnToApp: false))
    }

    private func waitForPlexChooser(in app: AppState) async throws -> PlexHomeUsersModel.PendingPlexUserSelection {
        for _ in 0..<200 where app.plexHomeUsers.pendingPlexUserSelection == nil { await Task.yield() }
        return try XCTUnwrap(app.plexHomeUsers.pendingPlexUserSelection)
    }

    func testPlexChooserBackCloseAndRelaunchKeepOnlyTheInitiatingProfilesSignIn() async throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true, accountProvider: .plex)
        let app = harness.state
        let store = ProfileSetupCheckpointStore(defaults: harness.defaults)
        let login = try XCTUnwrap(harness.accounts.loadAccounts().first)
        let original = harness.profiles.activeProfileID
        harness.profiles.setActiveAccountIDs([login.id], for: original)
        let former = PlexHomeUser(id: "former", name: "Former viewer", requiresPIN: false)
        let current = PlexHomeUser(id: "current", name: "Current viewer", requiresPIN: true)
        app.plexHomeUsers.plexHomeUsersFetch = { _, _ in [former] }
        app.bootstrap()
        let viewer = app.createProfileForSetup(.init(id: nil, name: "Local", avatarSymbol: "star", colorIndex: 2), isKids: false)
        XCTAssertTrue(app.didAuthenticatePlexMany([login.session(token: "test-token")]))
        let initial = try await waitForPlexChooser(in: app)
        let refs = [login.id: login.credentialRevision.rawValue.uuidString]
        XCTAssertEqual(store.stagedPlexAccounts(for: viewer.id), refs)
        XCTAssertEqual(store.stagedPlexAccounts(for: original), [:])
        app.backInProfileSetup(for: viewer.id, visit: app.profileFlow.setupVisit)
        XCTAssertEqual(app.state, .ready)
        XCTAssertEqual(app.profileFlow.setupStep, .source)
        XCTAssertEqual(app.stagedPlexSourceAccounts(for: viewer.id, visit: app.profileFlow.setupVisit).map(\.id), [login.id])
        XCTAssertTrue(app.accountsProviders.navigationAccounts.isEmpty)
        XCTAssertFalse(app.selectPlexUserDuringOnboarding(former))
        app.addAnotherSetupSource(for: viewer.id, visit: app.profileFlow.setupVisit)
        app.cancelAuthentication()
        XCTAssertEqual(app.state, .ready)
        XCTAssertEqual(app.stagedPlexSourceAccounts(for: viewer.id, visit: app.profileFlow.setupVisit).map(\.id), [login.id])
        app.plexHomeUsers.plexHomeUsersFetch = { _, _ in [current] }
        app.advanceProfileSetup(for: viewer.id, visit: app.profileFlow.setupVisit)
        let refreshed = try await waitForPlexChooser(in: app)
        XCTAssertNotEqual(initial.id, refreshed.id)
        XCTAssertEqual(refreshed.users, [current])
        app.closeProfileSetup(for: viewer.id, visit: app.profileFlow.setupVisit)
        XCTAssertTrue(app.profileFlow.isChoosingProfile)
        XCTAssertEqual(store.stagedPlexAccounts(for: viewer.id), refs)

        let restored = AppState(
            accountStore: harness.accounts, registry: ProviderRegistry(),
            profilesModel: ProfilesModel(store: ProfileStore(defaults: harness.defaults)),
            appAdmissionStore: AppAdmissionStore(defaults: harness.defaults), setupCheckpoints: store
        )
        restored.plexHomeUsers.plexHomeUsersFetch = { _, _ in [current] }
        restored.bootstrap()
        restored.profileFlow.selectProfileFromPicker(to: original)
        restored.beginFirstProfileSourceIfNeeded(for: viewer.id)
        XCTAssertNil(restored.plexHomeUsers.pendingPlexUserSelection)
        restored.profileFlow.selectProfileFromPicker(to: viewer.id)
        restored.beginFirstProfileSourceIfNeeded(for: viewer.id)
        let resumed = try await waitForPlexChooser(in: restored)
        XCTAssertNotEqual(refreshed.id, resumed.id)
        XCTAssertEqual(resumed.users, [current])
        XCTAssertEqual(restored.profilesModel.storedActiveAccountIDs(for: viewer.id), [])
        XCTAssertFalse(restored.selectPlexUserDuringOnboarding(former))
        XCTAssertTrue(restored.selectPlexUserDuringOnboarding(current))
        await restored.plexHomeUsers.waitForPlexPINRequirementCheck()
        XCTAssertNotNil(restored.plexHomeUsers.pendingPlexPINRequest)
        XCTAssertTrue(restored.accountsProviders.resolvedAccounts(withIDs: [login.id]).isEmpty)
        XCTAssertEqual(store.stagedPlexAccounts(for: viewer.id), [:])
        XCTAssertEqual(restored.profilesModel.activeProfile.homeUserBinding(forPlexAccount: login.id)?.homeUserID, current.id)
    }

    func testStagedPlexNeverAdoptsAnEmptyRosterOrRotatedCredentials() async throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true, accountProvider: .plex)
        let app = harness.state
        let store = ProfileSetupCheckpointStore(defaults: harness.defaults)
        let login = try XCTUnwrap(harness.accounts.loadAccounts().first)
        let user = PlexHomeUser(id: "viewer", name: "Viewer", requiresPIN: true)
        app.plexHomeUsers.plexHomeUsersFetch = { _, _ in [user] }
        app.bootstrap()
        let viewer = app.createProfileForSetup(.init(id: nil, name: "Local", avatarSymbol: "star", colorIndex: 2), isKids: false)
        XCTAssertTrue(app.didAuthenticate(login.session(token: "test-token")))
        _ = try await waitForPlexChooser(in: app)
        app.backInProfileSetup(for: viewer.id, visit: app.profileFlow.setupVisit)
        app.plexHomeUsers.plexHomeUsersFetch = { _, _ in [] }
        app.advanceProfileSetup(for: viewer.id, visit: app.profileFlow.setupVisit)
        for _ in 0..<200 {
            if case .failed = app.state { break }
            await Task.yield()
        }
        XCTAssertEqual(app.state, .failed(.unauthorized, canReturnToApp: true))
        XCTAssertEqual(harness.profiles.storedActiveAccountIDs(for: viewer.id), [])
        app.closeProfileSetup(for: viewer.id, visit: app.profileFlow.setupVisit)
        let changed = try harness.accounts.registerAuthenticatedSession(login.session(token: "replacement"))
        XCTAssertNotEqual(changed.account.credentialRevision, login.credentialRevision)
        app.profileFlow.selectProfileFromPicker(to: viewer.id)
        app.beginFirstProfileSourceIfNeeded(for: viewer.id)
        XCTAssertEqual(app.state, .onboarding(.selectingServer, canReturnToApp: true))
        XCTAssertNil(app.plexHomeUsers.pendingPlexUserSelection)
        XCTAssertTrue(store.stagedPlexAccounts(for: viewer.id).isEmpty)
        XCTAssertEqual(harness.profiles.storedActiveAccountIDs(for: viewer.id), [])
    }

    func testConnectAllWaitsForViewerAndKeepsTheNamedProfile() async throws {
        try await checkNewProfilePlexLogin(connectAll: true)
    }

    private func checkNewProfilePlexLogin(connectAll: Bool) async throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true, accountProvider: .plex)
        let app = harness.state
        let account = try XCTUnwrap(harness.accounts.loadAccounts().first)
        let original = harness.profiles.activeProfileID
        harness.profiles.setActiveAccountIDs([account.id], for: original)
        let user = PlexHomeUser(id: "new-user", name: "Plex viewer", requiresPIN: false)
        let owner = PlexHomeUser(id: "admin", name: "Admin", requiresPIN: true, isAdmin: true)
        app.plexHomeUsers.plexHomeUsersFetch = { _, _ in [owner, user] }
        app.plexHomeUsers.plexHomeUserSwitch = { id, _, _, _ in
            XCTAssertEqual(id, user.id)
            return "viewer-cloud"
        }
        app.plexHomeUsers.plexServerTokenResolve = { _, _, _ in "viewer-server" }
        app.bootstrap()
        let viewer = app.createProfileForSetup(.init(id: nil, name: "Local viewer", avatarSymbol: "person", colorIndex: 0), isKids: false)
        XCTAssertTrue(app.didAuthenticatePlexMany([account.session(token: "test-token")]))
        for _ in 0..<200 where app.plexHomeUsers.pendingPlexUserSelection == nil { await Task.yield() }
        if connectAll {
            XCTAssertEqual(app.importPlexHomeProfilesDuringOnboarding(), .chooseViewer)
            XCTAssertEqual(harness.profiles.profiles.count, 2)
            XCTAssertEqual(harness.profiles.storedActiveAccountIDs(for: viewer.id), [])
        }
        XCTAssertTrue(app.selectPlexUserDuringOnboarding(user, addAllProfiles: connectAll))
        await app.plexHomeUsers.waitForPlexPINRequirementCheck()
        XCTAssertEqual(app.state, .onboarding(.selectLibraries, canReturnToApp: true))
        app.confirmLibrarySelection()
        XCTAssertEqual(harness.profiles.activeProfileID, viewer.id)
        XCTAssertEqual(harness.profiles.activeProfile.name, "Local viewer")
        XCTAssertFalse(harness.profiles.activeProfile.needsSetup)
        XCTAssertEqual(harness.profiles.profiles.count, connectAll ? 3 : 2)
        if connectAll {
            let imported = try XCTUnwrap(harness.profiles.profiles.first {
                $0.homeUserBinding(forPlexAccount: account.id)?.homeUserID == owner.id
            })
            XCTAssertEqual(harness.profiles.storedActiveAccountIDs(for: imported.id), [account.id])
        }
        XCTAssertEqual(harness.profiles.activeProfile.homeUserBinding(forPlexAccount: account.id)?.homeUserID, user.id)
        XCTAssertEqual(harness.profiles.storedActiveAccountIDs(for: original), [account.id])
        XCTAssertNil(harness.profiles.profiles.first { $0.id == original }?.homeUserBinding(forPlexAccount: account.id))
    }

    func testImportedFirstRunCompletionDoesNotReopenAppearanceOnReselectOrReload() async throws {
        let harness = try makeHarness()
        harness.state.bootstrap()
        let users = [
            PlexHomeUser(id: "parent", name: "Parent", requiresPIN: false, isAdmin: true),
            PlexHomeUser(id: "child", name: "Child", requiresPIN: false)
        ]
        harness.state.plexHomeUsers.plexHomeUsersFetch = { _, _ in users }
        harness.state.plexHomeUsers.plexHomeUserSwitch = { user, _, _, _ in "cloud-\(user)" }
        harness.state.plexHomeUsers.plexServerTokenResolve = { _, _, _ in "server-token" }
        harness.state.addAccount(provider: .plex)
        XCTAssertTrue(harness.state.didAuthenticate(.init(
            server: .init(id: "server", name: "Server", baseURL: URL(string: "https://server.example")!, provider: .plex),
            userID: "owner", userName: "Owner", deviceID: "fixture", accessToken: "fixture-owner"
        )))
        for _ in 0..<200 {
            if harness.state.plexHomeUsers.pendingPlexUserSelection != nil { break }
            await Task.yield()
        }
        XCTAssertNotNil(harness.state.plexHomeUsers.pendingPlexUserSelection)
        XCTAssertEqual(harness.state.importPlexHomeProfilesDuringOnboarding(), .added)
        harness.state.selectPlexUserDuringOnboarding(users[1], addAllProfiles: true)
        await harness.state.plexHomeUsers.waitForPlexPINRequirementCheck()
        let selected = harness.profiles.activeProfileID
        XCTAssertNotEqual(selected, ProfileStore.defaultProfileID)
        XCTAssertTrue(harness.state.profileFlow.hasResumableSetup)
        XCTAssertNil(harness.state.homeHeroSetup)
        harness.state.confirmLibrarySelection()
        XCTAssertNil(harness.state.homeHeroSetup)
        harness.state.confirmFirstRunProfile()
        let warmup = try XCTUnwrap(harness.state.homeHeroSetup)
        XCTAssertFalse(harness.state.isActiveProfileAuthorized)
        harness.state.completeFirstRunSeerrSetup()
        harness.state.finishThemeSelection()
        XCTAssertEqual(harness.state.homeHeroSetup, warmup)
        harness.state.finishNavigationSelection()
        XCTAssertNil(harness.state.homeHeroSetup)
        XCTAssertFalse(harness.state.profileFlow.hasResumableSetup)
        harness.state.profileFlow.switchProfile(to: selected)
        XCTAssertFalse(harness.state.profileFlow.isPickingAppearanceForNewProfile)
        XCTAssertFalse(harness.state.profileFlow.hasResumableSetup)
        let reloaded = AppState(
            accountStore: harness.accounts, registry: ProviderRegistry(),
            profilesModel: ProfilesModel(store: ProfileStore(defaults: harness.defaults)),
            appAdmissionStore: AppAdmissionStore(defaults: harness.defaults)
        )
        reloaded.profileFlow.resumeSetupIfNeeded()
        XCTAssertFalse(reloaded.profileFlow.hasResumableSetup)
        XCTAssertFalse(reloaded.profileFlow.isPickingAppearanceForNewProfile)
    }

    func testPlexLibrarySelectionAuthenticatesChosenViewerBeforeDiscovery() async throws {
        for protected in [false, true] {
            let harness = try makeHarness()
            harness.state.accountsProviders.registry.register(.plex) {
                OnboardingLibraryProvider(session: $0.session)
            }
            harness.state.bootstrap()
            let users = [
                PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true, isAdmin: true),
                PlexHomeUser(id: "viewer", name: "Viewer", requiresPIN: protected)
            ]
            harness.state.plexHomeUsers.plexHomeUsersFetch = { _, _ in users }
            harness.state.plexHomeUsers.plexHomeUserSwitch = { user, pin, _, _ in
                XCTAssertEqual(user, "viewer", "Import must never authenticate the other profiles.")
                XCTAssertEqual(pin, protected ? "2468" : nil)
                return "viewer-cloud"
            }
            harness.state.plexHomeUsers.plexServerTokenResolve = { _, token, _ in
                XCTAssertEqual(token, "viewer-cloud")
                return "viewer-server"
            }
            harness.state.addAccount(provider: .plex)
            XCTAssertTrue(harness.state.didAuthenticate(.init(
                server: .init(id: "server", name: "Server", baseURL: URL(string: "https://server.example")!, provider: .plex),
                userID: "owner", userName: "Owner", deviceID: "fixture", accessToken: "owner-token"
            )))
            for _ in 0..<200 {
                if harness.state.plexHomeUsers.pendingPlexUserSelection != nil { break }
                await Task.yield()
            }
            XCTAssertNotNil(harness.state.plexHomeUsers.pendingPlexUserSelection)
            XCTAssertEqual(harness.state.importPlexHomeProfilesDuringOnboarding(), .added)
            harness.state.selectPlexUserDuringOnboarding(users[1], addAllProfiles: true)
            let ids = harness.state.pendingLibrarySelectionAccountIDs
            XCTAssertFalse(ids.isEmpty)
            await harness.state.plexHomeUsers.waitForPlexPINRequirementCheck()
            if protected {
                XCTAssertEqual(harness.state.plexHomeUsers.plexPINEntryAvailability, .available)
                XCTAssertTrue(harness.state.accountsProviders.resolvedAccounts(withIDs: ids).isEmpty)
                harness.state.confirmLibrarySelection()
                XCTAssertEqual(harness.state.pendingLibrarySelectionAccountIDs, ids)
                let unavailable = LibraryDiscoveryModel()
                await unavailable.load(from: [], expectedAccountIDs: Set(ids))
                guard case .failed = unavailable.state else {
                    XCTFail("Unresolved credentials must not report an empty library.")
                    continue
                }
                harness.state.plexHomeUsers.submitPlexPIN("2468")
                await harness.state.plexHomeUsers.waitForPlexPINRequirementCheck()
            }
            XCTAssertNil(harness.state.plexHomeUsers.pendingPlexPINRequest)
            let accounts = harness.state.accountsProviders.resolvedAccounts(withIDs: ids)
            XCTAssertEqual(accounts.count, ids.count)
            XCTAssertTrue(accounts.allSatisfy { $0.provider.session.accessToken == "viewer-server" })
            let discovery = LibraryDiscoveryModel()
            await discovery.load(from: accounts, expectedAccountIDs: Set(ids))
            guard case let .loaded(libraries) = discovery.state else {
                XCTFail("The library picker should load the authenticated viewer's libraries.")
                continue
            }
            XCTAssertEqual(libraries.map(\.library.id), ["movies"])
            XCTAssertFalse(harness.profiles.firstRunProfileSetupComplete)
        }
    }

    func testLibraryDiscoveryDoesNotPublishAfterItsProfileScopeChanges() async {
        let discovery = LibraryDiscoveryModel()
        await discovery.load(from: [], expectedAccountIDs: ["plex"], isCurrent: { false })
        XCTAssertEqual(discovery.state, .loading)
    }

    func testPendingPlexHomeIdentityKeepsNavigationWithoutAuthorizingProviderAccess() throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true, accountProvider: .plex)
        harness.profiles.update(harness.profiles.activeProfile.settingHomeUserBinding(
            .init(homeUserID: "viewer", name: "Viewer", requiresPIN: true),
            forPlexAccount: "media-account"
        ))
        harness.state.bootstrap()

        XCTAssertNil(harness.state.plexHomeUsers.resolvedToken(for: "media-account"))
        XCTAssertTrue(harness.state.accountsProviders.homeAccounts.isEmpty)
        XCTAssertNil(harness.state.topShelfViewer)
        XCTAssertFalse(harness.state.isLiveTVProfileAuthorized)
        let accounts = harness.state.accountsProviders.navigationAccounts
        XCTAssertEqual(accounts.map(\.id), ["media-account"])
        let availability = NavigationContentAvailability(
            accounts: accounts, libraries: [], discoveredAccountIDs: [],
            disabledLibraryKeys: [], hasDiscoverySearch: false, hasWatchlistItems: false
        )
        XCTAssertTrue(availability.hasHomeContent)
        XCTAssertFalse(availability.prefersLiveTV)
    }

    func testTopShelfDetailsWaitForAdmissionWithoutBecomingAPlayRequest() throws {
        let harness = try makeHarness(profileSetupComplete: true)
        harness.state.bootstrap()
        harness.state.handle(url: TopShelf.itemDeepLink(id: "1", accountID: "plex", action: .details))
        XCTAssertNil(harness.state.pendingPlay.request)
        XCTAssertFalse(harness.state.canEnterApp)
        XCTAssertTrue(harness.state.enterStandalonePlayback())
        let request = try XCTUnwrap(harness.state.pendingPlay.request)
        XCTAssertEqual(request.reference, .init(id: "1", accountID: "plex", action: .details))
        XCTAssertEqual(harness.state.pendingPlay.request, request)
    }

    func testMalformedReservedItemCannotReplaceQueuedTitleWithLegacyPlayback() throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        harness.state.bootstrap()
        harness.state.handle(url: try XCTUnwrap(URL(string: "plozz://tmdb/42")))
        let request = try XCTUnwrap(harness.state.pendingPlay.request)
        XCTAssertTrue(request.isMediaLink)
        harness.state.handle(url: try XCTUnwrap(URL(string: "plozz://item/p1.invalid?play")))
        XCTAssertEqual(harness.state.pendingPlay.request, request)
    }

    func testTopShelfViewerRequiresAdmittedProfileAndResolvedSelectedSources() throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        let id = harness.profiles.activeProfileID
        harness.profiles.setActiveAccountIDs(["media-account"], for: id)
        harness.state.accountsProviders.registry.register(.jellyfin) { OnboardingLibraryProvider(session: $0.session) }
        XCTAssertNil(harness.state.topShelfViewer)
        harness.state.bootstrap()
        let viewer = try XCTUnwrap(harness.state.topShelfViewer)
        XCTAssertEqual(viewer.accountIDs, ["media-account"])
        harness.state.profileFlow.requestProfileSelection()
        XCTAssertNil(harness.state.topShelfViewer)
        harness.state.profileFlow.cancelProfileSelection()
        XCTAssertEqual(harness.state.topShelfViewer, viewer)
        harness.state.accountsProviders.tokenResolver = { _ in nil }
        XCTAssertNil(harness.state.topShelfViewer, "A remembered account without its credential cannot export media")
    }

    func testTopShelfNewActionSupersedesEvenTheSameItemAndConsumesOnlyOnce() throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        harness.state.bootstrap()
        let pending = harness.state.pendingPlay
        harness.state.handle(url: TopShelf.itemDeepLink(id: "1", accountID: "plex"))
        let play = try XCTUnwrap(pending.request)
        harness.state.handle(url: TopShelf.itemDeepLink(id: "1", accountID: "plex", action: .details))
        let details = try XCTUnwrap(pending.request)
        XCTAssertNotEqual(play.id, details.id)
        XCTAssertFalse(pending.consume(play))
        XCTAssertEqual(pending.request, details)
        harness.state.handle(url: TopShelf.itemDeepLink(id: "1", accountID: "jellyfin", action: .details))
        let otherAccount = try XCTUnwrap(pending.request)
        XCTAssertFalse(pending.consume(details))
        XCTAssertTrue(pending.consume(otherAccount))
        XCTAssertFalse(pending.consume(otherAccount))
        XCTAssertNil(pending.request)
    }

    func testPlexReconnectPreservesLegacyAccountProfileBindingsAndLibrarySelections() throws {
        for batch in [false, true] {
            let harness = try makeHarness(profileSetupComplete: true, withAccount: true, accountProvider: .plex)
            let original = try XCTUnwrap(harness.accounts.loadAccounts().first)
            let profileID = harness.profiles.activeProfileID
            harness.profiles.update(harness.profiles.activeProfile.settingHomeUserBinding(
                .init(homeUserID: "parent", name: "Parent", requiresPIN: false),
                forPlexAccount: original.id
            ))
            harness.profiles.setActiveAccountIDs([original.id], for: profileID)
            let other = harness.profiles.add(name: "Kids", activeAccountIDs: [original.id])
            harness.profiles.update(other.settingHomeUserBinding(
                .init(homeUserID: "child", name: "Child", requiresPIN: false),
                forPlexAccount: original.id
            ))
            harness.profiles.select(profileID)
            harness.state.plexHomeUsers.plexHomeUsersFetch = { _, _ in
                [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: false)]
            }
            harness.state.plexHomeUsers.plexHomeUserSwitch = { _, _, _, _ in "HOME-TOKEN" }
            harness.state.plexHomeUsers.plexServerTokenResolve = { _, _, _ in "HOME-SERVER-TOKEN" }
            harness.state.bootstrap()
            let visibility = harness.state.profileSettings.homeLibraryVisibilityModel
            visibility.setEnabled(false, for: "\(original.id):movies")

            let session = original.session(token: "test-token")
            if batch {
                harness.state.didAuthenticatePlexMany([session, session])
            } else {
                XCTAssertTrue(harness.state.didAuthenticate(session))
            }

            XCTAssertEqual(harness.accounts.loadAccounts(), [original])
            XCTAssertEqual(harness.state.pendingLibrarySelectionAccountIDs, [original.id])
            XCTAssertEqual(harness.profiles.activeProfile.homeUserBinding(forPlexAccount: original.id)?.homeUserID, "parent")
            XCTAssertEqual(harness.profiles.profiles.first { $0.id == other.id }?
                .homeUserBinding(forPlexAccount: original.id)?.homeUserID, "child")
            XCTAssertEqual(harness.profiles.storedActiveAccountIDs(for: profileID), [original.id])
            XCTAssertEqual(harness.profiles.storedActiveAccountIDs(for: other.id), [original.id])
            XCTAssertFalse(visibility.visibility.isEnabled("\(original.id):movies"))
            harness.state.plexHomeUsers.forgetAccount(original.id)
        }
    }

    func testSyncedUnknownIdentityDoesNotBlockKnownNonPlexSources() throws {
        for provider in [ProviderKind.iptv, .jellyfin, .emby, .silo, .mediaShare] {
            let harness = try makeHarness(
                profileSetupComplete: true, withAccount: true, accountProvider: provider
            )
            harness.state.bootstrap()
            harness.state.profileFlow.switchProfile(to: harness.profiles.activeProfileID)
            XCTAssertTrue(harness.state.isLiveTVProfileAuthorized, "Initial admission: \(provider)")

            harness.profiles.noteIdentityQuestions(
                for: ["media-account"],
                forProfile: harness.profiles.activeProfileID,
                knownNonPlexAccountIDs: []
            )

            XCTAssertTrue(harness.profiles.activeProfile.awaitsIdentity(amongAccounts: ["media-account"]))
            XCTAssertNil(harness.state.profileFlow.pendingIdentityAccountID)
            XCTAssertTrue(harness.state.isLiveTVProfileAuthorized, "Provider has no identity chooser: \(provider)")
            XCTAssertEqual(harness.profiles.activeProfile.pendingIdentityAccountIDs, ["media-account"])
        }
    }

    func testInAppIPTVSetupRetainsTheSignedInNavigationThroughCompletion() throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        harness.state.bootstrap()
        harness.state.addAccount(provider: .iptv)
        XCTAssertTrue(harness.state.presentsAccountSetupOverApp)
        XCTAssertEqual(harness.state.rootPresentationState, .ready)
        XCTAssertFalse(harness.state.isLiveTVProfileAuthorized)
        let session = UserSession(
            server: MediaServer(id: "playlist", name: "Live channels",
                                baseURL: URL(string: "https://playlist.example")!, provider: .iptv),
            userID: "playlist-user", userName: "IPTV", deviceID: "device", accessToken: "fixture"
        )

        XCTAssertTrue(harness.state.didAuthenticate(session))
        XCTAssertEqual(harness.state.state, .onboarding(.selectLibraries, canReturnToApp: true))
        XCTAssertEqual(harness.state.rootPresentationState, .ready)
        harness.state.confirmLibrarySelection()

        XCTAssertFalse(harness.state.presentsAccountSetupOverApp)
        XCTAssertEqual(harness.state.rootPresentationState, .ready)
    }

    func testCancellingInAppSetupReturnsWithoutReplacingTheNavigationTree() throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        harness.state.bootstrap()
        harness.state.addAccount(provider: .iptv)
        XCTAssertEqual(harness.state.rootPresentationState, .ready)

        harness.state.cancelAuthentication()

        XCTAssertEqual(harness.state.state, .ready)
        XCTAssertEqual(harness.state.rootPresentationState, .ready)
        XCTAssertFalse(harness.state.presentsAccountSetupOverApp)
    }

    func testForegroundLockAlsoProtectsCancelableAccountSetup() throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        harness.state.bootstrap()
        var profile = harness.profiles.activeProfile
        profile.lock = ProfileLock.make(pin: "2468", iterations: 1)
        harness.profiles.update(profile)
        harness.profiles.noteProfileUnlocked(profile.id)
        harness.state.addAccount(provider: .iptv)
        XCTAssertFalse(harness.state.isActiveProfileAuthorized)
        harness.state.lockBrowsingForForegroundIfNeeded()
        XCTAssertTrue(harness.state.profileFlow.isForegroundLocked)
        harness.state.cancelAuthentication()
        harness.state.profileFlow.cancelProfileSelection()
        XCTAssertFalse(harness.state.isActiveProfileAuthorized)
        XCTAssertTrue(harness.state.profileFlow.isChoosingProfile)
    }

    func testForegroundLockQueuesTopShelfAndRejectsAnInFlightConsumption() async throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        harness.profiles.setActiveAccountIDs(["media-account"], for: harness.profiles.activeProfileID)
        harness.state.bootstrap()
        var profile = harness.profiles.activeProfile
        profile.lock = ProfileLock.make(pin: "2468", iterations: 1)
        harness.profiles.update(profile)
        harness.profiles.noteProfileUnlocked(profile.id)
        harness.state.accountsProviders.registry.register(.jellyfin) { OnboardingLibraryProvider(session: $0.session) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = TopShelfStore.SnapshotFiles(directory: directory)
        let publication = TopShelfPublication(
            displayOwner: { harness.state.topShelfDisplayOwner }, viewer: { harness.state.topShelfViewer },
            settings: { .default }, files: files, notifyChange: {}
        )
        publication.start()
        let viewer = try XCTUnwrap(harness.state.topShelfViewer)
        await publication.publish(for: viewer.homeScope) { _, _ in
            .init(sections: [.init(id: "latest", title: "Latest", items: [
                .init(id: "movie", accountID: "media-account", title: "Last published movie")
            ])])
        }
        let beforeLock = try XCTUnwrap(files.load())
        harness.state.handle(url: TopShelf.itemDeepLink(id: "movie", accountID: "media-account"))
        let inFlight = try XCTUnwrap(harness.state.pendingPlay.request)
        harness.state.lockBrowsingForForegroundIfNeeded()
        XCTAssertEqual(files.load(), beforeLock)
        XCTAssertNil(publication.authorizationID)
        XCTAssertNil(harness.state.topShelfViewer)
        XCTAssertNil(harness.state.pendingPlay.request)
        XCTAssertFalse(harness.state.pendingPlay.consume(inFlight))
        harness.state.profileFlow.switchProfile(to: profile.id)
        let accepted = await harness.state.profileFlow.submitProfileLockPIN("2468")
        XCTAssertTrue(accepted)
        XCTAssertNil(harness.state.pendingPlay.request, "Authorization includes dismissing the foreground gate.")
        harness.state.profileFlow.finishForegroundUnlockIfReady()
        XCTAssertEqual(harness.state.pendingPlay.request, inFlight)
        XCTAssertTrue(harness.state.pendingPlay.consume(inFlight))
    }

    func testFirstIPTVAccountCompletesProfileSetupWithoutShowingTheSignedInShellEarly() throws {
        let harness = try makeHarness()
        harness.state.bootstrap()
        let session = UserSession(
            server: MediaServer(id: "playlist", name: "Live channels",
                                baseURL: URL(string: "https://playlist.example")!, provider: .iptv),
            userID: "playlist-user", userName: "IPTV", deviceID: "device", accessToken: "fixture"
        )
        XCTAssertTrue(harness.state.didAuthenticate(session))
        XCTAssertFalse(harness.state.presentsAccountSetupOverApp)
        XCTAssertEqual(harness.state.rootPresentationState, .onboarding(.selectLibraries, canReturnToApp: true))
        harness.state.confirmLibrarySelection()
        XCTAssertEqual(harness.state.rootPresentationState, .onboarding(.confirmProfile, canReturnToApp: true))
        harness.state.confirmFirstRunProfile()
        harness.state.completeFirstRunSeerrSetup()
        harness.state.finishThemeSelection()
        harness.state.finishNavigationSelection()

        XCTAssertEqual(harness.state.state, .ready)
        XCTAssertTrue(harness.profiles.firstRunProfileSetupComplete)
        XCTAssertFalse(harness.state.presentsAccountSetupOverApp)
        let accounts = harness.state.accountsProviders.homeAccounts.map(\.account)
        let availability = NavigationContentAvailability(
            accounts: accounts, libraries: [], discoveredAccountIDs: Set(accounts.map(\.id)),
            disabledLibraryKeys: [], hasDiscoverySearch: false, hasWatchlistItems: false
        )
        XCTAssertEqual(AppAdmissionNavigation.initialSelection(
            current: "home", visible: ["liveTV", "settings"], liveTV: "liveTV", fallback: "settings",
            admission: harness.state.admissionContext, hasPendingLiveTVEntry: false,
            prefersLiveTV: availability.prefersLiveTV
        ), "liveTV")
    }

    func testAddingIPTVIncludesItInTheCurrentProfilesExplicitServerSelection() throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        let profileID = harness.profiles.activeProfileID
        harness.profiles.setActiveAccountIDs(["media-account"], for: profileID)
        let other = harness.profiles.add(name: "Other", activeAccountIDs: ["media-account"])
        harness.state.bootstrap()
        let session = UserSession(
            server: MediaServer(id: "playlist", name: "Live channels",
                                baseURL: URL(string: "https://playlist.example")!, provider: .iptv),
            userID: "playlist-user", userName: "IPTV", deviceID: "device", accessToken: "fixture"
        )
        let accountID = Account.stableID(for: session)

        XCTAssertTrue(harness.state.didAuthenticate(session))

        XCTAssertEqual(harness.state.accountsProviders.activeAccountIDs, ["media-account", accountID])
        XCTAssertTrue(harness.state.accountsProviders.liveTVServerChoices.contains { $0.id == accountID })
        XCTAssertEqual(harness.profiles.storedActiveAccountIDs(for: other.id), ["media-account"])
        harness.state.accountsProviders.reloadAccounts()
        XCTAssertTrue(harness.state.accountsProviders.activeAccountIDs.contains(accountID))
    }

    func testAddingIPTVToAnEmptyProfileDoesNotEnableOtherHouseholdAccounts() throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        harness.profiles.setActiveAccountIDs([], for: harness.profiles.activeProfileID)
        harness.state.bootstrap()
        let session = UserSession(
            server: MediaServer(id: "playlist", name: "Live channels",
                                baseURL: URL(string: "https://playlist.example")!, provider: .iptv),
            userID: "playlist-user", userName: "IPTV", deviceID: "device", accessToken: "fixture"
        )

        XCTAssertTrue(harness.state.didAuthenticate(session))

        XCTAssertEqual(harness.state.accountsProviders.activeAccountIDs, [Account.stableID(for: session)])
        XCTAssertFalse(harness.state.accountsProviders.watchesNothingByChoice)
    }

    func testReconnectingAnExcludedIPTVAccountDoesNotEnableIt() throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        let session = UserSession(
            server: MediaServer(id: "playlist", name: "Live channels",
                                baseURL: URL(string: "https://playlist.example")!, provider: .iptv),
            userID: "playlist-user", userName: "IPTV", deviceID: "device", accessToken: "fixture"
        )
        try harness.accounts.add(Account(id: Account.stableID(for: session), from: session), token: "fixture")
        harness.profiles.setActiveAccountIDs(["media-account"], for: harness.profiles.activeProfileID)
        harness.state.bootstrap()
        harness.state.profileSettings.navigationStyleModel.showsLiveTV = false

        XCTAssertTrue(harness.state.didAuthenticate(session))

        XCTAssertEqual(harness.state.accountsProviders.activeAccountIDs, ["media-account"])
        XCTAssertFalse(harness.state.profileSettings.navigationStyleModel.showsLiveTV)
    }

    func testAddingIPTVCannotOverwriteAnUnreadableProfileSelection() throws {
        let secrets = AdmissionMembershipStore()
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true, profileSecrets: secrets)
        harness.profiles.setActiveAccountIDs(["media-account"], for: harness.profiles.activeProfileID)
        harness.state.bootstrap()
        harness.state.profileSettings.navigationStyleModel.showsLiveTV = false
        secrets.failMembershipReads = true
        harness.profiles.setActiveAccountIDs(["media-account"], for: harness.profiles.activeProfileID)
        let session = UserSession(
            server: MediaServer(id: "playlist", name: "Live channels",
                                baseURL: URL(string: "https://playlist.example")!, provider: .iptv),
            userID: "playlist-user", userName: "IPTV", deviceID: "device", accessToken: "fixture"
        )

        XCTAssertFalse(harness.state.didAuthenticate(session))
        XCTAssertFalse(harness.state.profileSettings.navigationStyleModel.showsLiveTV)
        XCTAssertTrue(harness.state.accountsProviders.navigationAccounts.isEmpty)

        secrets.failMembershipReads = false
        harness.profiles.retryUnconfirmedAccountSelections()
        XCTAssertEqual(harness.profiles.storedActiveAccountIDs(for: harness.profiles.activeProfileID), ["media-account"])
        harness.state.accountsProviders.reloadAccounts()
        XCTAssertTrue(harness.state.didAuthenticate(session, activateIPTVAccount: true))
        XCTAssertTrue(harness.state.profileSettings.navigationStyleModel.showsLiveTV)
        XCTAssertTrue(harness.state.accountsProviders.activeAccountIDs.contains(Account.stableID(for: session)))
    }

    func testExplicitlyAddingPreviouslySavedIPTVSelectsItWithoutDuplicatingTheAccount() throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        let session = UserSession(
            server: MediaServer(id: "playlist", name: "Live channels",
                                baseURL: URL(string: "https://playlist.example")!, provider: .iptv),
            userID: "playlist-user", userName: "IPTV", deviceID: "device", accessToken: "fixture"
        )
        let id = Account.stableID(for: session)
        try harness.accounts.add(Account(id: id, from: session), token: "fixture")
        harness.profiles.setActiveAccountIDs(["media-account"], for: harness.profiles.activeProfileID)
        let other = harness.profiles.add(name: "Other", activeAccountIDs: ["media-account"])
        harness.state.bootstrap()
        harness.state.profileSettings.navigationStyleModel.showsLiveTV = false

        XCTAssertTrue(harness.state.didAuthenticate(session, activateIPTVAccount: true))

        XCTAssertEqual(harness.accounts.loadAccounts().filter { $0.id == id }.count, 1)
        XCTAssertTrue(harness.state.accountsProviders.liveTVServerChoices.contains { $0.id == id })
        XCTAssertEqual(harness.profiles.storedActiveAccountIDs(for: other.id), ["media-account"])
        XCTAssertTrue(harness.state.profileSettings.navigationStyleModel.showsLiveTV)
        XCTAssertTrue(NavigationLibraryLayoutStore(defaults: harness.defaults).load()
            .shownKeys.contains(NavigationLibraryLayout.liveTVKey))
    }

    func testNormalLastAccountSignOutStillOnboards() throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        harness.state.bootstrap()
        XCTAssertEqual(harness.state.state, .ready)
        harness.state.removeAccount(id: "media-account")
        XCTAssertFalse(harness.state.canEnterApp)
        XCTAssertEqual(harness.state.state, .onboarding(.selectingServer, canReturnToApp: false))
    }

    func testSuccessfulIPTVSetupKeepsSessionAndProfileThenSurvivesFinalLogout() throws {
        let harness = try makeHarness(profileSetupComplete: true, withAccount: true)
        harness.state.bootstrap()
        let profile = harness.profiles.activeProfile
        let rememberedSelection = harness.profiles.hasRememberedSelection
        harness.state.profileSettings.navigationStyleModel.showsLiveTV = false
        XCTAssertTrue(harness.state.recordSuccessfulIPTVSetup())
        XCTAssertTrue(harness.state.profileSettings.navigationStyleModel.showsLiveTV)
        XCTAssertEqual(harness.state.state, .ready)
        XCTAssertEqual(harness.profiles.activeProfile, profile)
        XCTAssertEqual(harness.profiles.hasRememberedSelection, rememberedSelection)
        XCTAssertFalse(harness.state.pendingStandaloneLiveTVEntry)
        XCTAssertTrue(harness.profiles.firstRunProfileSetupComplete)

        harness.state.removeAccount(id: "media-account")

        XCTAssertEqual(harness.state.state, .ready)
        XCTAssertTrue(harness.state.canEnterApp)
        XCTAssertFalse(harness.state.pendingStandaloneLiveTVEntry)
        XCTAssertTrue(AppAdmissionStore(defaults: harness.defaults).loadStandaloneChoice())
    }

    func testInterruptedStandaloneProfileSetupPreservesLaunchLockGate() throws {
        let harness = try makeHarness(standalone: true)
        var profile = harness.profiles.activeProfile
        profile.replaceLock(with: try XCTUnwrap(ProfileLock.make(pin: "1234", iterations: 64)))
        harness.profiles.update(profile)
        harness.state.bootstrap()
        XCTAssertEqual(harness.state.state, .onboarding(.confirmProfile, canReturnToApp: true))
        XCTAssertTrue(harness.state.profileFlow.isChoosingProfile)
        XCTAssertTrue(harness.state.profileFlow.activeProfileAwaitsUnlock)
        harness.state.profileFlow.switchProfile(to: profile.id)
        XCTAssertEqual(harness.state.profileFlow.pendingLockedProfile?.id, profile.id)
        XCTAssertFalse(harness.profiles.firstRunProfileSetupComplete)
    }

    func testForegroundCredentialRecoveryCannotSkipProfileUnlockDuringLaunch() async throws {
        let secrets = AdmissionMembershipStore()
        let harness = try makeHarness(
            profileSetupComplete: true, withAccount: true, profileSecrets: secrets
        )
        var profile = harness.profiles.activeProfile
        profile.replaceLock(with: try XCTUnwrap(ProfileLock.make(pin: "1234", iterations: 64)))
        harness.profiles.update(profile)
        secrets.failMembershipReads = true
        harness.profiles.setActiveAccountIDs(["media-account"], for: profile.id)
        XCTAssertTrue(harness.profiles.unconfirmedAccountSelectionProfileIDs.contains(profile.id))
        XCTAssertEqual(harness.state.state, .launching)

        secrets.failMembershipReads = false
        harness.state.retryUnconfirmedCredentials()
        XCTAssertFalse(harness.profiles.unconfirmedAccountSelectionProfileIDs.contains(profile.id))
        XCTAssertEqual(harness.state.state, .launching, "Foreground recovery must not bypass the launch task")
        XCTAssertFalse(harness.state.isLiveTVProfileAuthorized)

        if case .launching = harness.state.state { harness.state.bootstrap() }
        XCTAssertEqual(harness.state.state, .ready)
        XCTAssertTrue(harness.state.profileFlow.isChoosingProfile)
        harness.state.profileFlow.switchProfile(to: profile.id)
        let incorrect = await harness.state.profileFlow.submitProfileLockPIN("0000")
        XCTAssertFalse(incorrect)
        XCTAssertFalse(harness.state.isLiveTVProfileAuthorized)
        let accepted = await harness.state.profileFlow.submitProfileLockPIN("1234")
        XCTAssertTrue(accepted)
        XCTAssertFalse(harness.state.profileFlow.isChoosingProfile)
        XCTAssertTrue(harness.state.isLiveTVProfileAuthorized)
    }

    func testStandaloneEntryUsesExistingProfileAndSkipsServerOnlySteps() throws {
        let harness = try makeHarness()
        harness.state.bootstrap()
        let existingProfile = harness.profiles.activeProfile

        XCTAssertTrue(harness.state.enterStandalonePlayback())
        XCTAssertTrue(harness.state.canEnterApp)
        XCTAssertTrue(harness.state.pendingStandaloneLiveTVEntry)
        XCTAssertTrue(harness.state.accountsProviders.accounts.isEmpty)
        XCTAssertEqual(harness.profiles.activeProfile, existingProfile)
        XCTAssertFalse(harness.profiles.firstRunProfileSetupComplete)
        XCTAssertEqual(harness.state.state, .onboarding(.confirmProfile, canReturnToApp: true))

        harness.state.confirmFirstRunProfile()
        XCTAssertEqual(harness.state.state, .onboarding(.selectTheme, canReturnToApp: true))
        harness.state.finishThemeSelection()
        XCTAssertEqual(harness.state.state, .onboarding(.selectNavigation, canReturnToApp: true))
        harness.state.finishNavigationSelection()
        XCTAssertEqual(harness.state.state, .ready)
        XCTAssertTrue(harness.state.pendingStandaloneLiveTVEntry)
        XCTAssertTrue(harness.state.consumeStandaloneLiveTVEntryIntent())
        XCTAssertFalse(harness.state.consumeStandaloneLiveTVEntryIntent())
    }

    func testStoredStandaloneChoiceRestoresWithoutAccounts() throws {
        let harness = try makeHarness(standalone: true, profileSetupComplete: true)
        harness.state.bootstrap()
        XCTAssertEqual(harness.state.state, .ready)
        XCTAssertTrue(harness.state.canEnterApp)
        XCTAssertTrue(harness.state.accountsProviders.homeAccounts.isEmpty)
        XCTAssertFalse(harness.state.pendingStandaloneLiveTVEntry)
    }

    func testUnfinishedStandaloneConfirmationResumesOnLaunch() throws {
        let harness = try makeHarness(standalone: true)
        harness.state.bootstrap()
        XCTAssertEqual(harness.state.state, .onboarding(.confirmProfile, canReturnToApp: true))
        XCTAssertFalse(harness.profiles.firstRunProfileSetupComplete)
    }

    func testLastAccountRemovalRetainsStandaloneAdmission() throws {
        let harness = try makeHarness(
            standalone: true,
            profileSetupComplete: true,
            withAccount: true
        )
        harness.state.bootstrap()
        harness.state.removeAccount(id: "media-account")
        XCTAssertTrue(harness.state.accountsProviders.accounts.isEmpty)
        XCTAssertTrue(harness.state.canEnterApp)
        XCTAssertEqual(harness.state.state, .ready)
        XCTAssertTrue(AppAdmissionStore(defaults: harness.defaults).loadStandaloneChoice())
    }

    func testSignOutAllRetainsStandaloneAdmission() throws {
        let harness = try makeHarness(
            standalone: true,
            profileSetupComplete: true,
            withAccount: true
        )
        harness.state.bootstrap()
        harness.state.signOutAll()
        XCTAssertTrue(harness.state.accountsProviders.accounts.isEmpty)
        XCTAssertEqual(harness.state.state, .ready)
        XCTAssertTrue(harness.state.allowsStandalonePlayback)
    }

    func testStandaloneProfileSwitchKeepsAdmissionAndLockGate() async throws {
        let harness = try makeHarness(standalone: true, profileSetupComplete: true)
        var locked = harness.profiles.add(name: "Locked")
        locked.replaceLock(with: try XCTUnwrap(ProfileLock.make(pin: "1234", iterations: 64)))
        harness.profiles.update(locked)
        let firstID = harness.profiles.activeProfileID
        harness.state.bootstrap()
        harness.state.profileFlow.switchProfile(to: locked.id)
        XCTAssertEqual(harness.state.profileFlow.pendingLockedProfile?.id, locked.id)
        XCTAssertEqual(harness.profiles.activeProfileID, firstID)
        XCTAssertEqual(harness.state.state, .ready)
        XCTAssertTrue(harness.state.canEnterApp)
        XCTAssertTrue(harness.state.profileFlow.isChoosingProfile)
        let accepted = await harness.state.profileFlow.submitProfileLockPIN("1234")
        XCTAssertTrue(accepted)
        XCTAssertEqual(harness.profiles.activeProfileID, locked.id)
        XCTAssertEqual(harness.state.state, .ready)
        XCTAssertTrue(harness.state.canEnterApp)
        XCTAssertTrue(AppAdmissionStore(defaults: harness.defaults).loadStandaloneChoice())
    }

    func testStandaloneAdmissionDoesNotUnlockParentalSwitch() throws {
        let harness = try makeHarness(standalone: true, profileSetupComplete: true)
        let adult = harness.profiles.activeProfile
        let child = harness.profiles.add(name: "Child", isKidsProfile: true)
        harness.profiles.setParentalPIN(
            try XCTUnwrap(ParentalPIN.make(pin: "2468", iterations: 64))
        )
        harness.profiles.select(child.id)
        harness.state.bootstrap()

        harness.state.profileFlow.switchProfile(to: adult.id)

        XCTAssertEqual(harness.state.profileFlow.pendingParentalSwitch?.id, adult.id)
        XCTAssertEqual(harness.profiles.activeProfileID, child.id)
        XCTAssertTrue(harness.profiles.enforcesKidsRestrictions)
        XCTAssertTrue(harness.state.canEnterApp)
        harness.state.profileFlow.cancelParentalSwitch()
        XCTAssertEqual(harness.profiles.activeProfileID, child.id)
        XCTAssertEqual(harness.state.state, .ready)
    }

    func testStandaloneLockedProfileStillRequiresSelectionAtLaunch() throws {
        let harness = try makeHarness(standalone: true, profileSetupComplete: true)
        var profile = harness.profiles.activeProfile
        profile.replaceLock(with: try XCTUnwrap(ProfileLock.make(pin: "1234", iterations: 64)))
        harness.profiles.update(profile)
        harness.state.bootstrap()
        XCTAssertEqual(harness.state.state, .ready)
        XCTAssertTrue(harness.state.profileFlow.isChoosingProfile)
        XCTAssertFalse(harness.state.profileFlow.isProfileSelectionCancelable)
    }

    func testDiagnosticFirstRunResetClearsStandaloneChoice() async throws {
        let harness = try makeHarness(
            standalone: true, profileSetupComplete: true, profileSecrets: InMemorySecureStore()
        )
        let fixture = try await makeLastSeenResetFixture(harness: harness)
        let preResetProfileIDs = harness.profiles.profiles.map(\.id)
        var erasedProfileIDs: [[String]] = []
        harness.state.eraseLiveTVLastSeen = { profileIDs in
            erasedProfileIDs.append(profileIDs)
            try LiveTVLastSeenStore.erase(
                profileIDs: profileIDs, directory: fixture.directory, secureStore: fixture.secrets
            )
        }
        harness.state.bootstrap()

        XCTAssertTrue(harness.state.resetToFirstRunForDebugging())

        XCTAssertEqual(erasedProfileIDs, [preResetProfileIDs])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.path))
        for key in fixture.keys { XCTAssertNil(try fixture.secrets.readString(for: key)) }
        XCTAssertEqual(try fixture.secrets.readString(for: "unrelated.catalog.key"), "keep")
        XCTAssertEqual(harness.profiles.profiles.count, 1)
        XCTAssertEqual(harness.profiles.activeProfileID, ProfileStore.defaultProfileID)
        XCTAssertFalse(harness.profiles.firstRunProfileSetupComplete)
        XCTAssertFalse(AppAdmissionStore(defaults: harness.defaults).loadStandaloneChoice())
        XCTAssertFalse(harness.state.canEnterApp)
        XCTAssertFalse(harness.state.allowsStandalonePlayback)
        XCTAssertFalse(harness.state.pendingStandaloneLiveTVEntry)
        XCTAssertEqual(harness.state.state, .onboarding(.selectingServer, canReturnToApp: false))
    }

    func testDiagnosticFirstRunResetPreservesAdmissionWhenLastSeenErasureThrows() async throws {
        let harness = try makeHarness(
            standalone: true, profileSetupComplete: true, withAccount: true, profileSecrets: InMemorySecureStore()
        )
        let fixture = try await makeLastSeenResetFixture(harness: harness)
        let preResetProfileIDs = harness.profiles.profiles.map(\.id)
        let activeProfileID = harness.profiles.activeProfileID
        var erasedProfileIDs: [[String]] = []
        harness.state.eraseLiveTVLastSeen = { profileIDs in
            erasedProfileIDs.append(profileIDs)
            try LiveTVLastSeenStore.erase(
                profileIDs: profileIDs, directory: fixture.directory, secureStore: fixture.secrets
            )
        }
        fixture.secrets.rejectRemovals = true
        harness.state.bootstrap()

        XCTAssertFalse(harness.state.resetToFirstRunForDebugging())

        XCTAssertEqual(erasedProfileIDs, [preResetProfileIDs])
        XCTAssertEqual(fixture.secrets.rejectedRemovalCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.path))
        for key in fixture.keys { XCTAssertNotNil(try fixture.secrets.readString(for: key)) }
        XCTAssertEqual(try fixture.secrets.readString(for: "unrelated.catalog.key"), "keep")
        XCTAssertTrue(harness.state.accountsProviders.accounts.isEmpty)
        XCTAssertEqual(harness.profiles.profiles.map(\.id), preResetProfileIDs)
        XCTAssertEqual(harness.profiles.activeProfileID, activeProfileID)
        XCTAssertTrue(harness.profiles.firstRunProfileSetupComplete)
        XCTAssertTrue(AppAdmissionStore(defaults: harness.defaults).loadStandaloneChoice())
        XCTAssertTrue(harness.state.canEnterApp)
        XCTAssertTrue(harness.state.allowsStandalonePlayback)
        XCTAssertEqual(harness.state.state, .ready)
    }

    private func makeLastSeenResetFixture(harness: Harness) async throws -> (
        directory: URL, secrets: AdmissionCatalogSecrets, keys: [String]
    ) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppAdmissionLastSeen.\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }
        let secrets = AdmissionCatalogSecrets()
        try secrets.setString("keep", for: "unrelated.catalog.key")
        let retained = harness.profiles.add(name: "Retained snapshot")
        let evicted = harness.profiles.add(name: "Evicted snapshot")
        harness.profiles.select(retained.id)
        let channel = LiveTVChannel(
            id: "fixture-channel", number: 1, name: "Fixture channel", category: "News",
            symbol: "tv", accent: 0, source: .iptv, tagline: ""
        )
        let snapshot = LiveTVLastSeenSnapshot(
            sources: [.init(
                sourceID: "fixture-source", accountID: "fixture-account", kind: .iptv,
                entries: [.init(nativeID: "native-channel", channel: channel)], viewerScopeID: "fixture-viewer"
            )],
            browse: .init(categories: ["News"], categoryCounts: ["News": 1], totalCount: 1)
        )
        var files: [URL] = []
        var keys: [String] = []
        for profileID in [retained.id, evicted.id] {
            let store = LiveTVLastSeenStore(profileID: profileID, directory: directory, secureStore: secrets)
            await store.save(snapshot)
            let loaded = await store.load()
            XCTAssertEqual(loaded, snapshot, "A failed save must not make erasure pass vacuously")
            let contents = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            let file = try XCTUnwrap(contents.first { !files.contains($0) })
            let key = "liveTV.lastSeen." + file.deletingPathExtension().lastPathComponent + ".key"
            XCTAssertNotNil(try secrets.readString(for: key))
            files.append(file)
            keys.append(key)
        }
        try FileManager.default.removeItem(at: files[1])
        XCTAssertTrue(FileManager.default.fileExists(atPath: files[0].path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files[1].path))
        return (directory, secrets, keys)
    }
}

private final class AdmissionCatalogSecrets: SecureStoring, @unchecked Sendable {
    private let storage = InMemorySecureStore()
    private let lock = NSLock()
    private var rejectsRemoval = false
    private var rejectedRemovals = 0

    var rejectRemovals: Bool {
        get { lock.withLock { rejectsRemoval } }
        set { lock.withLock { rejectsRemoval = newValue } }
    }
    var rejectedRemovalCount: Int { lock.withLock { rejectedRemovals } }

    func setString(_ value: String, for key: String) throws { try storage.setString(value, for: key) }
    func string(for key: String) -> String? { storage.string(for: key) }
    func readString(for key: String) throws -> String? { try storage.readString(for: key) }
    func removeValue(for key: String) throws {
        try lock.withLock {
            if rejectsRemoval {
                rejectedRemovals += 1
                throw CocoaError(.fileWriteNoPermission)
            }
            try storage.removeValue(for: key)
        }
    }
}
