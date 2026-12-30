import XCTest
@testable import CoreModels

final class ProfileModelTests: XCTestCase {
    @MainActor
    func testUnlockProofIsBoundToLockAndCurrentSelection() throws {
        let suite = "ProfileUnlockSession.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        var original = profiles.activeProfile
        original.lock = try XCTUnwrap(ProfileLock.make(pin: "1357", iterations: 64))
        profiles.update(original)
        let other = profiles.add(name: "Other")
        profiles.noteProfileUnlocked(original.id)
        XCTAssertTrue(profiles.isProfileUnlocked(original.id))
        let generation = profiles.selectionGeneration
        profiles.select(original.id)
        XCTAssertEqual(profiles.selectionGeneration, generation)
        XCTAssertTrue(profiles.isProfileUnlocked(original.id))

        profiles.select(other.id)
        XCTAssertGreaterThan(profiles.selectionGeneration, generation)
        XCTAssertFalse(profiles.isProfileUnlocked(original.id))
        profiles.select(original.id)
        XCTAssertFalse(profiles.isProfileUnlocked(original.id))
        profiles.noteProfileUnlocked(original.id)
        original.replaceLock(with: ProfileLock.make(pin: "2468", iterations: 64))
        profiles.update(original)
        XCTAssertFalse(profiles.isProfileUnlocked(original.id), "A changed verifier invalidates old proof.")
        profiles.noteProfileUnlocked(original.id)
        profiles.forgetProfileUnlock(original.id)
        XCTAssertFalse(profiles.isProfileUnlocked(original.id))
    }

    func testPlexProtectionVerificationSurvivesRoundTripButLegacyFlagsRemainUnverified() throws {
        let binding = PlexHomeUserBinding(homeUserID: "parent", name: "Parent", requiresPIN: false)
        let encoded = try JSONEncoder().encode(binding)
        XCTAssertEqual(try JSONDecoder().decode(PlexHomeUserBinding.self, from: encoded), binding)
        let legacy = try JSONDecoder().decode(PlexHomeUserBinding.self, from: Data(
            #"{"homeUserID":"parent","name":"Parent","requiresPIN":false}"#.utf8
        ))
        XCTAssertNil(legacy.pinRequirementVerified)
        let profile = Profile(
            name: "Parent", plexHomeUserID: "parent", plexHomeUserName: "Parent",
            plexHomeUserAccountID: "a", plexHomeUserRequiresPIN: false
        )
        XCTAssertNil(profile.homeUserBinding(forPlexAccount: "a")?.pinRequirementVerified)
        let migrated = profile.settingHomeUserBinding(binding, forPlexAccount: "b")
        XCTAssertNil(migrated.homeUserBinding(forPlexAccount: "a")?.pinRequirementVerified)
        XCTAssertEqual(migrated.homeUserBinding(forPlexAccount: "b")?.pinRequirementVerified, true)
    }

    func testDefaultProfileUsesNilNamespaceOnlyWhenDefault() {
        let p = Profile(id: "abc", name: "Mom")
        XCTAssertNil(p.settingsNamespace(isDefault: true))
        XCTAssertEqual(p.settingsNamespace(isDefault: false), "abc")
    }

    func testColorIndexIsClampedAndWraps() {
        XCTAssertEqual(Profile(name: "A", colorIndex: 0).clampedColorIndex, 0)
        XCTAssertEqual(Profile(name: "A", colorIndex: Profile.tileColorCount).clampedColorIndex, 0)
        XCTAssertEqual(Profile(name: "A", colorIndex: -1).clampedColorIndex,
                       Profile.tileColorCount - 1)
    }

    func testCodableRoundTrip() throws {
        let p = Profile(
            id: "p1",
            name: "Dad",
            avatarSymbol: "film.fill",
            colorIndex: 3,
            createdAt: Date(timeIntervalSince1970: 100),
            linkedAccountID: "acct-9"
        )
        let data = try JSONEncoder().encode(p)
        XCTAssertEqual(try JSONDecoder().decode(Profile.self, from: data), p)
    }

