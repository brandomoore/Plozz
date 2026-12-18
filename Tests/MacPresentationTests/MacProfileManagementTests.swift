import CoreModels
import FeatureAuthCore
import ProviderPlex
import XCTest
@testable import AppShellMac

@MainActor
final class MacProfileManagementTests: XCTestCase {
    private func household() throws -> (MacSession, AccountStore, ProfileStore) {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let profiles = ProfileStore(defaults: defaults)
        profiles.setFirstRunProfileSetupComplete(true)
        return (MacSession(defaults: defaults, initialVolume: 0), AccountStore(secureStore: InMemorySecureStore()), profiles)
    }

    private func account(_ id: String, provider: ProviderKind, in store: AccountStore) throws -> Account {
        let server = MediaServer(id: id, name: id, baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: provider)
        return try store.registerAuthenticatedSession(.init(server: server, userID: "owner", userName: "Owner",
                                                            deviceID: "test", accessToken: "fixture")).account
    }

    func testLegacyMembershipFreezesOnceWithoutReplacingEmptySelectionsOrExistingSettings() throws {
        let (session, store, profiles) = try household()
        let first = try account("first", provider: .jellyfin, in: store)
        let excluded = try account("second", provider: .emby, in: store)
        store.setActiveAccountIDs([first.id])
        let original = Profile(id: ProfileStore.defaultProfileID, name: "Original", avatarEmoji: "🍿")
        let guest = Profile(name: "Guest")
        profiles.saveProfiles([original, guest])
        profiles.setActiveAccountIDs([], forProfile: guest.id)
        profiles.setActiveProfileID(original.id)
        session.restore { store }
        defer { session.library?.deactivate() }
        XCTAssertEqual(session.activeProfile, original)
        XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: original.id), [first.id])
        XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: guest.id), [])
        let viewer = try XCTUnwrap(session.viewer)
        XCTAssertNil(viewer.namespace)
        viewer.home.setEnabled(false, for: "\(first.id):movies")
        store.setActiveAccountIDs([excluded.id, first.id])
        let restored = MacSession(defaults: session.cloud.defaults)
        restored.restore { store }
        defer { restored.library?.deactivate() }
        XCTAssertEqual(restored.accounts.map(\.id), [first.id])
        XCTAssertFalse(try XCTUnwrap(restored.viewer).home.isEnabled("\(first.id):movies"))
        restored.select(profile: guest.id)
        XCTAssertTrue(restored.accounts.isEmpty)
        XCTAssertEqual(restored.viewer?.namespace, guest.id)
    }

    func testBoundViewerKeepsIdentityAndOnlyEditsOwnAppearanceAfterAuthorization() async throws {
        let (session, store, profiles) = try household()
        let source = try account("cinema", provider: .plex, in: store)
        let family = try account("family", provider: .jellyfin, in: store)
        let adult = Profile(name: "Adult")
        let binding = PlexHomeUserBinding(homeUserID: "kid", name: "Kid", requiresPIN: true, isManaged: true)
        let child = Profile(name: "Child", plexHomeUserBindings: [source.id: binding], isKidsProfile: true,
                            plexHomeImportIdentity: .init(ownerUserID: source.userID, homeUserID: "kid"))
        profiles.saveProfiles([adult, child])
        profiles.setActiveAccountIDs([source.id, family.id], forProfile: adult.id)
        profiles.setActiveAccountIDs([source.id, "offline"], forProfile: child.id)
        profiles.setActiveProfileID(adult.id)
        session.restore { store }
        defer { session.library?.deactivate() }
        let edit = try MacHousehold(session: session).edit(child)
        XCTAssertThrowsError(try edit.save(in: session, name: child.name, selected: ["offline"], kids: true))
        XCTAssertThrowsError(try edit.save(in: session, name: child.name, selected: [source.id], kids: true))
        try edit.save(in: session, name: "  Cinema  ", selected: [source.id, "offline", family.id], kids: true)
        XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: child.id), [source.id, "offline", family.id])
        let renamed = try XCTUnwrap(session.roster.first { $0.id == child.id })
        XCTAssertEqual(renamed.name, "Cinema")
        XCTAssertEqual(renamed.plexHomeUserBindings, child.plexHomeUserBindings)
        XCTAssertEqual(renamed.plexHomeImportIdentity, child.plexHomeImportIdentity)

        let http = StubHTTPClient()
        http.stub(pathSuffix: "/api/v2/home/users", json: #"{"users":[{"uuid":"kid","title":"Kid","restricted":true,"protected":true}]}"#)
        http.stub(pathSuffix: "/api/v2/home/users/kid/switch", json: #"{"authToken":"cloud-fixture"}"#)
        http.stub(pathSuffix: "/api/v2/resources", json: #"[{"clientIdentifier":"cinema","provides":"server","accessToken":"viewer-fixture"}]"#)
        session.plexHome.client = { PlexAuthClient(deviceProfile: .init(clientIdentifier: $0), http: http) }
        session.select(profile: child.id)
        XCTAssertThrowsError(try MacHousehold(session: session))
        let request = try XCTUnwrap(session.plexHome.pending)
        let challenge = try await session.advancePlexSwitch(request, challenge: nil, pin: "")
        _ = try await session.advancePlexSwitch(request, challenge: challenge, pin: "1234")
        let library = try XCTUnwrap(session.library)
        XCTAssertFalse(session.canManageProfiles)
        XCTAssertFalse(session.canOpenFile)
        let own = try MacHousehold(session: session)
        XCTAssertEqual(own.profiles, [renamed])
        XCTAssertThrowsError(try own.edit(adult))
        let cosmetics = try own.edit(renamed)
        let selected: Set<String> = [source.id, "offline", family.id]
        XCTAssertThrowsError(try cosmetics.save(in: session, name: "Wrong", selected: selected, kids: false))
        XCTAssertThrowsError(try cosmetics.delete(in: session))
        try cosmetics.save(in: session, name: "Movies", avatar: .emoji("🎥", color: 3), selected: selected, kids: true)
        XCTAssertTrue(session.library === library)
        XCTAssertEqual(library.resolvedAccount.plexHomeUserID, "kid")
        XCTAssertEqual(session.activeProfile?.avatarEmoji, "🎥")
        XCTAssertEqual(session.activeProfile?.plexHomeUserBindings, child.plexHomeUserBindings)
        XCTAssertEqual(store.loadAccounts().first { $0.id == source.id }?.userID, "owner")
    }

    func testEnablingPlexWaitsForIdentityAcrossCancellationAndRelaunch() throws {
        let (session, store, profiles) = try household()
        let source = try account("cinema", provider: .plex, in: store)
        let adult = Profile(name: "Adult")
        let guest = Profile(name: "Guest")
        profiles.saveProfiles([adult, guest])
        profiles.setActiveAccountIDs([source.id], forProfile: adult.id)
        profiles.setActiveAccountIDs([], forProfile: guest.id)
        profiles.setActiveProfileID(adult.id)
        session.restore { store }
        defer { session.library?.deactivate() }
        try session.saveAccess(guest, membership: [], selected: [source.id], kids: false)
        session.select(profile: guest.id)
        XCTAssertEqual(session.plexHome.pending?.selection.target.pendingIdentityAccountIDs, [source.id])
        session.cancelPlexSwitch()
        XCTAssertEqual(session.viewer?.profileID, adult.id)
        let restored = MacSession(defaults: session.cloud.defaults)
        restored.restore { store }
        defer { restored.library?.deactivate() }
        restored.select(profile: guest.id)
        XCTAssertEqual(restored.plexHome.pending?.selection.target.id, guest.id)
        XCTAssertEqual(restored.viewer?.profileID, adult.id)
    }

    func testLockedEditorProofDoesNotAuthorizeActivationOrSurviveReplacement() async throws {
        let (session, store, profiles) = try household()
        let owner = Profile(id: ProfileStore.defaultProfileID, name: "Owner")
        let locked = Profile(name: "Private", lock: try XCTUnwrap(ProfileLock.make(pin: "1234", iterations: 10)))
        profiles.saveProfiles([owner, locked])
        profiles.setActiveAccountIDs([], forProfile: owner.id)
        profiles.setActiveAccountIDs([], forProfile: locked.id)
        profiles.setActiveProfileID(owner.id)
        session.restore { store }
        let household = try MacHousehold(session: session)
        XCTAssertThrowsError(try household.edit(owner).delete(in: session))
        let edit = try household.edit(locked)
        XCTAssertThrowsError(try edit.delete(in: session))
        XCTAssertThrowsError(try edit.save(in: session, name: "Wrong", selected: [], kids: false))
        do {
            _ = try await edit.unlocked(in: session, pin: "1111")
            XCTFail("Incorrect PIN allowed editing")
        } catch AppError.accessRestricted {}
        let cancelled = Task { try await edit.unlocked(in: session, pin: "1234") }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled proof allowed editing")
        } catch is CancellationError {}
        let unlocked = try await edit.unlocked(in: session, pin: "1234")
        session.select(profile: locked.id)
        XCTAssertEqual(session.unlockRequest?.profile.id, locked.id)
        XCTAssertThrowsError(try unlocked.delete(in: session))
        session.unlockRequest = nil
        session.select(profile: owner.id)
        XCTAssertThrowsError(try unlocked.delete(in: session))
        let fresh = try await MacHousehold(session: session).edit(locked).unlocked(in: session, pin: "1234")
        profiles.setActiveAccountIDs(["changed"], forProfile: locked.id)
        XCTAssertThrowsError(try fresh.delete(in: session))
        XCTAssertEqual(try profiles.readProfiles(), [owner, locked])
    }

    func testLastManagerCannotBeRemovedOrRestrictedAndChildDeletionKeepsTheHouseholdPIN() throws {
        let (session, store, profiles) = try household()
        let manager = Profile(name: "Parent", parentalPIN: try XCTUnwrap(ParentalPIN.make(pin: "2468")))
        let child = Profile(name: "Child", isKidsProfile: true)
        profiles.saveProfiles([manager, child])
        profiles.setActiveAccountIDs([], forProfile: manager.id)
        profiles.setActiveAccountIDs([], forProfile: child.id)
        profiles.setActiveProfileID(manager.id)
        session.restore { store }
        let viewer = try XCTUnwrap(session.viewer)
        let household = try MacHousehold(session: session)
        let edit = try household.edit(manager)
        XCTAssertThrowsError(try edit.delete(in: session))
        XCTAssertThrowsError(try edit.save(in: session, name: "Parent", selected: [], kids: true))
        try household.edit(child).delete(in: session)
        XCTAssertTrue(session.viewer === viewer)
        XCTAssertEqual(try profiles.readProfiles(), [manager])
        XCTAssertEqual(try session.managementModel().parentalPIN, manager.parentalPIN)
    }

    func testDeletingActiveViewerRetiresLibraryAndGatesLockedFallbackWithoutRemovingAccounts() async throws {
        let (session, store, profiles) = try household()
        let source = try account("family", provider: .emby, in: store)
        let owner = Profile(id: ProfileStore.defaultProfileID, name: "Owner",
                            lock: try XCTUnwrap(ProfileLock.make(pin: "1234", iterations: 10)))
        let guest = Profile(name: "Guest")
        profiles.saveProfiles([owner, guest])
        for profile in [owner, guest] { profiles.setActiveAccountIDs([source.id], forProfile: profile.id) }
        profiles.setActiveProfileID(guest.id)
        session.restore { store }
        defer { session.library?.deactivate() }
        let previous = try XCTUnwrap(session.library)
        try MacHousehold(session: session).edit(guest).delete(in: session)
        XCTAssertFalse(previous.active)
        XCTAssertNil(session.library)
        XCTAssertNil(session.viewer)
        XCTAssertEqual(try profiles.readProfiles(), [owner])
        XCTAssertNil(try profiles.readActiveAccountIDs(forProfile: guest.id))
        XCTAssertEqual(store.loadAccounts(), [source])
        try await session.unlock(XCTUnwrap(session.unlockRequest), pin: "1234")
        XCTAssertEqual(session.library?.account.id, source.id)
        XCTAssertThrowsError(try MacHousehold(session: session).edit(owner).delete(in: session))
    }
}
