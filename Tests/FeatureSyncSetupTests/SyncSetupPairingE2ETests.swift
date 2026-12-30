import XCTest
@testable import FeatureSyncSetup
@testable import CoreModels

final class StaticHost: PairingLinkHosting {
    let link: PairingLink
    init(link: PairingLink) { self.link = link }
    func awaitConnection() async throws -> PairingLink { link }
}
struct StaticGuest: PairingLinkConnecting {
    let link: PairingLink
    func connect() async throws -> PairingLink { link }
}
@MainActor
final class SyncSetupPairingE2ETests: XCTestCase {
    func testUnreadableConfigurationPreservesPresenceAndStopsSetupTransfer() async throws {
        let suite = "UnreadableSetupConfigTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var flag = SyncSetupFeatureFlag(defaults: defaults)
        flag.isEnabled = true
        let beacon = InMemoryPresenceBeaconStore()
        let previous = SyncPresenceBeacon(
            setupExists: true, deviceName: "Existing device", serverCount: 2, profileCount: 2
        )
        beacon.write(previous)
        var secretsRequested = false
        let sender = SyncSetupService(
            flag: flag, beaconStore: beacon, rendezvousStore: InMemoryPairingRendezvousStore(),
            deviceID: { "device" }, deviceName: { "Device" }, isConfigured: { true },
            configProvider: { throw ProfilesModel.AccountSelectionError.unavailable },
            secretsProvider: {
                secretsRequested = true
                return SyncSecretsBundle()
            }
        )
        sender.publishPresence()
        XCTAssertEqual(beacon.read(), previous)
        let (_, link) = await InMemoryPairingLink.makePair()
        do {
            try await sender.sendSetup(over: link, expectedPublicKey: nil)
            XCTFail("Unknown membership must not be transferred as a profile edit")
        } catch {
            XCTAssertEqual(error as? ProfilesModel.AccountSelectionError, .unavailable)
        }
        XCTAssertFalse(secretsRequested)
    }


    private func account(_ id: String) -> Account {
        let s = MediaServer(id: "s", name: "Home", baseURL: URL(string: "https://h.example.com")!, provider: .jellyfin)
        return Account(id: id, server: s, userID: "u", userName: "U", deviceID: "dev")
    }

    private func service(accounts: [Account] = [], profiles: [Profile] = [],
                         secrets: SyncSecretsBundle = SyncSecretsBundle(),
                         configured: Bool = false, id: String = "dev",
                         rendezvousStore: PairingRendezvousStoring = InMemoryPairingRendezvousStore()) -> SyncSetupService {
        let d = UserDefaults(suiteName: "e2e.\(UUID().uuidString)")!
        var flag = SyncSetupFeatureFlag(defaults: d); flag.isEnabled = true
        return SyncSetupService(
            flag: SyncSetupFeatureFlag(defaults: d),
            beaconStore: InMemoryPresenceBeaconStore(),
            rendezvousStore: rendezvousStore,
            deviceID: { id }, deviceName: { "Device" }, isConfigured: { configured },
            configProvider: { .init(accounts: accounts, profiles: profiles) },
            secretsProvider: { secrets }
        )
    }