    func testSettingSeerrUserSetsAndClears() throws {
        let base = Profile(id: "p1", name: "Dad")
        XCTAssertNil(base.seerrUserID)

        let server = try XCTUnwrap(SeerServerIdentity(baseURL: XCTUnwrap(URL(string: "https://requests.example.com"))))
        let mapped = base.settingSeerrUser(
            id: 7, name: "Dad (Seerr)", avatarURL: "https://x/y.png", serverIdentity: server
        )
        XCTAssertEqual(mapped.seerrUserID, 7)
        XCTAssertEqual(mapped.seerrUserName, "Dad (Seerr)")
        XCTAssertEqual(mapped.seerrUserAvatarURL, "https://x/y.png")
        XCTAssertEqual(mapped.seerrRequestIdentity, .user(id: 7, server: server))

        let cleared = mapped.settingSeerrUser(id: nil)
        XCTAssertNil(cleared.seerrUserID)
        XCTAssertNil(cleared.seerrUserName, "Clearing the id drops the cached name")
        XCTAssertNil(cleared.seerrUserAvatarURL)
        XCTAssertNil(cleared.seerrServerIdentity)
        XCTAssertEqual(cleared.seerrRequestIdentity, .admin)
    }

    func testSeerrUserMappingSurvivesCodableRoundTrip() throws {
        let server = try XCTUnwrap(SeerServerIdentity(baseURL: XCTUnwrap(URL(string: "https://requests.example.com"))))
        let p = Profile(id: "p2", name: "Mom").settingSeerrUser(
            id: 42, name: "Mom", avatarURL: nil, serverIdentity: server
        )
        let data = try JSONEncoder().encode(p)
        let decoded = try JSONDecoder().decode(Profile.self, from: data)
        XCTAssertEqual(decoded.seerrUserID, 42)
        XCTAssertEqual(decoded.seerrServerIdentity, server)
        XCTAssertFalse(decoded.seerrRequestIdentity.requiresRelink(to: server))
        XCTAssertEqual(decoded, p)
    }

    func testLegacySeerrMappingRequiresConfirmation() throws {
        let json = #"{"id":"p3","name":"Kid","avatarSymbol":"star.circle.fill","colorIndex":0,"createdAt":0,"seerrUserID":7,"seerrUserName":"Kid"}"#
        let decoded = try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.seerrUserID, 7)
        XCTAssertEqual(decoded.seerrUserName, "Kid")
        XCTAssertNil(decoded.seerrServerIdentity)
        XCTAssertEqual(decoded.seerrRequestIdentity, .user(id: 7, server: nil))
        let server = try XCTUnwrap(SeerServerIdentity(baseURL: XCTUnwrap(URL(string: "https://requests.example.com"))))
        XCTAssertTrue(decoded.seerrRequestIdentity.requiresRelink(to: server))

