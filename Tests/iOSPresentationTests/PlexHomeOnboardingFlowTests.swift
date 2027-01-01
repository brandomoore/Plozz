#if os(iOS)
import CoreModels
import CoreUI
import FeatureAuth
import XCTest
@testable import AppRuntime
@testable import AppShelliOS
@testable import ProviderPlex

@MainActor
final class PlexHomeOnboardingFlowTests: XCTestCase {
    func testStandaloneProfileCanPauseResumeAndSkipItsSource() async throws {
        let suite = "StandaloneProfileSource.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let admission = AppAdmissionStore(defaults: defaults)
        admission.recordStandaloneChoice()
        let profileStore = ProfileStore(defaults: defaults)
        profileStore.setFirstRunProfileSetupComplete(true)
        let app = PlozziOSAppModel(appAdmissionStore: admission,
                                   accountStore: AccountStore(secureStore: InMemorySecureStore()), profileStore: profileStore,
                                   profileSetupCheckpoints: .init(defaults: defaults))
        app.saveProfile(.init(id: nil, name: "Viewer", avatarSymbol: "person", colorIndex: 0))
        for _ in 0..<200 where app.profileOnboardingStep == nil { await Task.yield() }
        let id = app.profiles.activeProfileID
        app.pauseProfileSetup(from: .source, generation: app.profiles.selectionGeneration)
        XCTAssertTrue(app.mustChooseProfile)
        app.resumeProfileOnboardingIfNeeded()
        XCTAssertNil(app.profileOnboardingStep)
        XCTAssertTrue(app.profiles.activeProfile.needsSetup)
        app.selectProfile(id)
        app.resumeProfileOnboardingIfNeeded()
        XCTAssertEqual(app.profileOnboardingStep, .source)
        app.skipProfileSource(generation: app.profiles.selectionGeneration)
        XCTAssertEqual(app.profileOnboardingStep, .seerr)
        XCTAssertFalse(app.profiles.activeProfile.needsSetup)
        XCTAssertEqual(app.profiles.storedActiveAccountIDs(for: id), [])
        app.advanceProfileOnboarding()
        app.advanceProfileOnboarding()
        XCTAssertEqual(app.profileOnboardingStep, .lockOffer)
        app.goBackInProfileSetup(from: .lockOffer, generation: app.profiles.selectionGeneration)
        XCTAssertEqual(app.profileOnboardingStep, .theme)
        app.pauseProfileSetup(from: .theme, generation: app.profiles.selectionGeneration)

        let relaunched = PlozziOSAppModel(appAdmissionStore: admission,
                                         accountStore: AccountStore(secureStore: InMemorySecureStore()), profileStore: profileStore,
                                         profileSetupCheckpoints: .init(defaults: defaults))
        relaunched.selectProfile(id)
        relaunched.resumeProfileOnboardingIfNeeded()
        XCTAssertEqual(relaunched.profileOnboardingStep, .lockOffer, "Close resumes the first unfinished step, not the revisited one.")
        relaunched.advanceProfileOnboarding()
        relaunched.resumeProfileOnboardingIfNeeded()
        XCTAssertNil(relaunched.profileOnboardingStep)
    }

    func testUnfinishedSourceSetupWaitsForTheLaunchProfilePicker() throws {
        let suite = "ResumeProfileSource.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ProfileStore(defaults: defaults)
        let profiles = ProfilesModel(store: store)
        profiles.markFirstRunProfileSetupComplete()
        let viewer = profiles.add(name: "Viewer", activeAccountIDs: [], isAwaitingSetup: true)
        profiles.select(viewer.id)
        let app = PlozziOSAppModel(appAdmissionStore: AppAdmissionStore(defaults: defaults),
                                   accountStore: AccountStore(secureStore: InMemorySecureStore()), profileStore: store)
        app.resumeProfileOnboardingIfNeeded()
        XCTAssertNil(app.profileOnboardingStep)
        app.selectProfile(viewer.id)
        app.resumeProfileOnboardingIfNeeded()
        XCTAssertEqual(app.profileOnboardingStep, .source)
    }