    func testRendezvousAutoSkipTransfersCredentialsNoSAS() async throws {
        let (hostLink, guestLink) = await InMemoryPairingLink.makePair()
        let shared = InMemoryPairingRendezvousStore()

        let phone = service(
            accounts: [account("a1")], profiles: [Profile(id: "p1", name: "Brandon")],
            secrets: SyncSecretsBundle(accounts: [AccountSecret(accountID: "a1", provider: .jellyfin,
                                                               token: "TOK", deviceID: "phone",
                                                               trustedOrigin: "https://h.example.com")]),
            configured: true, id: "phone", rendezvousStore: shared)
        let tv = service(configured: false, id: "tv", rendezvousStore: shared)

        let tvModel = SyncSetupPairingModel(service: tv, makeHostLink: { _ in StaticHost(link: hostLink) })
        let phoneModel = SyncSetupPairingModel(service: phone, makeGuestLink: { _ in StaticGuest(link: guestLink) })

        async let hosting: Void = tvModel.startReceiving()
        var offer: SyncPairingRendezvous?
        for _ in 0..<4000 {
            if case .waitingForPeer = tvModel.phase, let o = phone.discoverRendezvousTarget() { offer = o; break }
            await Task.yield()
        }
        let target = try XCTUnwrap(offer, "TV never published a rendezvous")
        XCTAssertEqual(target.deviceID, "tv")

        await phoneModel.adopt(target)
        await hosting

        XCTAssertEqual(phoneModel.phase, .sent)
        XCTAssertNil(tvModel.hostSASCode, "auto-skip must not compute a SAS")
        guard case .applied(let received) = tvModel.phase else { return XCTFail("phase \(tvModel.phase)") }
        XCTAssertEqual(received.application.authorizedAuthorizations.map(\.id), ["a1"])
        XCTAssertEqual(received.config.profiles.map(\.id), ["p1"])
        XCTAssertEqual(received.secrets?.accounts.first?.token, "TOK")
        XCTAssertNil(phone.discoverRendezvousTarget(), "TV must withdraw its offer on success")
    }

    func testQRPathTransfersCredentialsNoPending() async throws {
        let (hostLink, guestLink) = await InMemoryPairingLink.makePair()

        let phone = service(
            accounts: [account("a1")], profiles: [Profile(id: "p1", name: "Brandon")],
            secrets: SyncSecretsBundle(accounts: [AccountSecret(accountID: "a1", provider: .jellyfin,
                                                               token: "TOK", deviceID: "phone",
                                                               trustedOrigin: "https://h.example.com")]),
            configured: true, id: "phone")
        let tv = service(configured: false, id: "tv")

        let tvModel = SyncSetupPairingModel(service: tv, makeHostLink: { _ in StaticHost(link: hostLink) })
        let phoneModel = SyncSetupPairingModel(service: phone, makeGuestLink: { _ in StaticGuest(link: guestLink) })

        async let hosting: Void = tvModel.startReceiving()
        var inviteString: String?
        for _ in 0..<2000 {
            if case .waitingForPeer(_, let invite) = tvModel.phase { inviteString = invite.encoded(); break }
            await Task.yield()
        }
        let qr = try XCTUnwrap(inviteString)
        await phoneModel.send(inviteString: qr)
        await hosting

        XCTAssertEqual(phoneModel.phase, .sent)
        guard case .applied(let received) = tvModel.phase else { return XCTFail("phase \(tvModel.phase)") }
        XCTAssertTrue(received.application.pendingAuthorizations.isEmpty)
        XCTAssertEqual(received.application.authorizedAuthorizations.map(\.id), ["a1"])
        XCTAssertEqual(received.config.profiles.map(\.id), ["p1"])
        XCTAssertEqual(received.secrets?.accounts.first?.token, "TOK")
    }

    func testSiloStaysVisibleAndDurablyPendingWithoutCopyingItsLogin() async throws {
        let (hostLink, guestLink) = await InMemoryPairingLink.makePair()
        let silo = Account(
            id: "silo", server: MediaServer(
                id: "silo-server", name: "Silo",
                baseURL: URL(string: "https://silo.example.com")!, provider: .silo
            ),
            userID: "profile", userName: "Viewer", deviceID: "source"
        )
        let sender = service(
            accounts: [account("jellyfin"), silo],
            secrets: SyncSecretsBundle(accounts: [
                AccountSecret(
                    accountID: "jellyfin", provider: .jellyfin, token: "TRANSFERABLE",
                    deviceID: "source", trustedOrigin: "https://h.example.com"
                ),
                AccountSecret(
                    accountID: "silo", provider: .silo, token: "DEVICE-LOCAL",
                    deviceID: "source", trustedOrigin: "https://silo.example.com"
                )
            ]),
            configured: true, id: "source"
        )
        let receiver = service(id: "target")
        let pairing = receiver.makeHostPairing()
        async let receiving = receiver.receiveSetup(pairing: pairing, over: hostLink)
        try await sender.sendSetup(over: guestLink, expectedPublicKey: pairing.identity.publicKeyData)
        let received = try await receiving

        XCTAssertEqual(Set(received.config.accounts.map(\.id)), ["jellyfin", "silo"])
        XCTAssertEqual(received.secrets?.accounts.map(\.accountID), ["jellyfin"])
        XCTAssertEqual(received.application.authorizedAuthorizations.map(\.id), ["jellyfin"])
        XCTAssertEqual(received.serversNeedingSignIn().map(\.id), ["silo"])
        XCTAssertTrue(received.serversNeedingSignIn(excluding: ["silo"]).isEmpty)

        let suite = "SiloPendingSetup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var store = PendingSyncedServersStore(defaults: defaults)
        received.retainPendingServers(in: &store)
        let reopened = PendingSyncedServersStore(defaults: defaults)
        XCTAssertEqual(reopened.pending.map(\.id), ["silo"])
        XCTAssertTrue(reopened.setupOffers(from: reopened.pending).isEmpty)
        XCTAssertTrue(reopened.pending(excludingLocal: ["silo"]).isEmpty)
    }

