import XCTest
@testable import CoreModels

final class ProfileLockTests: XCTestCase {

    private let fastIterations = 64

    // MARK: PIN validation

    func testAcceptsExactlyFourASCIIDigits() {
        XCTAssertTrue(ProfileLock.isValidPIN("0000"))
        XCTAssertTrue(ProfileLock.isValidPIN("9184"))
    }

    func testRejectsWrongLength() {
        XCTAssertFalse(ProfileLock.isValidPIN(""))
        XCTAssertFalse(ProfileLock.isValidPIN("123"))
        XCTAssertFalse(ProfileLock.isValidPIN("12345"))
    }

    func testRejectsNonASCIIDigitsAndLetters() {
        XCTAssertFalse(ProfileLock.isValidPIN("12a4"))
        XCTAssertFalse(ProfileLock.isValidPIN("١٢٣٤"))
        XCTAssertFalse(ProfileLock.isValidPIN("12 4"))
    }

    // MARK: Verification

    func testAsynchronousVerificationPreservesVerifierAndRejectsCancellation() async throws {
        let lock = try XCTUnwrap(ProfileLock.make(pin: "4821", iterations: fastIterations))
        let accepted = await lock.matchesOffMainActor(pin: "4821")
        let rejected = await lock.matchesOffMainActor(pin: "0000")
        XCTAssertTrue(accepted)
        XCTAssertFalse(rejected)
        let attempt = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await lock.matchesOffMainActor(pin: "4821")
        }
        let cancelled = await attempt.value
        XCTAssertFalse(cancelled)
    }

    func testCorrectPINMatches() throws {
        let lock = try XCTUnwrap(ProfileLock.make(pin: "4821", iterations: fastIterations))
        XCTAssertTrue(lock.matches(pin: "4821"))
    }

    func testWrongPINDoesNotMatch() throws {
        let lock = try XCTUnwrap(ProfileLock.make(pin: "4821", iterations: fastIterations))
        XCTAssertFalse(lock.matches(pin: "4822"))
        XCTAssertFalse(lock.matches(pin: "1284"))
    }

    func testMalformedPINDoesNotMatch() throws {
        let lock = try XCTUnwrap(ProfileLock.make(pin: "4821", iterations: fastIterations))
        XCTAssertFalse(lock.matches(pin: "482"))
        XCTAssertFalse(lock.matches(pin: ""))
    }

    func testMakeRejectsInvalidPIN() {
        XCTAssertNil(ProfileLock.make(pin: "abc", iterations: fastIterations))
        XCTAssertNil(ProfileLock.make(pin: "12345", iterations: fastIterations))
    }

    // MARK: Storage shape

    func testStoredFieldsNeverContainThePIN() throws {
        let lock = try XCTUnwrap(ProfileLock.make(pin: "4821", iterations: fastIterations))
        XCTAssertFalse(lock.verifier.contains("4821"))
        XCTAssertFalse(lock.salt.contains("4821"))
    }

    func testSamePINProducesDifferentVerifiersAcrossLocks() throws {
        let a = try XCTUnwrap(ProfileLock.make(pin: "4821", iterations: fastIterations))
        let b = try XCTUnwrap(ProfileLock.make(pin: "4821", iterations: fastIterations))
        XCTAssertNotEqual(a.salt, b.salt)
        XCTAssertNotEqual(a.verifier, b.verifier)
        XCTAssertTrue(a.matches(pin: "4821"))
        XCTAssertTrue(b.matches(pin: "4821"))
    }

    func testVerificationUsesTheLocksOwnIterationCount() throws {
        let lock = try XCTUnwrap(ProfileLock.make(pin: "1357", iterations: fastIterations))
        XCTAssertEqual(lock.iterations, fastIterations)
        XCTAssertNotEqual(lock.iterations, ProfileLock.defaultIterations)
        XCTAssertTrue(lock.matches(pin: "1357"))
    }

    // MARK: Codable / migration

    func testRoundTripsThroughJSON() throws {
        let lock = try XCTUnwrap(ProfileLock.make(pin: "2468", matchesPlexPIN: true, iterations: fastIterations))
        let data = try JSONEncoder().encode(lock)
        let decoded = try JSONDecoder().decode(ProfileLock.self, from: data)
        XCTAssertEqual(decoded, lock)
        XCTAssertTrue(decoded.matches(pin: "2468"))
        XCTAssertTrue(decoded.matchesPlexPIN)
    }

    func testProfileWithoutLockDecodesAsUnlocked() throws {
        let legacy = #"{"id":"p1","name":"Kid","avatarSymbol":"star","colorIndex":0,"createdAt":0}"#
        let profile = try JSONDecoder().decode(Profile.self, from: Data(legacy.utf8))
        XCTAssertNil(profile.lock)
        XCTAssertFalse(profile.isLocked)
    }

    func testProfileWithLockReportsLocked() throws {
        var profile = Profile(name: "Brando")
        XCTAssertFalse(profile.isLocked)
        profile.lock = ProfileLock.make(pin: "1111", iterations: fastIterations)
        XCTAssertTrue(profile.isLocked)
    }

    // MARK: Sync

    func testLockSurvivesTheProfileSyncDTO() throws {
        var profile = Profile(name: "Brando")
        profile.lock = ProfileLock.make(pin: "5309", iterations: fastIterations)

        let restored = ProfileSyncDTO(profile: profile).makeProfile()
        XCTAssertEqual(restored.lock, profile.lock)
        XCTAssertTrue(try XCTUnwrap(restored.lock).matches(pin: "5309"))
    }

    func testMergingASyncedLockOntoALocalProfile() throws {
        var remote = Profile(id: "p1", name: "Brando")
        remote.lock = ProfileLock.make(pin: "5309", iterations: fastIterations)
        var local = Profile(id: "p1", name: "Brando", plexHomeUserID: "home-1")

        local = ProfileSyncDTO(profile: remote).merged(into: local)
        XCTAssertEqual(local.lock, remote.lock)
        XCTAssertEqual(local.plexHomeUserID, "home-1")
    }

    func testClearingALockPropagatesThroughTheDTO() throws {
        var local = Profile(id: "p1", name: "Brando")
        local.replaceLock(with: ProfileLock.make(pin: "5309", iterations: fastIterations))

        var remote = local
        remote.replaceLock(with: nil)

        local = ProfileSyncDTO(profile: remote).merged(into: local)
        XCTAssertNil(local.lock)
    }

    func testAPeerThatNeverHadTheLockCannotClearIt() throws {
        var local = Profile(id: "p1", name: "Brando")
        local.replaceLock(with: ProfileLock.make(pin: "5309", iterations: fastIterations))

        var oblivious = Profile(id: "p1", name: "Renamed")
        oblivious.lock = nil

        local = ProfileSyncDTO(profile: oblivious).merged(into: local)
        XCTAssertEqual(local.name, "Renamed")
        XCTAssertNotNil(local.lock, "A stale record must not unlock a profile")
    }
}