        let confirmed = decoded.settingSeerrUser(
            id: decoded.seerrUserID, name: decoded.seerrUserName, serverIdentity: server
        )
        XCTAssertFalse(confirmed.seerrRequestIdentity.requiresRelink(to: server))
        XCTAssertEqual(confirmed.seerrUserID, decoded.seerrUserID)
    }

    func testLegacyProfileJSONWithoutSeerrFieldsDecodesToNil() throws {
        let legacyJSON = #"{"id":"p3","name":"Kid","avatarSymbol":"star.circle.fill","colorIndex":0,"createdAt":0}"#
        let decoded = try JSONDecoder().decode(Profile.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.id, "p3")
        XCTAssertNil(decoded.seerrUserID)
        XCTAssertNil(decoded.seerrUserName)
    }

    // MARK: Avatar symbols

    func testDefaultAvatarSymbolIsStablePerson() {
        XCTAssertEqual(Profile.defaultAvatarSymbols.first, "person.crop.circle.fill")
    }

    func testDefaultAvatarSymbolsAreTheFlattenedCategories() {
        XCTAssertEqual(
            Profile.defaultAvatarSymbols,
            Profile.avatarSymbolCategories.flatMap(\.symbols)
        )
    }

    func testAvatarSymbolsHaveNoDuplicates() {
        let all = Profile.defaultAvatarSymbols
        XCTAssertEqual(all.count, Set(all).count, "Avatar symbols should be unique")
    }

    func testAvatarSymbolCategoriesAreNonEmpty() {
        XCTAssertFalse(Profile.avatarSymbolCategories.isEmpty)
        for category in Profile.avatarSymbolCategories {
            XCTAssertFalse(category.id.isEmpty)
            XCTAssertFalse(String(localized: category.title).isEmpty)
            XCTAssertFalse(category.symbols.isEmpty, "\(category.id) has no symbols")
        }
    }

    func testEveryAvatarCategoryHasEightSymbols() {
        for category in Profile.avatarSymbolCategories {
            XCTAssertEqual(category.symbols.count, 8, "\(category.title) must hold exactly 8 symbols")
        }
    }

    // MARK: Emoji avatars

    func testEmojiCategoriesAreEightWideAndNonEmpty() {
        XCTAssertFalse(Profile.avatarEmojiCategories.isEmpty)
        for category in Profile.avatarEmojiCategories {
            XCTAssertFalse(category.id.isEmpty)
            XCTAssertFalse(String(localized: category.title).isEmpty)
            XCTAssertFalse(category.emojis.isEmpty, "\(category.id) has no emoji")
            XCTAssertEqual(category.emojis.count % 8, 0, "\(category.id) should be a multiple of 8")
        }
    }

    func testAvatarEmojiAvailabilityGate() {
        let safe = AvatarEmoji("😎")
        let new = AvatarEmoji("🫩", minMajor: 18, minMinor: 4)
        XCTAssertTrue(safe.isAvailable(osMajor: 18, osMinor: 0))
        XCTAssertFalse(new.isAvailable(osMajor: 18, osMinor: 0))
        XCTAssertFalse(new.isAvailable(osMajor: 18, osMinor: 3))
        XCTAssertTrue(new.isAvailable(osMajor: 18, osMinor: 4))
        XCTAssertTrue(new.isAvailable(osMajor: 19, osMinor: 0))
    }

    func testAvailableEmojisFilterByOS() {
        let cat = AvatarEmojiCategory(id: "t", title: "T", emojis: [
            AvatarEmoji("😎"), AvatarEmoji("🫩", minMajor: 18, minMinor: 4)
        ])
        XCTAssertEqual(cat.availableEmojis(osMajor: 18, osMinor: 0).map(\.value), ["😎"])
        XCTAssertEqual(cat.availableEmojis(osMajor: 18, osMinor: 4).map(\.value), ["😎", "🫩"])
    }

    func testRandomAvatarEmojiIsFromUngatedPool() {
        let ungated = Set(
            Profile.avatarEmojiCategories.flatMap(\.emojis).filter { $0.minMajor == 0 }.map(\.value)
        )
        XCTAssertFalse(ungated.isEmpty)
        for _ in 0..<50 {
            XCTAssertTrue(ungated.contains(Profile.randomAvatarEmoji()))
        }
    }

    func testAvatarEmojiRoundTripsAndDefaultsNil() throws {
        XCTAssertNil(Profile(name: "A").avatarEmoji)
        XCTAssertNil(Profile(name: "A").avatarEmojiColorIndex)
        let p = Profile(name: "Kid", avatarEmoji: "🦖", avatarEmojiColorIndex: 3)
        let decoded = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(decoded.avatarEmoji, "🦖")
        XCTAssertEqual(decoded.avatarEmojiColorIndex, 3)
        XCTAssertEqual(decoded, p)
    }

    func testLegacyProfileJSONWithoutAvatarEmojiDecodesToNil() throws {
        let legacyJSON = #"{"id":"p9","name":"Dad","avatarSymbol":"person.fill","colorIndex":1,"createdAt":0}"#
        let decoded = try JSONDecoder().decode(Profile.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.avatarEmoji)
        XCTAssertNil(decoded.avatarEmojiColorIndex)
    }

    // MARK: Suggested colour for new profiles

    func testSuggestedColorIndexPicksFirstUnused() {
        XCTAssertEqual(Profile.suggestedColorIndex(existingColorIndices: []), 0)
        XCTAssertEqual(Profile.suggestedColorIndex(existingColorIndices: [0]), 1)
        XCTAssertEqual(Profile.suggestedColorIndex(existingColorIndices: [0, 1, 2]), 3)
        XCTAssertEqual(Profile.suggestedColorIndex(existingColorIndices: [2, 0]), 1)
    }

    func testSuggestedColorIndexNormalizesOutOfRange() {
        XCTAssertEqual(
            Profile.suggestedColorIndex(existingColorIndices: [Profile.tileColorCount]), // wraps to 0
            1
        )
    }

    func testSuggestedColorIndexRotatesWhenAllUsed() {
        let all = Array(0..<Profile.tileColorCount)
        XCTAssertEqual(
            Profile.suggestedColorIndex(existingColorIndices: all),
            all.count % Profile.tileColorCount
        )
    }
}
