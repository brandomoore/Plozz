import XCTest
@testable import CoreModels

@MainActor
final class ParentalPINTests: XCTestCase {

    private let fastIterations = 64

    private func makeDefaults() -> UserDefaults {
        let suite = "ParentalPINTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeHousehold(
        defaults: UserDefaults? = nil
    ) -> (model: ProfilesModel, adult: Profile, kid: Profile) {
        let model = ProfilesModel(store: ProfileStore(defaults: defaults ?? makeDefaults()))
        let adult = model.profiles[0]
        let kid = model.add(name: "Kid", isKidsProfile: true)
        model.select(kid.id)
        return (model, adult, kid)
    }

    // MARK: The PIN itself

    func testVerifiesTheCorrectPIN() {
        let pin = ParentalPIN.make(pin: "4821", iterations: fastIterations)
        XCTAssertEqual(pin?.matches(pin: "4821"), true)
    }

    func testRejectsTheWrongPIN() {
        let pin = ParentalPIN.make(pin: "4821", iterations: fastIterations)
        XCTAssertEqual(pin?.matches(pin: "4822"), false)
    }

    func testRejectsMalformedPINs() {
        let pin = ParentalPIN.make(pin: "4821", iterations: fastIterations)
        XCTAssertEqual(pin?.matches(pin: "482"), false)
        XCTAssertEqual(pin?.matches(pin: ""), false)
        XCTAssertNil(ParentalPIN.make(pin: "12a4", iterations: fastIterations))
        XCTAssertNil(ParentalPIN.make(pin: "12345", iterations: fastIterations))
    }

    func testTheEncodedPINCarriesNoDigits() throws {
        let pin = try XCTUnwrap(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(pin), encoding: .utf8))
        XCTAssertFalse(json.contains("4821"))
        XCTAssertEqual(Set(["salt", "verifier", "iterations"]).isSubset(of: fieldNames(in: json)), true)
        XCTAssertEqual(fieldNames(in: json).count, 3)
    }

    private func fieldNames(in json: String) -> Set<String> {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        return Set(object.keys)
    }

    func testTwoPINsWithTheSameValueGetDifferentVerifiers() {
        let a = ParentalPIN.make(pin: "4821", iterations: fastIterations)
        let b = ParentalPIN.make(pin: "4821", iterations: fastIterations)
        XCTAssertNotEqual(a?.salt, b?.salt)
        XCTAssertNotEqual(a?.verifier, b?.verifier)
    }

    // MARK: Curation vs enforcement

    func testKidsRestrictNothingWithoutAPIN() {
        let (model, _, kid) = makeHousehold()
        XCTAssertFalse(model.enforcesKidsRestrictions)
        XCTAssertTrue(model.canEditRestrictedSettings(of: kid))
    }

    func testKidsAreEnforcedOnceAPINExists() {
        let (model, _, kid) = makeHousehold()
        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        XCTAssertTrue(model.enforcesKidsRestrictions)
        XCTAssertFalse(model.canEditRestrictedSettings(of: kid))
    }

    func testGrownUpProfilesAreNeverRestricted() {
        let (model, adult, _) = makeHousehold()
        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        XCTAssertTrue(model.canEditRestrictedSettings(of: adult))
    }

    func testClearingThePINLeavesKidsProfilesOn() {
        let (model, _, _) = makeHousehold()
        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        model.setParentalPIN(nil)
        XCTAssertFalse(model.enforcesKidsRestrictions)
        XCTAssertTrue(model.profiles.contains { $0.isKids })
    }

    // MARK: Switching

    func testLeavingAKidsProfileNeedsThePIN() {
        let (model, adult, kid) = makeHousehold()
        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        XCTAssertTrue(model.requiresParentalPIN(switchingFrom: kid, to: adult))
    }

    func testSwitchingBetweenGrownUpProfilesIsFree() {
        let (model, adult, _) = makeHousehold()
        let second = model.add(name: "Other grown-up")
        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        XCTAssertFalse(model.requiresParentalPIN(switchingFrom: adult, to: second))
    }

    func testSwitchingBetweenKidsProfilesIsFree() {
        let (model, _, kid) = makeHousehold()
        let second = model.add(name: "Kid two", isKidsProfile: true)
        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        XCTAssertFalse(model.requiresParentalPIN(switchingFrom: kid, to: second))
    }

    func testSwitchingIsFreeWithoutAPIN() {
        let (model, adult, kid) = makeHousehold()
        XCTAssertFalse(model.requiresParentalPIN(switchingFrom: kid, to: adult))
    }

    // MARK: Verification through the model

    func testModelVerifiesThePIN() {
        let (model, _, _) = makeHousehold()
        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        XCTAssertTrue(model.matchesParentalPIN("4821"))
        XCTAssertFalse(model.matchesParentalPIN("0000"))
    }

    func testNoPINMatchesNothing() {
        let (model, _, _) = makeHousehold()
        XCTAssertFalse(model.matchesParentalPIN("4821"))
        XCTAssertFalse(model.matchesParentalPIN(""))
    }

    // MARK: Persistence

    func testThePINSurvivesAReload() {
        let defaults = makeDefaults()
        let (first, _, _) = makeHousehold(defaults: defaults)
        first.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))

        let second = ProfilesModel(store: ProfileStore(defaults: defaults))
        XCTAssertTrue(second.enforcesKidsRestrictions)
        XCTAssertTrue(second.matchesParentalPIN("4821"))
    }
}