    func testNewProfileConnectsKnownPlexLoginAsChosenViewer() async throws {
        let suite = "PlexNewProfileSource.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let admission = AppAdmissionStore(defaults: defaults)
        admission.recordStandaloneChoice()
        let account = Account(server: .init(id: "server", name: "Server", baseURL: URL(string: "https://plex.invalid")!,
                                            provider: .plex), userID: "owner", userName: "Owner", deviceID: "fixture")
        try store.add(account, token: "fixture")
        let profileStore = ProfileStore(defaults: defaults)
        profileStore.setFirstRunProfileSetupComplete(true)
        func makeApp() -> PlozziOSAppModel {
            PlozziOSAppModel(appAdmissionStore: admission,
                             accountStore: store, profileStore: profileStore,
                             profileSetupCheckpoints: .init(defaults: defaults))
        }
        var app = makeApp()
        let original = app.profiles.activeProfileID
        app.profiles.setActiveAccountIDs([account.id], for: original)
        let viewer = PlexHomeUser(id: "viewer", name: "Plex Viewer", requiresPIN: false)
        let roster: [PlexHomeUser] =
            [PlexHomeUser(id: "admin", name: "Admin", requiresPIN: true, isAdmin: true), viewer]
        app.plexHomeUsers.plexHomeUsersFetch = { _, _ in roster }
        app.saveProfile(.init(id: nil, name: "My profile", avatarSymbol: "person", colorIndex: 0))
        for _ in 0..<200 where app.profileOnboardingStep == nil { await Task.yield() }
        let profileID = app.profiles.activeProfileID
        app.skipProfileSource(generation: app.profiles.selectionGeneration)
        XCTAssertEqual(app.profileOnboardingStep, .seerr)
        XCTAssertFalse(app.profiles.activeProfile.needsSetup)
        app.goBackInProfileSetup(from: .seerr, generation: app.profiles.selectionGeneration)
        XCTAssertEqual(app.profileOnboardingStep, .source)
        app.beginManagedServerPresentation()
        XCTAssertTrue(app.persist([account.session(token: "fixture")]))
        app.finishManagedServerPresentation()
        for _ in 0..<200 where app.plexHomeUsers.pendingPlexUserSelection == nil { await Task.yield() }
        let oldRequest = try XCTUnwrap(app.plexHomeUsers.pendingPlexUserSelection).id
        app.leaveSetupPlexSelection(oldRequest, generation: app.profiles.selectionGeneration, close: false)
        XCTAssertNil(app.plexHomeUsers.pendingPlexUserSelection)
        XCTAssertTrue(app.accountsProviders.navigationAccounts.isEmpty)
        XCTAssertTrue(app.resumeStagedSetupPlex(generation: app.profiles.selectionGeneration))
        for _ in 0..<200 where app.plexHomeUsers.pendingPlexUserSelection == nil { await Task.yield() }
        let current = try XCTUnwrap(app.plexHomeUsers.pendingPlexUserSelection)
        app.leaveSetupPlexSelection(oldRequest, generation: app.profiles.selectionGeneration, close: true)
        XCTAssertEqual(app.plexHomeUsers.pendingPlexUserSelection?.id, current.id)
        app.leaveSetupPlexSelection(current.id, generation: app.profiles.selectionGeneration, close: true)
        XCTAssertTrue(app.mustChooseProfile)
        app = makeApp()
        app.plexHomeUsers.plexHomeUsersFetch = { _, _ in roster }
        app.plexHomeUsers.plexHomeUserSwitch = { _, _, _, _ in "viewer-cloud" }
        app.plexHomeUsers.plexServerTokenResolve = { _, _, _ in "viewer-server" }
        app.selectProfile(profileID)
        app.resumeProfileOnboardingIfNeeded()
        for _ in 0..<200 where app.plexHomeUsers.pendingPlexUserSelection == nil { await Task.yield() }
        XCTAssertEqual(app.plexHomeUsers.pendingPlexUserSelection?.users, roster)
        XCTAssertTrue(app.accountsProviders.navigationAccounts.isEmpty)
        XCTAssertEqual(app.importPlexHomeProfilesDuringOnboarding(), .chooseViewer)
        XCTAssertTrue(app.selectPlexUserDuringOnboarding(viewer, addAllProfiles: true))
        for _ in 0..<200 where app.pendingLibrarySelection == nil { await Task.yield() }
        await app.plexHomeUsers.waitForPlexPINRequirementCheck()
        XCTAssertEqual(app.pendingLibrarySelection?.accountIDs, [account.id])
        app.completeLibrarySelection()
        XCTAssertEqual(app.profileOnboardingStep, .seerr)
        XCTAssertNil(app.pendingFirstRunStep)
        XCTAssertEqual(app.profiles.activeProfileID, profileID)
        XCTAssertEqual(app.profiles.activeProfile.name, "My profile")
        XCTAssertEqual(app.profiles.profiles.count, 3, "Only the other Plex viewer needs a new profile.")
        XCTAssertEqual(app.profiles.activeProfile.homeUserBinding(forPlexAccount: account.id)?.homeUserID, viewer.id)
        XCTAssertEqual(app.profiles.storedActiveAccountIDs(for: original), [account.id])
    }