    func testRetainedPendingSetupHonorsTheRequestedAccountAndSanitizesURLs() throws {
        let descriptors = ["silo", "other"].map { id in
            SyncedAccountDescriptor(
                id: id, provider: .silo, serverID: id, serverName: id,
                userID: "profile", userName: "Viewer",
                candidateBaseURLs: [URL(string: "https://silo.example.com?api_key=TEST-ONLY")!]
            )
        }
        let snapshot = SyncConfigSnapshot(accounts: descriptors)
        let received = SyncSetupService.ReceivedSetup(
            config: snapshot, secrets: nil,
            application: SyncSetupCoordinator().apply(
                snapshot: snapshot, existingAuthorizations: [:], thisDeviceID: "target"
            )
        )
        let suite = "ScopedPendingSetup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var store = PendingSyncedServersStore(defaults: defaults)
        received.retainPendingServers(in: &store, restrictToAccountID: "silo")
        XCTAssertEqual(store.pending.map(\.id), ["silo"])
        XCTAssertNil(store.pending.first?.candidateBaseURLs.first?.query)
        XCTAssertTrue(store.newlyPending(excludingLocal: []).isEmpty)
    }

    func testPairingTransfersHouseholdSeerrConnection() async throws {
        let (hostLink, guestLink) = await InMemoryPairingLink.makePair()
        let phone = service(
            accounts: [account("a1")], profiles: [Profile(id: "p1", name: "Brandon")],
            secrets: SyncSecretsBundle(
                accounts: [AccountSecret(accountID: "a1", provider: .jellyfin,
                                         token: "TOK", deviceID: "phone",
                                         trustedOrigin: "https://h.example.com")],
                seerr: SeerrSecret(baseURL: "https://seerr.example.com", apiKey: "SEERR-KEY")
            ),
            configured: true, id: "phone")
        let tv = service(configured: false, id: "tv")

        let tvModel = SyncSetupPairingModel(service: tv, makeHostLink: { _ in StaticHost(link: hostLink) })
        let phoneModel = SyncSetupPairingModel(service: phone, makeGuestLink: { _ in StaticGuest(link: guestLink) })

        async let hosting: Void = tvModel.startReceiving()
        var inviteString: String?
        for _ in 0..<2000 {
            if case .waitingForPeer(_, let invite) = tvModel.phase { inviteString = invite.encoded(); break }
            await Task.yield()
        }
        let qr = try XCTUnwrap(inviteString)
        await phoneModel.send(inviteString: qr)
        await hosting

        guard case .applied(let received) = tvModel.phase else { return XCTFail("phase \(tvModel.phase)") }
        XCTAssertEqual(received.secrets?.seerr?.baseURL, "https://seerr.example.com")
        XCTAssertEqual(received.secrets?.seerr?.apiKey, "SEERR-KEY")
    }

    func testSeerrOnlyBundleIsNotConsideredEmpty() {
        let bundle = SyncSecretsBundle(
            seerr: SeerrSecret(baseURL: "https://seerr.example.com", apiKey: "K")
        )
        XCTAssertFalse(bundle.isEmpty)
        XCTAssertTrue(SyncSecretsBundle().isEmpty)
    }

