import CloudSyncRuntime
import CoreModels
import CoreSecureStore
import FeatureAuthCore
import FeatureSyncSetup
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacCloudSyncTests: XCTestCase {
    private func makeSession() throws -> MacSession {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        XCTAssertNil(session.failure)
        return session
    }

    private func signIn(_ session: MacSession, provider: ProviderKind = .jellyfin) throws {
        session.choosingServer = true
        let server = MediaServer(id: "cinema", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: provider)
        try session.connect(.init(server: server, userID: "one", userName: "Viewer",
                                  deviceID: "test", accessToken: "private-fixture-only"))
    }

    func testIncomingTrackerSignInAndSignOutUseTheSameProfileKeychainAsMacApproval() throws {
        let service = "com.plozz.fixture.\(UUID().uuidString)"
        let name = "fixture.oauth.\(UUID().uuidString)"
        let account = SyncedTokenRegistry.Account(service: service, account: name)
        let box = SyncedTokenBox<String>(service: service, account: name)
        let other = SyncedTokenBox<String>(service: service, account: name, namespace: "other")
        defer {
            do { try box.clear() } catch { XCTFail("Could not remove fixture sign-in") }
            SyncedTokenRegistry.shared.clearSignedOut(account)
        }
        try box.save("local-fixture")
        let key = "trackerToken:\(service)|\(name)"
        let incoming = try JSONEncoder().encode("remote-fixture")
        XCTAssertEqual(TrackerTokenSyncBridge.apply([key: incoming]), [account])
        XCTAssertEqual(box.load(), "remote-fixture")
        XCTAssertNil(other.load())
        XCTAssertEqual(TrackerTokenSyncBridge.apply([key: nil]), [account])
        XCTAssertNil(box.load())
        XCTAssertTrue(SyncedTokenRegistry.shared.isSignedOut(account))
    }

    func testUnentitledHostCannotActivateCloudKitOrOptInByRestoring() throws {
        let session = try makeSession()
        let flag = SyncSetupFeatureFlag(defaults: session.cloud.defaults)
        XCTAssertFalse(flag.allowsAutomaticSync)
        XCTAssertFalse(session.cloud.available)
        XCTAssertNil(session.cloud.service)
        XCTAssertNil(session.cloud.credentials)
        session.cloud.setEnabled(true)
        XCTAssertFalse(flag.allowsAutomaticSync)
        XCTAssertFalse(session.cloud.enabled)
        XCTAssertNil(session.cloud.service)
    }

    func testRelaunchWithoutEntitlementKeepsLocalAccessAndPendingRestoration() throws {
        let session = try makeSession()
        try signIn(session)
        let store = try XCTUnwrap(session.store)
        let defaults = session.cloud.defaults
        let flag = SyncSetupFeatureFlag(defaults: defaults)
        flag.isEnabled = true
        flag.isInitialRestorationPending = true
        let local = MacSession(defaults: defaults, initialVolume: 0)
        local.restore { store }
        defer { local.library?.deactivate(); session.library?.deactivate() }
        XCTAssertNotNil(local.library)
        XCTAssertEqual(local.library?.account.id, session.library?.account.id)
        XCTAssertFalse(local.cloud.enabled)
        XCTAssertNil(local.cloud.service)
        XCTAssertTrue(flag.isInitialRestorationPending)
        XCTAssertTrue(flag.isEnabled)
    }

    func testPendingSignInRejectsWrongServerBeforeChangingKeychain() throws {
        let source = try makeSession()
        let target = try makeSession()
        try signIn(source)
        defer { source.library?.deactivate(); target.library?.deactivate() }
        target.cloud.apply(source.cloud.capture([:]).mapValues(Optional.some))
        target.signIn(to: try XCTUnwrap(target.cloud.pending.first))
        XCTAssertTrue(target.choosingServer)
        XCTAssertThrowsError(try signIn(target, provider: .emby))
        XCTAssertTrue(try XCTUnwrap(target.store).loadAccounts().isEmpty)
        try signIn(target)
        XCTAssertEqual(target.library?.account.id, source.library?.account.id)
        XCTAssertTrue(target.cloud.pending.isEmpty)
    }

    func testConfigRoundTripKeepsPendingServerAndSettingsWithoutTransferringCredentials() throws {
        let source = try makeSession()
        let target = try makeSession()
        try signIn(source)
        defer { source.library?.deactivate(); target.library?.deactivate() }
        let account = try XCTUnwrap(source.accounts.first)
        let viewer = try XCTUnwrap(source.viewer)
        viewer.appearance.theme = .pureBlack
        viewer.cards.captions.setOverride(.hide, for: .search)
        viewer.subtitles.style.textColor = .cyan
        viewer.home.setEnabled(false, for: "\(account.id):films")
        let records = source.cloud.capture([:])
        XCTAssertFalse(records.values.contains { $0.range(of: Data("private-fixture-only".utf8)) != nil })
        target.cloud.apply(records.mapValues(Optional.some))
        let local = try XCTUnwrap(target.viewer)
        XCTAssertEqual(local.appearance.theme, .pureBlack)
        XCTAssertEqual(local.cards.captions.customization(in: .search), .hide)
        XCTAssertEqual(local.subtitles.style.textColor, .cyan)
        XCTAssertFalse(local.home.isEnabled("\(account.id):films"))
        XCTAssertNil(target.library)
        XCTAssertNil(target.store?.token(for: account.id))
        XCTAssertEqual(target.cloud.pending.map(\.id), [account.id])
        let captured = target.cloud.capture(records)
        for (key, value) in records { XCTAssertTrue(captured[key] == value, "Cloud value changed for \(key)") }
        try signIn(target)
        let active = try XCTUnwrap(target.library)
        let key = SyncRecordKey(kind: .setting, id: local.profileID, subkey: "com.plozz.appTheme").recordName
        target.cloud.apply([key: nil])
        XCTAssertTrue(target.library === active)
        XCTAssertEqual(target.viewer?.appearance.theme, AppTheme.default)
        XCTAssertNil(target.cloud.capture(records)[key])
    }

    func testNewRemoteLockRetiresProvidersBeforePromptAndRemovalRevokesAccess() async throws {
        let source = try makeSession()
        let target = try makeSession()
        try signIn(source)
        try signIn(target)
        defer { source.library?.deactivate(); target.library?.deactivate() }
        let owner = try XCTUnwrap(target.library)
        let before = source.cloud.capture([:])
        try await source.setProfilePIN("2468")
        let locked = source.cloud.capture(before)
        target.cloud.apply(locked.filter { before[$0.key] != $0.value }.mapValues(Optional.some))
        XCTAssertFalse(owner.active)
        XCTAssertNil(target.viewer)
        XCTAssertNil(target.library)
        let prompt = try XCTUnwrap(target.unlockRequest)
        try await target.unlock(prompt, pin: "2468")
        let unlocked = try XCTUnwrap(target.library)
        let removal = AccountRemovalDTO(accountID: unlocked.account.id, removedAtEpoch: 12)
        let key = SyncRecordKey(kind: .removal, id: removal.accountID).recordName
        target.cloud.apply([key: try XCTUnwrap(CanonicalJSON.encode(removal))])
        XCTAssertNil(target.store?.token(for: removal.accountID))
        XCTAssertNil(target.library)
        XCTAssertFalse(unlocked.active)
        XCTAssertTrue(target.cloud.capture(locked)[key] == CanonicalJSON.encode(removal))
    }

    func testMembershipArrivingBeforeProfileDoesNotBecomeAnOwnerGrant() throws {
        let target = try makeSession()
        try signIn(target, provider: .plex)
        defer { target.library?.deactivate() }
        let source = try XCTUnwrap(target.accounts.first)
        let guest = Profile(name: "Guest")
        let membership = SyncRecordKey(kind: .membership, id: guest.id).recordName
        let profile = SyncRecordKey(kind: .profile, id: guest.id).recordName
        target.cloud.apply([membership: try XCTUnwrap(CanonicalJSON.encode([source.id]))])
        target.cloud.apply([profile: try XCTUnwrap(CanonicalJSON.encode(ProfileSyncDTO(profile: guest)))])
        let previous = target.viewer
        target.select(profile: guest.id)
        XCTAssertTrue(target.viewer === previous)
        XCTAssertEqual(target.plexHome.pending?.selection.target.id, guest.id)
        target.cancelPlexSwitch()
        XCTAssertTrue(target.viewer === previous)
    }

    private func pairedSetup(from source: MacSession, omitMemberships: Bool = false) async throws -> SyncSetupService.ReceivedSetup {
        let store = try XCTUnwrap(source.store)
        let profiles = try source.managementModel()
        let service = SyncSetupService(
            flag: SyncSetupFeatureFlag(defaults: source.cloud.defaults), beaconStore: InMemoryPresenceBeaconStore(),
            rendezvousStore: InMemoryPairingRendezvousStore(), deviceID: { "fixture" }, deviceName: { "Mac" },
            isConfigured: { true }, configProvider: {
                var config = try SyncSetupService.LocalConfig.household(
                    accounts: store.loadAccounts(), profiles: profiles, defaults: source.cloud.defaults
                )
                if omitMemberships { config.profileMemberships = [:] }
                return config
            }, secretsProvider: { .portable(accounts: store.loadAccounts(), store: store) }
        )
        let pair = await InMemoryPairingLink.makePair()
        defer { pair.host.close(); pair.guest.close() }
        let invite = service.makeHostPairing()
        async let received = service.receiveSetup(pairing: invite, over: pair.host)
        try await service.sendSetup(over: pair.guest, expectedPublicKey: invite.invite.publicKeyData)
        return try await received
    }

    func testLegacyPairingInstallsLoginWithoutGrantingItToAnyViewer() async throws {
        let source = try makeSession()
        let target = try makeSession()
        try signIn(source)
        defer { source.library?.deactivate(); target.library?.deactivate() }
        let account = try XCTUnwrap(source.accounts.first)
        source.addProfile(named: "Guest", sourceIDs: [account.id])
        let guest = source.profileID
        XCTAssertNotEqual(guest, ProfileStore.defaultProfileID)
        let transfer = try await pairedSetup(from: source, omitMemberships: true)
        let outcome = try target.cloud.receive(transfer, server: nil)
        XCTAssertEqual(outcome.addedCredentialed, 1)
        let store = ProfileStore(defaults: target.cloud.defaults)
        XCTAssertEqual(try store.readActiveAccountIDs(forProfile: ProfileStore.defaultProfileID), [])
        XCTAssertNil(try store.readActiveAccountIDs(forProfile: guest))
        target.select(profile: guest)
        XCTAssertEqual(target.viewer?.profileID, guest)
        XCTAssertTrue(target.accounts.isEmpty)
        XCTAssertNil(target.library)
    }

    func testExplicitSetupRestoresSettingsAndLoginWithoutOptingIntoPassiveSync() async throws {
        let source = try makeSession()
        let target = try makeSession()
        try signIn(source)
        defer { source.library?.deactivate(); target.library?.deactivate() }
        source.viewer?.appearance.theme = .pureBlack
        let transfer = try await pairedSetup(from: source)
        let outcome = try target.cloud.receive(transfer, server: nil)
        XCTAssertEqual(outcome.addedCredentialed, 1)
        XCTAssertEqual(target.library?.account.id, source.library?.account.id)
        XCTAssertEqual(target.viewer?.appearance.theme, .pureBlack)
        XCTAssertFalse(target.needsSetup)
        XCTAssertFalse(SyncSetupFeatureFlag(defaults: target.cloud.defaults).isEnabled)
        XCTAssertThrowsError(try target.cloud.receive(transfer, server: nil))
    }
}