final class KidsProfileTests: XCTestCase {

    func testDefaultsToUnrestricted() {
        let profile = Profile(name: "Brando")
        XCTAssertFalse(profile.isKids)
        XCTAssertNil(profile.isKidsProfile)
    }

    func testSettingAndClearingTheFlag() {
        var profile = Profile(name: "Kid")
        profile.isKids = true
        XCTAssertTrue(profile.isKids)
        profile.isKids = false
        XCTAssertFalse(profile.isKids)
    }

    func testLegacyProfileDecodesAsUnrestricted() throws {
        let legacy = #"{"id":"p1","name":"Kid","avatarSymbol":"star","colorIndex":0,"createdAt":0}"#
        let profile = try JSONDecoder().decode(Profile.self, from: Data(legacy.utf8))
        XCTAssertFalse(profile.isKids)
    }

    /// Older peers omit cleared flags, and sync requires the re-encoded record to match the
    /// original bytes.
    func testClearedFlagIsOmittedFromTheEncodingRatherThanWrittenAsFalse() throws {
        var profile = Profile(name: "Kid")
        profile.isKids = true
        profile.isKids = false

        let json = String(decoding: try JSONEncoder().encode(profile), as: UTF8.self)
        XCTAssertFalse(json.contains("isKidsProfile"), json)
    }