@MainActor
final class ParentalPINSyncTests: XCTestCase {

    private let fastIterations = 64

    private func makeDefaults() -> UserDefaults {
        let suite = "ParentalPINSyncTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeModel() -> ProfilesModel {
        ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
    }

    func testThePINIsCarriedOnTheFirstProfile() {
        let model = makeModel()
        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        XCTAssertNotNil(model.profiles.first?.parentalPIN)
    }

    func testThePINTravelsInTheSyncDTO() {
        let model = makeModel()
        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        let dto = ProfileSyncDTO(profile: model.profiles[0])
        XCTAssertNotNil(dto.parentalPIN)
        XCTAssertEqual(dto.parentalPIN?.matches(pin: "4821"), true)
    }

    func testAnIncomingPINIsAdopted() {
        let model = makeModel()
        var remote = model.profiles[0]
        remote.replaceParentalPIN(with: ParentalPIN.make(pin: "4821", iterations: fastIterations))

        let merged = ProfileSyncDTO(profile: remote).merged(into: model.profiles[0])
        XCTAssertEqual(merged.parentalPIN?.matches(pin: "4821"), true)
    }

    func testAStaleRecordCannotEraseThePIN() {
        let model = makeModel()
        let stale = model.profiles[0]

        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        let current = model.profiles[0]

        var renamed = stale
        renamed.name = "Renamed elsewhere"
        let merged = ProfileSyncDTO(profile: renamed).merged(into: current)

        XCTAssertEqual(merged.name, "Renamed elsewhere")
        XCTAssertEqual(merged.parentalPIN?.matches(pin: "4821"), true, "A stale record must not clear the PIN")
    }

    func testARemovalWinsOverAnOlderPIN() {
        let model = makeModel()
        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        let withPIN = model.profiles[0]

        model.setParentalPIN(nil)
        let removed = model.profiles[0]

        let merged = ProfileSyncDTO(profile: removed).merged(into: withPIN)
        XCTAssertNil(merged.parentalPIN)
    }

    func testANewerPINReplacesAnOlderOne() {
        let model = makeModel()
        model.setParentalPIN(ParentalPIN.make(pin: "1111", iterations: fastIterations))
        let older = model.profiles[0]

        model.setParentalPIN(ParentalPIN.make(pin: "2222", iterations: fastIterations))
        let newer = model.profiles[0]

        let merged = ProfileSyncDTO(profile: newer).merged(into: older)
        XCTAssertEqual(merged.parentalPIN?.matches(pin: "2222"), true)
        XCTAssertEqual(merged.parentalPIN?.matches(pin: "1111"), false)
    }

    func testALegacyPeerWithoutRevisionsCannotClearThePIN() {
        let model = makeModel()
        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        let current = model.profiles[0]

        var legacy = ProfileSyncDTO(profile: current)
        legacy.parentalPIN = nil
        legacy.parentalPINRevision = nil

        XCTAssertEqual(legacy.merged(into: current).parentalPIN?.matches(pin: "4821"), true)
    }

    func testTheModelReadsThePINFromTheFirstProfileOnly() {
        let model = makeModel()
        let second = model.add(name: "Second")
        var polluted = second
        polluted.replaceParentalPIN(with: ParentalPIN.make(pin: "9999", iterations: fastIterations))
        model.update(polluted)

        XCTAssertFalse(model.enforcesKidsRestrictions, "Only the first profile anchors the PIN")
        XCTAssertFalse(model.matchesParentalPIN("9999"))
    }

    // MARK: Pairing

    func testPairingKeepsTheReceiversDefaultButAdoptsThePIN() {
        let receiver = makeModel()
        let localDefault = receiver.profiles[0]
        var renamed = localDefault
        renamed.name = "Receiver's own"
        receiver.update(renamed)
        _ = receiver.add(name: "Second") // count > 1 ⇒ configured
        XCTAssertTrue(receiver.firstRunProfileSetupComplete)

        var sender = localDefault
        sender.name = "Sender's default"
        sender.replaceParentalPIN(with: ParentalPIN.make(pin: "4821", iterations: fastIterations))
        receiver.importProfiles([sender])

        XCTAssertEqual(receiver.profiles.first?.name, "Receiver's own")
        XCTAssertTrue(receiver.matchesParentalPIN("4821"), "The PIN must survive the clobber guard")
    }