    func testShortCodePathRunsSASAndTransfers() async throws {
        let (hostLink, guestLink) = await InMemoryPairingLink.makePair()
        let phone = service(accounts: [account("a1")], configured: true, id: "phone")
        let tv = service(configured: false, id: "tv")

        let tvModel = SyncSetupPairingModel(service: tv, makeHostLink: { _ in StaticHost(link: hostLink) })
        let phoneModel = SyncSetupPairingModel(service: phone, makeGuestLink: { _ in StaticGuest(link: guestLink) })

        async let hosting: Void = tvModel.startReceiving()
        var code: String?
        for _ in 0..<2000 {
            if case .waitingForPeer(let c, _) = tvModel.phase { code = c; break }
            await Task.yield()
        }
        let typed = try XCTUnwrap(code)

        async let sending: Void = phoneModel.send(code: SyncPairingCode.grouped(typed).lowercased())
        var sas: String?
        for _ in 0..<4000 {
            if case .confirmingSAS(let c) = phoneModel.phase { sas = c; break }
            await Task.yield()
        }
        let phoneSAS = try XCTUnwrap(sas)
        for _ in 0..<2000 where tvModel.hostSASCode == nil { await Task.yield() }
        XCTAssertEqual(tvModel.hostSASCode, phoneSAS)

        phoneModel.confirmSASMatch(true)
        await sending
        await hosting

        XCTAssertEqual(phoneModel.phase, .sent)
        guard case .applied(let received) = tvModel.phase else { return XCTFail("phase \(tvModel.phase)") }
        XCTAssertEqual(received.application.pendingAuthorizations.map(\.id), ["a1"])
    }

    func testSASRejectionAbortsSend() async throws {
        let (hostLink, guestLink) = await InMemoryPairingLink.makePair()
        let phone = service(accounts: [account("a1")], configured: true, id: "phone")
        let tv = service(configured: false, id: "tv")

        let tvModel = SyncSetupPairingModel(service: tv, makeHostLink: { _ in StaticHost(link: hostLink) })
        let phoneModel = SyncSetupPairingModel(service: phone, makeGuestLink: { _ in StaticGuest(link: guestLink) })

        async let hosting: Void = tvModel.startReceiving()
        var code: String?
        for _ in 0..<2000 {
            if case .waitingForPeer(let c, _) = tvModel.phase { code = c; break }
            await Task.yield()
        }
        let typed = try XCTUnwrap(code)

        async let sending: Void = phoneModel.send(code: typed)
        for _ in 0..<4000 {
            if case .confirmingSAS = phoneModel.phase { break }
            await Task.yield()
        }
        phoneModel.confirmSASMatch(false)
        await sending
        tvModel.stopReceiving()
        await hosting

        guard case .failed = phoneModel.phase else { return XCTFail("expected failure, got \(phoneModel.phase)") }
    }

    func testMITMKeySubstitutionOnQRPathFails() async throws {
        let (hostLink, guestLink) = await InMemoryPairingLink.makePair()
        let phone = service(accounts: [account("a1")], configured: true, id: "phone")

        let attackerIdentity = SyncPairingIdentity()
        Task {
            _ = try? await hostLink.receive() // guest hello
            let invite = PairingHandshakeInvite(
                publicKeyData: attackerIdentity.publicKeyData,
                context: SyncPairingContext(),
                hostNonce: SyncPairingSAS.makeNonce()
            )
            try? await hostLink.send(try JSONEncoder().encode(invite))
        }

        let realKey = SyncPairingIdentity().publicKeyData
        let phoneModel = SyncSetupPairingModel(service: phone, makeGuestLink: { _ in StaticGuest(link: guestLink) })
        let fakeInvite = SyncPairingInvite(serviceName: "X", publicKeyData: realKey, context: SyncPairingContext())
        await phoneModel.send(inviteString: fakeInvite.encoded())

        guard case .failed = phoneModel.phase else { return XCTFail("expected failure, got \(phoneModel.phase)") }
    }
}