    func testFlagSurvivesTheSyncRoundTrip() {
        var profile = Profile(name: "Kid")
        profile.isKids = true

        let restored = ProfileSyncDTO(profile: profile).makeProfile()
        XCTAssertTrue(restored.isKids, "a restriction that stayed on one device wouldn't restrict anything")
    }

    func testMergingPreservesDeviceLocalStateWhileApplyingTheFlag() {
        var remote = Profile(id: "p1", name: "Kid")
        remote.isKids = true
        var local = Profile(id: "p1", name: "Kid", plexHomeUserID: "home-1")

        local = ProfileSyncDTO(profile: remote).merged(into: local)
        XCTAssertTrue(local.isKids)
        XCTAssertEqual(local.plexHomeUserID, "home-1")
    }

    func testClearingTheFlagPropagates() {
        var local = Profile(id: "p1", name: "Kid")
        local.isKids = true

        var remote = local
        remote.isKids = false

        local = ProfileSyncDTO(profile: remote).merged(into: local)
        XCTAssertFalse(local.isKids)
    }

    func testAPeerThatNeverKnewCannotLiftTheRestriction() {
        var local = Profile(id: "p1", name: "Kid")
        local.isKids = true

        var oblivious = Profile(id: "p1", name: "Renamed")
        oblivious.isKidsProfile = nil

        local = ProfileSyncDTO(profile: oblivious).merged(into: local)
        XCTAssertEqual(local.name, "Renamed")
        XCTAssertTrue(local.isKids, "A stale record must not un-restrict a child")
    }

    func testRestrictionAndLockAreIndependent() {
        var kid = Profile(name: "Kid")
        kid.isKids = true
        XCTAssertTrue(kid.isKids)
        XCTAssertFalse(kid.isLocked, "a kids profile is normally left open")

        var adult = Profile(name: "Brando")
        adult.lock = ProfileLock.make(pin: "4821", iterations: 64)
        XCTAssertTrue(adult.isLocked)
        XCTAssertFalse(adult.isKids)
    }
}

final class ProfileSetupGateTests: XCTestCase {

    func testExistingProfilesAreNotAwaitingSetup() throws {
        let legacy = #"{"id":"p1","name":"Kid","avatarSymbol":"star","colorIndex":0,"createdAt":0}"#
        let profile = try JSONDecoder().decode(Profile.self, from: Data(legacy.utf8))
        XCTAssertFalse(profile.needsSetup, "a profile from before this existed is already set up")
    }

    func testDefaultIsNotAwaitingSetup() {
        XCTAssertFalse(Profile(name: "Brando").needsSetup)
    }

    func testFlagRoundTrips() {
        var profile = Profile(name: "New")
        profile.needsSetup = true
        XCTAssertTrue(profile.needsSetup)
        profile.needsSetup = false
        XCTAssertFalse(profile.needsSetup)
    }

    func testClearedFlagIsOmittedRatherThanWrittenAsFalse() throws {
        var profile = Profile(name: "New")
        profile.needsSetup = true
        profile.needsSetup = false
        let json = String(decoding: try JSONEncoder().encode(profile), as: UTF8.self)
        XCTAssertFalse(json.contains("isAwaitingSetup"), json)
    }

    func testFlagSurvivesTheSyncRoundTrip() {
        var profile = Profile(name: "New")
        profile.needsSetup = true
        XCTAssertTrue(ProfileSyncDTO(profile: profile).makeProfile().needsSetup)
    }

    func testCompletingSetupPropagatesThroughTheDTO() {
        var local = Profile(id: "p1", name: "New")
        local.needsSetup = true

        var remoteDone = Profile(id: "p1", name: "New")
        remoteDone.needsSetup = false
        local = ProfileSyncDTO(profile: remoteDone).merged(into: local)
        XCTAssertFalse(local.needsSetup)
    }
}