    func testPairingDoesNotRollBackANewerLocalPIN() {
        let receiver = makeModel()
        _ = receiver.add(name: "Second")
        receiver.setParentalPIN(ParentalPIN.make(pin: "1111", iterations: fastIterations))
        let current = receiver.profiles[0]

        var stale = current
        stale.parentalPIN = ParentalPIN.make(pin: "4821", iterations: fastIterations)
        stale.parentalPINRevision = ProfileLockRevision(counter: 0, nonce: "older")
        receiver.importProfiles([stale])

        XCTAssertTrue(receiver.matchesParentalPIN("1111"))
        XCTAssertFalse(receiver.matchesParentalPIN("4821"))
    }

    func testPairingCannotClearAKidsFlagWithAStaleCopy() {
        let receiver = makeModel()
        let kid = receiver.add(name: "Kid", isKidsProfile: true)

        var stale = kid
        stale.isKidsProfile = false
        stale.kidsProfileRevision = ProfileLockRevision(counter: 0, nonce: "older")
        receiver.importProfiles([stale])

        XCTAssertEqual(
            receiver.profiles.first(where: { $0.id == kid.id })?.isKids, true,
            "A stale sender must not un-restrict a child"
        )
    }

    func testPairingAppliesANewerKidsFlag() throws {
        let receiver = makeModel()
        let kid = receiver.add(name: "Kid", isKidsProfile: true)
        let local = try XCTUnwrap(receiver.profiles.first(where: { $0.id == kid.id }))

        var newer = local
        newer.isKidsProfile = false
        newer.kidsProfileRevision = .next(after: local.effectiveKidsProfileRevision)
        receiver.importProfiles([newer])

        XCTAssertEqual(receiver.profiles.first(where: { $0.id == kid.id })?.isKids, false)
    }

    func testPairingCannotClearAProfileLockWithAStaleCopy() {
        let receiver = makeModel()
        let second = receiver.add(name: "Second")
        var locked = second
        locked.replaceLock(with: ProfileLock.make(pin: "1234", iterations: fastIterations))
        receiver.update(locked)

        var stale = second
        stale.lock = nil
        stale.lockRevision = ProfileLockRevision(counter: 0, nonce: "older")
        receiver.importProfiles([stale])

        XCTAssertNotNil(
            receiver.profiles.first(where: { $0.id == second.id })?.lock,
            "A stale sender must not remove a lock"
        )
    }
}

@MainActor
final class ParentalFallbackTests: XCTestCase {

    private let fastIterations = 64

    private func makeModel() -> ProfilesModel {
        let suite = "ParentalFallbackTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return ProfilesModel(store: ProfileStore(defaults: defaults))
    }

    func testDeletingOneKidsProfileFallsBackToTheOtherKidsProfile() {
        let model = makeModel()
        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        let first = model.add(name: "Kid A", isKidsProfile: true)
        let second = model.add(name: "Kid B", isKidsProfile: true)
        model.select(first.id)

        model.remove(first.id)

        XCTAssertEqual(
            model.activeProfileID, second.id,
            "A restricted profile must not fall through to a grown-up one"
        )
        XCTAssertTrue(model.enforcesKidsRestrictions)
        XCTAssertTrue(model.managementRequiresParentalPIN)
    }

    func testWithoutAPINTheFallbackIsUnchanged() {
        let model = makeModel()
        let grownUp = model.profiles[0]
        let kidA = model.add(name: "Kid A", isKidsProfile: true)
        _ = model.add(name: "Kid B", isKidsProfile: true)
        model.select(kidA.id)

        model.remove(kidA.id)

        XCTAssertEqual(model.activeProfileID, grownUp.id)
    }

    func testDeletingAGrownUpProfileIsUnaffected() {
        let model = makeModel()
        let grownUp = model.profiles[0]
        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        _ = model.add(name: "Kid", isKidsProfile: true)
        let other = model.add(name: "Guest")
        model.select(other.id)

        model.remove(other.id)

        XCTAssertEqual(model.activeProfileID, grownUp.id)
    }
}

final class ProfileLockRevisionOrderingTests: XCTestCase {

    func testAHigherCounterAlwaysWins() {
        let older = ProfileLockRevision(counter: 1, nonce: "zzz")
        let newer = ProfileLockRevision(counter: 2, nonce: "aaa")
        XCTAssertTrue(older < newer, "Counter outranks the nonce")
    }