    func testSettingsAddOfKnownPlexWithoutHomeConnectsOnlyTheInitiatingProfile() async throws {
        let suite = "PlexSettingsAdd.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let account = Account(server: .init(id: "server", name: "Server", baseURL: URL(string: "https://plex.invalid")!,
                                            provider: .plex), userID: "owner", userName: "Owner", deviceID: "fixture")
        try store.add(account, token: "fixture")
        let profileStore = ProfileStore(defaults: defaults)
        let profiles = ProfilesModel(store: profileStore)
        profiles.markFirstRunProfileSetupComplete()
        let original = profiles.activeProfileID
        profiles.setActiveAccountIDs([account.id], for: original)
        let viewer = profiles.add(name: "Viewer", isAwaitingSetup: false)
        let other = profiles.add(name: "Other", isAwaitingSetup: false)
        profiles.select(viewer.id)
        let app = PlozziOSAppModel(appAdmissionStore: AppAdmissionStore(defaults: defaults), accountStore: store,
                                   profileStore: profileStore)
        defer { app.downloads.beginProfileTransition() }
        app.selectProfile(viewer.id)
        app.plexHomeUsers.plexHomeUsersFetch = { _, _ in [] }
        app.beginManagedServerPresentation()
        XCTAssertTrue(app.persist([account.session(token: "fixture")]))
        app.finishManagedServerPresentation()
        for _ in 0..<200 where app.pendingLibrarySelection == nil { await Task.yield() }
        XCTAssertEqual(app.pendingLibrarySelection?.accountIDs, [account.id])
        app.completeLibrarySelection()
        XCTAssertEqual(app.accountsProviders.navigationAccounts.map(\.id), [account.id])
        XCTAssertEqual(try app.profiles.confirmedSourceMembership(for: viewer.id), [account.id])
        XCTAssertEqual(try app.profiles.confirmedSourceMembership(for: original), [account.id])
        XCTAssertEqual(try app.profiles.confirmedSourceMembership(for: other.id), [])
        XCTAssertEqual(store.loadAccounts().count, 1)
    }

    func testSettingsAddsSharedPlexServerUnderIndependentLogin() async throws {
        let suite = "PlexSharedLogin.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "shared", name: "Server", baseURL: URL(string: "https://plex.invalid")!, provider: .plex)
        let owner = Account(server: server, userID: "owner", userName: "Owner", deviceID: "fixture")
        try store.add(owner, token: "owner-token")
        let profileStore = ProfileStore(defaults: defaults)
        let profiles = ProfilesModel(store: profileStore)
        profiles.markFirstRunProfileSetupComplete()
        let original = profiles.activeProfileID
        profiles.setActiveAccountIDs([owner.id], for: original)
        let viewer = profiles.add(name: "Friend", activeAccountIDs: [], isAwaitingSetup: false)
        profiles.select(viewer.id)
        let app = PlozziOSAppModel(appAdmissionStore: AppAdmissionStore(defaults: defaults), accountStore: store,
                                   profileStore: profileStore)
        defer { app.downloads.beginProfileTransition() }
        app.selectProfile(viewer.id)
        app.plexHomeUsers.plexHomeUsersFetch = { token, _ in
            guard token == "friend-cloud" else { throw AppError.unauthorized }
            return []
        }
        var session = UserSession(server: server, userID: "friend", userName: "Friend", deviceID: "fixture",
                                  accessToken: "friend-server")
        session.plexAccountToken = "friend-cloud"
        let id = Account.stableID(for: session)
        app.beginManagedServerPresentation()
        XCTAssertTrue(app.persist([session]))
        app.finishManagedServerPresentation()
        let deadline = ContinuousClock.now + .seconds(3)
        while app.pendingLibrarySelection == nil, app.accountError == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(app.accountError)
        XCTAssertEqual(app.pendingLibrarySelection?.accountIDs, [id])
        XCTAssertEqual(app.plexHomeUsers.resolvedToken(for: id), "friend-server")
        let provider = try XCTUnwrap(app.accountsProviders.provider(forAccountID: id) as? PlexProvider)
        let cloud = try await provider.client.resolvingAccountToken()
        XCTAssertEqual(cloud.discoverImageURL(path: "/library/metadata/1/thumb")?.query, "X-Plex-Token=friend-cloud")
        XCTAssertEqual(try app.profiles.confirmedSourceMembership(for: viewer.id), [id])
        XCTAssertEqual(try app.profiles.confirmedSourceMembership(for: original), [owner.id])
    }

    func testDeselectingTheLastSourceDismissesLibrariesWithoutStrandingSetup() async throws {
        for standalone in [false, true] {
            let suite = "ProfileLibrarySelection.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let admission = AppAdmissionStore(defaults: defaults)
            if standalone { admission.recordStandaloneChoice() }
            let profileStore = ProfileStore(defaults: defaults)
            profileStore.setFirstRunProfileSetupComplete(true)
            let app = PlozziOSAppModel(appAdmissionStore: admission,
                                       accountStore: AccountStore(secureStore: InMemorySecureStore()), profileStore: profileStore)
            app.saveProfile(.init(id: nil, name: "Viewer", avatarSymbol: "person", colorIndex: 0))
            for _ in 0..<200 where app.profileOnboardingStep == nil { await Task.yield() }
            let session = UserSession(server: .init(id: "media", name: "Media", baseURL: URL(string: "https://media.invalid")!,
                                                    provider: .jellyfin), userID: "viewer", userName: "Viewer",
                                      deviceID: "fixture", accessToken: "fixture")
            XCTAssertTrue(app.persist([session]))
            for _ in 0..<200 where app.pendingLibrarySelection == nil { await Task.yield() }
            let accountID = try XCTUnwrap(app.pendingLibrarySelection?.accountIDs.first)
            app.setAccount(accountID, enabled: false, for: app.profiles.activeProfileID)
            app.completeLibrarySelection()
            XCTAssertNil(app.pendingLibrarySelection)
            XCTAssertEqual(app.profileOnboardingStep, standalone ? .seerr : .source)
            XCTAssertEqual(app.profiles.activeProfile.needsSetup, !standalone)
        }
    }

    func testRepeatSignInRecoversSelectedServerWithoutBorrowingAnotherViewersIdentity() async throws {
        try await verifySelectedServerRecovery(afterDeclineAndRelink: true)
    }

    func testUpgradeUnlocksSelectedServerWithoutSigningInAgain() async throws {
        try await verifySelectedServerRecovery(afterDeclineAndRelink: false)
    }

    private func verifySelectedServerRecovery(afterDeclineAndRelink: Bool) async throws {
        let suite = "PlexReconnect.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let account = Account(server: .init(id: "server", name: "Server", baseURL: URL(string: "https://plex.invalid")!,
                                            provider: .plex), userID: "owner", userName: "Owner", deviceID: "fixture")
        try store.add(account, token: "same-owner-token")
        let profileStore = ProfileStore(defaults: defaults)
        let profiles = ProfilesModel(store: profileStore)
        profiles.markFirstRunProfileSetupComplete()
        let viewer = profiles.add(name: "Viewer", activeAccountIDs: [account.id], isAwaitingSetup: false)
        let other = profiles.add(name: "Other", activeAccountIDs: [account.id],
                                 plexHomeUserBindings: [account.id: .init(homeUserID: "other", name: "Other")])
        profiles.select(viewer.id)
        let app = PlozziOSAppModel(appAdmissionStore: AppAdmissionStore(defaults: defaults),
                                   accountStore: store, profileStore: profileStore)
        defer { app.downloads.beginProfileTransition() }
        app.selectProfile(viewer.id)
        XCTAssertTrue(app.accountsProviders.homeAccounts.isEmpty)
        let question = try XCTUnwrap(app.presentableIdentityQuestion)
        XCTAssertEqual(question.account.id, account.id)
        if afterDeclineAndRelink {
            app.declineIdentityPrompt(question)
            XCTAssertNil(app.pendingIdentityAccount)
            for _ in 0..<2 {
                XCTAssertTrue(app.persist([account.session(token: "same-owner-token")]))
                XCTAssertEqual(app.presentableIdentityQuestion?.account.id, account.id)
                XCTAssertTrue(app.accountsProviders.homeAccounts.isEmpty)
            }
        }

        let user = PlexHomeUser(id: "viewer", name: "Viewer", requiresPIN: true)
        app.plexHomeUsers.plexHomeUsersFetch = { _, _ in [user] }
        app.plexHomeUsers.plexHomeUserSwitch = { _, pin, _, _ in
            XCTAssertEqual(pin, "1234")
            return "viewer-cloud"
        }
        app.plexHomeUsers.plexServerTokenResolve = { _, _, _ in "viewer-server" }
        app.plexHomeUsers.setPlexHomeUserForActiveProfile(accountID: account.id, user: user)
        await app.plexHomeUsers.waitForPlexPINRequirementCheck()
        XCTAssertNil(app.plexHomeUsers.resolvedToken(for: account.id))
        app.plexHomeUsers.submitPlexPIN("1234")
        await app.plexHomeUsers.waitForPlexPINRequirementCheck()
        XCTAssertEqual(app.accountsProviders.homeAccounts.map(\.account.id), [account.id])
        XCTAssertEqual(app.plexHomeUsers.resolvedToken(for: account.id), "viewer-server")
        XCTAssertNil(app.pendingIdentityAccount)
        XCTAssertEqual(app.profiles.profiles.first { $0.id == other.id }, other)
    }

    func testManualICloudSetupReviewsCompletedProfileWithoutResettingIt() throws {
        let suite = "ManualICloudProfileSetup.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ProfileStore(defaults: defaults)
        store.setFirstRunProfileSetupComplete(true)
        let app = PlozziOSAppModel(
            accountStore: AccountStore(secureStore: InMemorySecureStore()), profileStore: store,
            profileSetupCheckpoints: .init(defaults: defaults)
        )
        let original = app.profiles.activeProfile
        XCTAssertFalse(original.needsSetup)
        app.resumeProfileOnboardingIfNeeded(manualICloudSetup: true)
        XCTAssertEqual(app.profileOnboardingID, original.id)
        XCTAssertEqual(app.profileOnboardingStep, .libraries)
        XCTAssertEqual(app.profiles.activeProfile, original)
        app.cancelProfileOnboarding()
        XCTAssertNil(app.profileOnboardingStep)
        XCTAssertEqual(app.profiles.activeProfile, original)
    }

    func testImportedSelectionRetargetsTheExistingSetupOwner() throws {
        let suite = "PlexHomeOnboardingOwnership.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ProfileStore(defaults: defaults)
        store.setFirstRunProfileSetupComplete(true)
        let accounts = AccountStore(secureStore: InMemorySecureStore())
        let plex = Account(server: .init(id: "plex", name: "Plex", baseURL: URL(string: "https://plex.invalid")!,
                                         provider: .plex), userID: "owner", userName: "Owner", deviceID: "fixture")
        try accounts.add(plex, token: "fixture")
        let app = PlozziOSAppModel(
            accountStore: accounts, profileStore: store, profileSetupCheckpoints: .init(defaults: defaults)
        )
        let previous = app.profiles.add(name: "Previous", isAwaitingSetup: true)
        app.selectProfile(previous.id)
        app.resumeProfileOnboardingIfNeeded()
        XCTAssertEqual(app.profileOnboardingID, previous.id)
        let selected = app.profiles.add(name: "Imported", activeAccountIDs: [plex.id], isAwaitingSetup: true)
        app.selectProfileForPlexOnboarding(selected.id) {}
        XCTAssertEqual(app.profileOnboardingID, selected.id)
        XCTAssertEqual(app.profileOnboardingStep, .libraries)
        app.advanceProfileOnboarding()
        XCTAssertEqual(app.profileBeingOnboarded?.id, selected.id)
        XCTAssertEqual(app.profileOnboardingStep, .seerr)
        XCTAssertTrue(app.profiles.profiles.first { $0.id == previous.id }?.needsSetup == true)
        XCTAssertFalse(app.profiles.activeProfile.needsSetup)
    }

    func testImportAllContinuesThroughLibrariesProfileAndAppearance() async throws {
        try await verifyImportAll(selectedIndex: 0)
        try await verifyImportAll(selectedIndex: 1)
    }

    private func verifyImportAll(selectedIndex: Int) async throws {
        let suite = "PlexHomeOnboardingFlow.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = PlozziOSAppModel(
            accountStore: AccountStore(secureStore: InMemorySecureStore()),
            profileStore: ProfileStore(defaults: defaults)
        )
        let users = [
            PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true, isAdmin: true),
            PlexHomeUser(id: "child", name: "Child", requiresPIN: false, isRestricted: true)
        ]
        app.plexHomeUsers.plexHomeUsersFetch = { _, _ in users }
        let authentication = AuthenticationGate()
        app.plexHomeUsers.plexHomeUserSwitch = { user, pin, _, _ in
            XCTAssertEqual(user, users[selectedIndex].id)
            XCTAssertEqual(pin, selectedIndex == 0 ? "2468" : nil)
            return await authentication.token()
        }
        app.plexHomeUsers.plexServerTokenResolve = { _, _, _ in "fixture-server" }
        let sessions = ["a", "b"].map {
            UserSession(
                server: MediaServer(
                    id: $0, name: $0, baseURL: URL(string: "https://\($0).example.invalid")!, provider: .plex
                ), userID: "owner", userName: "Owner", deviceID: "fixture", accessToken: "fixture-\($0)"
            )
        }
        XCTAssertTrue(app.persist(sessions))
        for _ in 0..<200 {
            if app.plexHomeUsers.pendingPlexUserSelection != nil { break }
            await Task.yield()
        }
        XCTAssertNotNil(app.plexHomeUsers.pendingPlexUserSelection)
        XCTAssertEqual(app.importPlexHomeProfilesDuringOnboarding(), .added)
        XCTAssertEqual(authentication.calls, 0, "Import must not authenticate other Home users.")
        XCTAssertEqual(app.profiles.profiles.count, 2, "Import precedes the viewer's choice.")
        let selectedID = try XCTUnwrap(app.plexHomeUsers.importedOnboardingProfileID(for: users[selectedIndex]))
        authentication.permits = true
        app.selectPlexUserDuringOnboarding(users[selectedIndex], addAllProfiles: true)
        XCTAssertEqual(app.profiles.activeProfileID, selectedID)
        XCTAssertEqual(app.profiles.profiles.first?.name, "Parent")
        for _ in 0..<200 {
            if app.pendingLibrarySelection != nil { break }
            await Task.yield()
        }
        XCTAssertNotNil(app.pendingLibrarySelection)
        XCTAssertNil(app.plexPINRequestForAppPresentation, "The library-selection surface owns its PIN prompt.")
        await app.plexHomeUsers.waitForPlexPINRequirementCheck()
        if selectedIndex == 0 {
            XCTAssertEqual(app.plexHomeUsers.plexPINEntryAvailability, .available)
            XCTAssertEqual(authentication.calls, 0)
            XCTAssertTrue(app.accountsProviders.resolvedAccounts(withIDs: sessions.map(Account.stableID(for:))).isEmpty)
            app.completeLibrarySelection()
            XCTAssertNotNil(app.pendingLibrarySelection, "A pending PIN cannot be bypassed by completing the picker.")
            app.plexHomeUsers.submitPlexPIN("2468")
        }
        await app.plexHomeUsers.waitForPlexPINRequirementCheck()
        await app.plexHomeUsers.waitForPlexPINRequirementCheck()
        XCTAssertNil(app.plexHomeUsers.pendingPlexPINRequest)
        XCTAssertEqual(app.accountsProviders.resolvedAccounts(withIDs: sessions.map(Account.stableID(for:))).count, 2)
        XCTAssertGreaterThan(authentication.calls, 0, "Authenticate the selected viewer before choosing libraries.")
        let callsBeforeAppearance = authentication.calls
        XCTAssertEqual(app.profiles.profiles.count, 2)
        XCTAssertFalse(app.profiles.firstRunProfileSetupComplete)
        XCTAssertNil(app.homeHeroSetup)
        app.completeLibrarySelection()
        XCTAssertEqual(app.pendingFirstRunStep, .confirmProfile)
        XCTAssertNil(app.homeHeroSetup)
        app.confirmFirstRunProfile()
        XCTAssertEqual(app.pendingFirstRunStep, .seerr)
        let warmup = try XCTUnwrap(app.homeHeroSetup)
        XCTAssertFalse(app.allowsHomeContentAccess)
        app.completeFirstRunSeerrSetup()
        XCTAssertEqual(app.pendingFirstRunStep, .theme)
        XCTAssertEqual(app.homeHeroSetup, warmup)
        app.finishFirstRunThemeSelection()
        XCTAssertNil(app.homeHeroSetup)
        XCTAssertNil(app.pendingFirstRunStep)
        XCTAssertTrue(app.profiles.firstRunProfileSetupComplete)
        XCTAssertFalse(app.profiles.activeProfile.needsSetup)
        if selectedIndex == 1 {
            XCTAssertEqual(app.profiles.activeNamespace, selectedID)
            XCTAssertTrue(try XCTUnwrap(app.profiles.profiles.first).needsSetup)
            XCTAssertEqual(app.settings.hero.effectiveSettings.sources,
                           [.continueWatching, .recentlyAdded, .randomFromLibrary, .watchlist])
        }
        await app.plexHomeUsers.waitForPlexPINRequirementCheck()
        await app.plexHomeUsers.waitForPlexPINRequirementCheck()
        XCTAssertNil(app.plexHomeUsers.pendingPlexPINRequest)
        XCTAssertEqual(authentication.calls, callsBeforeAppearance)
    }
}

@MainActor
private final class AuthenticationGate {
    var permits = false
    var calls = 0
    func token() -> String {
        XCTAssertTrue(permits, "Only the chosen viewer authenticates before library selection.")
        calls += 1
        return "fixture-cloud"
    }
}
#endif
