import CloudSyncRuntime
import CoreModels
import CoreSecureStore
import FeatureAuthCore
import FeatureSyncSetup
import ProviderSilo
import SwiftUI
import XCTest
@testable import AppShellMac
@testable import PlozzMac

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

    private func waitForSetup(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw AppError.invalidResponse }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    func testFirstRunOffersDeviceSetupBelowProviderList() async throws {
        let session = try makeSession()
        let (window, host) = profileChooserWindow(session)
        defer { session.setupInvitations.cancel(); window.close() }
        let label = "Setup Options"
        _ = try await renderedPoint(label, in: host, capture: "Setup-compact")
        window.setContentSize(MacRootView.defaultWindowSize)
        let jellyfin = try await renderedPoint("Jellyfin", in: host)
        let plex = try await renderedPoint("Plex", in: host)
        XCTAssertGreaterThan(jellyfin.y, plex.y)
        let action = try await renderedPoint(label, in: host, capture: "Setup-default")
        try click(window, at: action)
        XCTAssertNil(session.setupInvitations.active)
        let receive = try await renderedPoint("Receive Setup", in: host, capture: "Setup-options")
        try click(window, at: receive)
        try await waitForSheet(window, open: true)
        let pairing = try XCTUnwrap(session.setupInvitations.active)
        guard case .receive(nil) = pairing.mode else { return XCTFail("Expected full setup import") }
        XCTAssertFalse(pairing.fromSettings)
        XCTAssertFalse(session.cloud.enabled)
        XCTAssertTrue(session.accounts.isEmpty)
    }

    func testColdSetupInvitationWaitsForRestoreAndWarmLinkWaitsForModal() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        let source = SyncSetupSourceInvite()
        session.receiveURL(try XCTUnwrap(URL(string: source.encoded())))
        let router = session.setupInvitations
        XCTAssertNil(router.active)
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        defer { router.cancel(); window.close(); session.library?.deactivate() }
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        window.contentView = NSHostingView(rootView: MacRootView(session: session))
        window.orderBack(nil)
        try await waitForSetup { window.attachedSheet != nil }
        let first = try XCTUnwrap(router.active)
        guard case .review(.receive(let received)) = first.mode else { return XCTFail("Wrong invitation direction") }
        XCTAssertEqual(received, source)
        XCTAssertEqual(first.model.phase, .idle)
        router.cancel()
        try await waitForSetup { window.attachedSheet == nil }
        XCTAssertTrue(first.cancelled)
        XCTAssertFalse(session.cloud.enabled)
        XCTAssertTrue(session.accounts.isEmpty)

        try signIn(session)
        let target = try XCTUnwrap(session.cloud.setup).makeHostPairing().invite
        session.choosingServer = true
        try await waitForSetup { window.attachedSheet != nil }
        let serverSheet = try XCTUnwrap(window.attachedSheet)
        session.receiveURL(try XCTUnwrap(URL(string: SyncPairingInvite.legacyScheme + target.encodedPayload())))
        XCTAssertNil(router.active)
        session.choosingServer = false
        try await waitForSetup { window.attachedSheet != nil && window.attachedSheet !== serverSheet }
        let second = try XCTUnwrap(router.active)
        guard case .review(.send(let review)) = second.mode else { return XCTFail("Wrong invitation direction") }
        XCTAssertEqual(review, target)
        XCTAssertEqual(second.model.phase, .idle)
        XCTAssertFalse(session.mediaLinks.active)
        session.addProfile(named: "Other")
        try await waitForSetup { window.attachedSheet == nil }
        XCTAssertTrue(second.cancelled)
        XCTAssertFalse(second.model.canSend)
        XCTAssertNil(router.active)
        second.confirm(.send(target))
        XCTAssertEqual(second.model.phase, .idle)
    }

    func testAppKitPairingURLPresentsReviewWithoutStartingTransfer() async throws {
        let session = try makeSession()
        let router = session.setupInvitations
        let invite = SyncSetupSourceInvite()
        let url = try XCTUnwrap(URL(string: SyncPairingInvite.legacyScheme
            + "receive=\(invite.requestID.uuidString)&expires=\(invite.expiresAtEpoch)"))
        PlozzMacApp.hostedWindow.session = session
        defer { router.cancel(); PlozzMacApp.hostedWindow.session = nil }
        try await waitForSetup { session.playbackWindow != nil }
        let delegate = try XCTUnwrap(NSApp.delegate)
        XCTAssertNotNil(delegate.application?(NSApp, open: [url]))
        try await waitForSetup { session.playbackWindow?.attachedSheet != nil && router.active != nil }
        let pairing = try XCTUnwrap(router.active)
        guard case .review(.receive(let received)) = pairing.mode else { return XCTFail("Expected setup review") }
        XCTAssertEqual(received, invite)
        XCTAssertEqual(pairing.model.phase, .idle)
        XCTAssertFalse(session.mediaLinks.active)
        router.cancel()
        try await waitForSetup { session.playbackWindow?.attachedSheet == nil }
        XCTAssertTrue(pairing.cancelled)
        XCTAssertTrue(session.accounts.isEmpty)
        XCTAssertFalse(session.cloud.enabled)
    }

    func testSetupInvitationRejectsStaleDeferredViewerKidsOfflineAndUnrelatedLinks() throws {
        let session = try makeSession()
        try signIn(session)
        let source = SyncSetupSourceInvite()
        let url = try XCTUnwrap(URL(string: source.encoded()))
        let router = session.setupInvitations
        let foreign = try XCTUnwrap(URL(string: source.encoded().replacingOccurrences(of: "plozz.app", with: "example.invalid")))
        XCTAssertFalse(router.receive(foreign, in: session))
        XCTAssertNil(MacSetupInvitation(foreign.absoluteString))
        let expired = SyncSetupSourceInvite(now: .now.addingTimeInterval(-300))
        session.receiveURL(try XCTUnwrap(URL(string: expired.encoded())))
        XCTAssertNotNil(session.failure)
        XCTAssertNil(router.active)
        session.failure = nil
        let wasOffline = OfflineMode.shared.isEnabled
        defer { OfflineMode.shared.setEnabled(wasOffline); session.library?.deactivate() }
        OfflineMode.shared.setEnabled(true)
        session.receiveURL(url)
        OfflineMode.shared.setEnabled(false)
        router.advance(in: session)
        XCTAssertNil(router.active)
        session.importing = true
        session.receiveURL(url)
        session.importing = false
        session.addProfile(named: "Child", kids: true)
        XCTAssertTrue(session.activeProfile?.isKids == true)
        router.advance(in: session)
        XCTAssertNil(router.active)
        session.receiveURL(url)
        XCTAssertNil(router.active)
        XCTAssertThrowsError(try session.cloud.makePairingModel())
        session.select(profile: ProfileStore.defaultProfileID)
        router.advance(in: session)
        XCTAssertNil(router.active)
    }

    func testRenderedSetupQRImagesDecodeBothRolesWithoutStartingPairing() async throws {
        let session = try makeSession()
        let setup = try XCTUnwrap(session.cloud.setup)
        let source = SyncSetupSourceInvite()
        let receiver = setup.makeHostPairing().invite
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        let window = offscreenWindow(size: .init(width: 232, height: 232))
        defer { window.close(); try? FileManager.default.removeItem(at: file) }
        for (text, expected) in [(source.encoded(), MacSetupInvitation.receive(source)), (receiver.encoded(), .send(receiver))] {
            let host = NSHostingView(rootView: MacSetupQR(value: text))
            window.contentView = host
            window.orderBack(nil)
            let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil))
            try await waitForSetup {
                guard let bitmap = try? renderedShelf(host), let image = bitmap.cgImage else { return false }
                return detector.features(in: CIImage(cgImage: image)).count == 1
            }
            let png = try XCTUnwrap(renderedShelf(host).representation(using: .png, properties: [:]))
            try png.write(to: file, options: .atomic)
            let decoded = try await MacSetupInvitation.readQR(from: file)
            XCTAssertEqual(decoded, expected)
            XCTAssertNil(session.setupInvitations.active)
        }
    }

    private struct Guest: PairingLinkConnecting {
        let link: any PairingLink
        func connect() async throws -> any PairingLink { link }
    }

    func testSourceQRWaitsForConsentAndDoesNotInstallUntilImport() async throws {
        final class Host: PairingLinkHosting {
            let link: any PairingLink
            init(_ link: any PairingLink) { self.link = link }
            func awaitConnection() async throws -> any PairingLink { link }
        }
        let source = try makeSession()
        try signIn(source)
        let target = try makeSession()
        defer { source.library?.deactivate(); target.library?.deactivate() }
        let invite = SyncSetupSourceInvite()
        let pair = await InMemoryPairingLink.makePair()
        var request: SyncSetupService.HostPairing?
        let receiving = SyncSetupPairingModel(service: try XCTUnwrap(target.cloud.setup), makeHostLink: {
            request = $0
            return Host(pair.host)
        })
        let presentation = MacSetupPairing(model: receiving, mode: .review(.receive(invite)), fromSettings: false,
                                           canExport: false)
        let sending = SyncSetupPairingModel(service: try XCTUnwrap(source.cloud.setup),
                                            makeGuestLink: { _ in Guest(link: pair.guest) })
        defer { presentation.cancel(); sending.cancelSending(); pair.host.close(); pair.guest.close() }
        XCTAssertNil(request)
        presentation.confirm(.receive(invite))
        try await waitForSetup { request != nil }
        let handshake = try XCTUnwrap(request)
        XCTAssertEqual(handshake.sourceRequestID, invite.requestID)
        let send = Task { await sending.send(deepLink: handshake.invite.encoded()) }
        defer { send.cancel() }
        try await waitForSetup { receiving.hostSASCode != nil && sending.phase == .confirmingSAS(code: receiving.hostSASCode ?? "") }
        sending.confirmSASMatch(true)
        try await waitForSetup { if case .applied = receiving.phase { return true }; return false }
        guard case .applied(let transfer) = receiving.phase else { return XCTFail("No received setup") }
        XCTAssertTrue(try XCTUnwrap(target.store).loadAccounts().isEmpty)
        XCTAssertEqual(try target.cloud.receive(transfer, server: nil).addedCredentialed, 1)
        XCTAssertEqual(target.library?.account.id, source.library?.account.id)
        XCTAssertFalse(target.cloud.enabled)
    }

    func testForwardedSetupInvitationRequiresMatchingCodesAndCancellationStopsTransfer() async throws {
        let session = try makeSession()
        try signIn(session)
        defer { session.library?.deactivate() }
        let target = try makeSession()
        let service = try XCTUnwrap(target.cloud.setup)
        let host = service.makeHostPairing()
        let pair = await InMemoryPairingLink.makePair()
        let model = SyncSetupPairingModel(service: try XCTUnwrap(session.cloud.setup),
                                          makeGuestLink: { _ in Guest(link: pair.guest) })
        let invitation = try XCTUnwrap(MacSetupInvitation(host.invite.encoded()))
        let presentation = MacSetupPairing(model: model, mode: .review(invitation), fromSettings: false, canExport: true)
        let receiver = Task { try await service.receiveSetup(pairing: host, over: pair.host) }
        defer { presentation.cancel(); pair.guest.close(); pair.host.close(); receiver.cancel() }
        presentation.confirm(invitation)
        try await waitForSetup { if case .confirmingSAS = model.phase { return true }; return false }
        presentation.cancel()
        model.confirmSASMatch(true)
        do {
            _ = try await receiver.value
            XCTFail("Cancelled setup reached the receiver")
        } catch {
            XCTAssertTrue(target.accounts.isEmpty)
            XCTAssertFalse(target.cloud.enabled)
        }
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

    func testIsolatedMacKeychainRestoresOnceOnlyWithPriorSyncConsent() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let flag = SyncSetupFeatureFlag(defaults: defaults)
        flag.prepareForLaunch(hasExistingInstallation: false)
        MacCloudSync.prepareCredentialRestore(defaults: defaults, installation: UUID())
        XCTAssertTrue(flag.needsOnboardingChoice)
        XCTAssertFalse(flag.isInitialRestorationPending)
        flag.isEnabled = false
        MacCloudSync.prepareCredentialRestore(defaults: defaults, installation: UUID())
        XCTAssertFalse(flag.isEnabled)
        XCTAssertFalse(flag.isInitialRestorationPending)
        flag.isEnabled = true
        let installation = UUID()
        MacCloudSync.prepareCredentialRestore(defaults: defaults, installation: installation)
        XCTAssertTrue(flag.isInitialRestorationPending)
        flag.isInitialRestorationPending = false
        MacCloudSync.prepareCredentialRestore(defaults: defaults, installation: installation)
        XCTAssertFalse(flag.isInitialRestorationPending)
        flag.isManualSetupPending = true
        MacCloudSync.prepareCredentialRestore(defaults: defaults, installation: UUID())
        XCTAssertTrue(flag.isManualSetupPending)
        XCTAssertFalse(flag.isInitialRestorationPending)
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

    func testRememberedProtectedPlexProfileWaitsForItsServerWithoutLosingTheHousehold() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfileStore(defaults: defaults)
        let owner = Profile(name: "Owner")
        let binding = PlexHomeUserBinding(homeUserID: "managed", name: "Viewer", requiresPIN: true, isManaged: true)
        let viewer = Profile(name: "Viewer", plexHomeUserBindings: ["plex": binding])
        profiles.saveProfiles([owner, viewer])
        profiles.setActiveAccountIDs([], forProfile: owner.id)
        profiles.setActiveAccountIDs(["plex"], forProfile: viewer.id)
        profiles.setActiveProfileID(viewer.id)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { store }

        XCTAssertNil(session.failure)
        XCTAssertTrue(session.store === store)
        XCTAssertNil(session.viewer)
        XCTAssertNil(session.library)
        XCTAssertFalse(session.canManageProfiles)
        XCTAssertEqual(profiles.activeProfileID(), viewer.id)
        session.cloud.apply([:])
        XCTAssertNil(session.cloud.problem)
        let host = NSHostingView(rootView: MacWelcome().environment(session).defaultAppStorage(defaults)
            .environment(\.locale, Locale(identifier: "en_US")).macAppearance(session.appearance))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        _ = try await renderedPoint("Viewer", in: host, capture: "Plex-restore-picker")
        session.select(profile: viewer.id)
        XCTAssertNotNil(session.failure)
        XCTAssertNil(session.viewer)
        session.failure = nil
        session.select(profile: owner.id)
        XCTAssertEqual(session.viewer?.profileID, owner.id)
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

    func testReturningProfileOffersDirectSiloSignInOnThisMac() async throws {
        let source = try makeSession()
        let target = try makeSession()
        let auth = SiloAuthentication(baseURL: try XCTUnwrap(URL(string: "https://silo.example.test")),
                                      http: OnboardingPreviewHTTP(approved: true))
        let challenge = try await auth.beginPairing()
        let poll = try await auth.poll(challenge, deviceID: "test")
        let tokens = try XCTUnwrap(poll.tokens)
        let profiles = try await auth.profiles(token: tokens.access_token)
        let login = try await auth.makeSession(tokens: tokens, profile: XCTUnwrap(profiles.first { !$0.has_pin }),
                                               profileToken: nil, deviceID: "test")
        source.choosingServer = true
        try source.connect(login)
        defer { source.library?.deactivate(); target.library?.deactivate() }
        target.profiles.setFirstRunProfileSetupComplete(true)
        ProfileSetupCheckpointStore(defaults: target.cloud.defaults).clear(for: target.profileID)
        target.select(profile: target.profileID)
        target.cloud.apply(source.cloud.capture([:]).mapValues(Optional.some))
        XCTAssertFalse(target.needsSetup)
        let (window, host) = profileChooserWindow(target)
        defer { window.close() }
        _ = try await renderedPoint(login.server.name, in: host, capture: "Silo-Sign-In")
        let action = try await renderedPoint("Sign In", in: host)
        try click(window, at: action)
        try await waitForSheet(window, open: true)
        XCTAssertEqual(target.initialProvider, .silo)
        XCTAssertEqual(target.cloud.suggestedServer?.id, source.accounts.first?.id)
        XCTAssertNil(target.library)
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
        viewer.navigation.showsMusic = false
        viewer.navigation.renameDestination(NavigationLibraryLayout.homeKey, to: "Start", homeVisibility: viewer.home)
        viewer.navigation.renameDestination(NavigationLibraryLayout.watchlistKey, to: "Queue", homeVisibility: viewer.home)
        let records = source.cloud.capture([:])
        XCTAssertFalse(records.values.contains { $0.range(of: Data("private-fixture-only".utf8)) != nil })
        target.cloud.apply(records.mapValues(Optional.some))
        let local = try XCTUnwrap(target.viewer)
        XCTAssertEqual(local.appearance.theme, .pureBlack)
        XCTAssertEqual(local.cards.captions.customization(in: .search), .hide)
        XCTAssertEqual(local.subtitles.style.textColor, .cyan)
        XCTAssertFalse(local.home.isEnabled("\(account.id):films"))
        XCTAssertFalse(local.navigation.showsMusic)
        XCTAssertEqual(local.navigation.libraryLayout.customNames[NavigationLibraryLayout.homeKey], "Start")
        XCTAssertEqual(local.home.visibility.homeRowName(for: .global(.watchlist)), "Queue")
        XCTAssertNil(target.library)
        XCTAssertNil(target.store?.token(for: account.id))
        XCTAssertEqual(target.cloud.pending.map(\.id), [account.id])
        let captured = target.cloud.capture(records)
        for (key, value) in records { XCTAssertTrue(captured[key] == value, "Cloud value changed for \(key)") }
        try signIn(target)
        let active = try XCTUnwrap(target.library)
        viewer.navigation.resetLibraryLayout()
        let changes = source.cloud.capture(records).filter { records[$0.key] != $0.value }
        target.cloud.apply(changes.mapValues(Optional.some))
        XCTAssertTrue(target.viewer?.navigation.showsMusic == true)
        XCTAssertEqual(target.viewer?.navigation.libraryLayout.customNames[NavigationLibraryLayout.homeKey], "Start")
        XCTAssertTrue(target.library === active)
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