    func testEqualCountersFallBackToTheNonce() {
        let a = ProfileLockRevision(counter: 3, nonce: "aaa")
        let b = ProfileLockRevision(counter: 3, nonce: "bbb")
        XCTAssertTrue(a < b)
        XCTAssertFalse(b < a)
    }

    func testTheTiebreakIsSymmetric() {
        let a = ProfileLockRevision(counter: 3, nonce: "aaa")
        let b = ProfileLockRevision(counter: 3, nonce: "bbb")
        XCTAssertEqual(max(a, b), max(b, a))
    }

    func testNextAlwaysOutranksWhatItFollows() {
        let first = ProfileLockRevision.next(after: nil)
        let second = ProfileLockRevision.next(after: first)
        XCTAssertTrue(first < second)
        XCTAssertEqual(first.counter, 1)
    }

    func testALegacyRevisionLosesToAnyRealEdit() throws {
        let lock = try XCTUnwrap(ProfileLock.make(pin: "4821", iterations: 64))
        let legacy = ProfileLockRevision.legacy(for: lock)
        XCTAssertTrue(legacy < ProfileLockRevision.next(after: legacy))
    }
}

@MainActor
final class ParentalEnforcementTests: XCTestCase {

    private let fastIterations = 64

    private func makeDefaults() -> UserDefaults {
        let suite = "ParentalEnforcementTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeHousehold(
        defaults: UserDefaults? = nil
    ) -> (model: ProfilesModel, adult: Profile, kid: Profile) {
        let model = ProfilesModel(store: ProfileStore(defaults: defaults ?? makeDefaults()))
        let adult = model.profiles[0]
        let kid = model.add(name: "Kid", isKidsProfile: true)
        return (model, adult, kid)
    }

    // MARK: Management gate

    func testManagementIsWithheldInsideAnEnforcedKidsProfile() {
        let (model, _, kid) = makeHousehold()
        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        model.select(kid.id)
        XCTAssertTrue(model.managementRequiresParentalPIN)
    }

    func testManagementIsAllowedWithoutAPIN() {
        let (model, _, kid) = makeHousehold()
        model.select(kid.id)
        XCTAssertFalse(model.managementRequiresParentalPIN)
    }

    func testManagementIsAllowedFromAGrownUpProfile() {
        let (model, adult, _) = makeHousehold()
        model.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))
        model.select(adult.id)
        XCTAssertFalse(model.managementRequiresParentalPIN)
    }

    // MARK: The Kids flag must survive a stale peer

    func testAStaleRecordCannotClearTheKidsFlag() {
        let (model, _, kid) = makeHousehold()
        let stale = kid            // captured before it became a Kids Profile
        var nowKids = kid
        nowKids.isKids = true
        model.update(nowKids)

        var renamedElsewhere = stale
        renamedElsewhere.name = "Renamed"
        renamedElsewhere.isKidsProfile = nil

        let merged = ProfileSyncDTO(profile: renamedElsewhere).merged(into: nowKids)
        XCTAssertEqual(merged.name, "Renamed")
        XCTAssertTrue(merged.isKids, "A stale record must not lift the restriction")
    }

    func testADeliberateKidsRemovalWins() {
        let (model, _, kid) = makeHousehold()
        var nowKids = kid
        nowKids.isKids = true
        model.update(nowKids)

        var lifted = nowKids
        lifted.isKids = false

        let merged = ProfileSyncDTO(profile: lifted).merged(into: nowKids)
        XCTAssertFalse(merged.isKids)
    }

    // MARK: Migration

    func testMigrationDoesNotResurrectARemovedPIN() {
        let defaults = makeDefaults()
        let store = ProfileStore(defaults: defaults)
        store.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))

        let first = ProfilesModel(store: store)
        XCTAssertTrue(first.enforcesKidsRestrictions)
        first.setParentalPIN(nil)
        XCTAssertFalse(first.enforcesKidsRestrictions)

        // Another device can still hold a local PIN after migration clears the first
        // device’s copy.
        store.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))

        let second = ProfilesModel(store: ProfileStore(defaults: defaults))
        XCTAssertFalse(second.enforcesKidsRestrictions, "A removed PIN must stay removed")
        XCTAssertFalse(second.matchesParentalPIN("4821"))
    }

    func testMigrationMovesADeviceLocalPINOntoTheSyncedAnchor() {
        let defaults = makeDefaults()
        let store = ProfileStore(defaults: defaults)
        store.setParentalPIN(ParentalPIN.make(pin: "4821", iterations: fastIterations))

        let model = ProfilesModel(store: store)
        XCTAssertNotNil(model.profiles.first?.parentalPIN, "It must ride the profile so it syncs")
        XCTAssertNil(store.parentalPIN(), "And the device-local copy is retired")
        XCTAssertTrue(model.matchesParentalPIN("4821"))
    }
}
