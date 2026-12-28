import XCTest
@testable import CoreModels

/// Covers the first-run profile-seed building blocks: the household-wide
/// "setup complete" gate and seeding the default profile's identity from the
/// first sign-in. The state-machine detour itself is covered in FeatureAuthTests.
final class FirstRunProfileSeedStoreTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "FirstRunProfileSeedTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @MainActor
    func testLegacyRenameDoesNotUndoAvatarChoiceOrEchoStrippedPhotoFields() throws {
        let model = ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        var profile = model.activeProfile
        profile.avatarEmoji = nil
        profile.avatarPhotoDeclined = true
        var legacy = ProfileSyncDTO(profile: profile)
        legacy.name = "Renamed"
        legacy.avatarPhotoDeclined = nil
        let renamed = legacy.merged(into: profile)
        XCTAssertFalse(renamed.awaitsServerPhoto)
        XCTAssertEqual(ProfileSyncDTO(profile: renamed), legacy)

        let source = ProfilePhotoSource(accountID: "plex", homeUserID: "viewer")
        let cached = URL(string: "plozz-profile-photo://viewer/one")!
        let thumb = URL(string: "https://plex.tv/users/viewer/avatar")!
        profile.setAvatarPhoto(cached.absoluteString, source: source, publicURL: thumb.absoluteString)
        legacy = ProfileSyncDTO(profile: profile)
        legacy.avatarImageURL = nil
        model.update(legacy.merged(into: profile))
        try model.applyServerPhoto(cached, source: source, publicURL: thumb) { _ in nil }
        XCTAssertEqual(model.activeProfile.avatarImageURL, cached.absoluteString)
        XCTAssertEqual(ProfileSyncDTO(profile: model.activeProfile), legacy)
        let moved = thumb.appending(queryItems: [.init(name: "v", value: "2")])
        try model.applyServerPhoto(cached, source: source, publicURL: moved) { _ in nil }
        XCTAssertEqual(ProfileSyncDTO(profile: model.activeProfile).avatarImageURL, moved.absoluteString)
    }

    func testFirstRunSetupFlagDefaultsFalseAndPersists() {
        let defaults = makeDefaults()
        let store = ProfileStore(defaults: defaults)
        XCTAssertFalse(store.firstRunProfileSetupComplete(),
                       "A brand-new install must report first-run setup as incomplete")
        store.setFirstRunProfileSetupComplete(true)
        XCTAssertTrue(store.firstRunProfileSetupComplete())
        // A fresh store over the same backing must still see it done, so
        // re-adding a server after signing out never re-runs first-run setup.
        XCTAssertTrue(ProfileStore(defaults: defaults).firstRunProfileSetupComplete())
    }
}

@MainActor
final class FirstRunProfileSeedModelTests: XCTestCase {
    func testBorrowedPhotoFollowsRemovalAndReplacementUntilViewerChoosesAnEmoji() throws {
        let defaults = makeDefaults()
        let model = ProfilesModel(store: ProfileStore(defaults: defaults))
        let source = ProfilePhotoSource(accountID: "other-account", homeUserID: "borrowed-user")
        let old = "https://fixture.test/original"
        let new = URL(string: "https://fixture.test/replacement")!
        model.seedDefaultProfileIdentity(name: "Viewer", avatarImageURL: old)
        try model.applyServerPhoto(nil, source: source) { $0 == old ? source : nil }
        XCTAssertNil(model.activeProfile.avatarImageURL)
        XCTAssertEqual(model.activeProfile.avatarPhotoSource, source)
        try model.applyServerPhoto(new, source: source) { _ in nil }
        let reopened = ProfilesModel(store: ProfileStore(defaults: defaults)).activeProfile
        XCTAssertEqual(reopened.avatarImageURL, new.absoluteString)
        let portable = ProfileSyncDTO(profile: reopened)
        XCTAssertEqual(portable.avatarImageURL, new.absoluteString)
        XCTAssertEqual(portable.makeProfile().avatarPhotoSource, source)
        XCTAssertEqual(portable.merged(into: reopened).avatarImageURL, new.absoluteString)
        XCTAssertNil(reopened.homeUserBinding(forPlexAccount: source.accountID))
        XCTAssertNil(reopened.linkedAccountID)
        var emoji = reopened
        emoji.avatarPhotoSource = nil
        emoji.avatarImageURL = nil
        emoji.avatarEmoji = "X"
        model.update(emoji)
        try model.applyServerPhoto(new, source: source) { _ in nil }
        XCTAssertEqual(model.activeProfile, emoji)
    }

    func testRefreshRelinksPhotoSourceWrittenByAnotherDevice() throws {
        let model = ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        var profile = model.activeProfile
        profile.setAvatarPhoto("https://plex.tv/users/kid/avatar", source: .init(accountID: "other-device", homeUserID: "kid"))
        model.update(profile)
        let local = ProfilePhotoSource(accountID: "this-device", homeUserID: "kid")
        let cached = URL(string: "plozz-profile-photo://owner/revision")!
        let publicURL = URL(string: "https://plex.tv/users/kid/avatar?v=2")!
        try model.applyServerPhoto(cached, source: local, publicURL: publicURL,
                                   relinks: { $0.homeUserID == "kid" }) { _ in nil }
        XCTAssertEqual(model.activeProfile.avatarPhotoSource, local)
        XCTAssertEqual(model.activeProfile.avatarImageURL, cached.absoluteString)
        XCTAssertEqual(ProfileSyncDTO(profile: model.activeProfile).avatarImageURL, publicURL.absoluteString)
    }

    func testRefreshRestoresLostPhotoButNotRemovedPhoto() throws {
        let model = ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        var profile = model.activeProfile
        profile.setAvatarPhoto(nil, source: nil)
        profile.avatarEmoji = nil
        profile.plexHomeImportIdentity = PlexHomeImportIdentity(ownerUserID: "owner", homeUserID: "kid")
        model.update(profile)
        let source = ProfilePhotoSource(accountID: "plex", homeUserID: "kid")
        let cached = URL(string: "plozz-profile-photo://kid/revision")!
        let restores: (Profile) -> Bool = { $0.plexHomeImportIdentity?.homeUserID == "kid" }

        profile.avatarPhotoDeclined = true
        model.update(profile)
        try model.applyServerPhoto(cached, source: source, restores: restores) { _ in nil }
        XCTAssertNil(model.activeProfile.avatarImageURL)
        XCTAssertEqual(ProfileSyncDTO(profile: model.activeProfile).merged(into: profile).avatarPhotoDeclined, true)

        profile.avatarPhotoDeclined = nil
        model.update(profile)
        try model.applyServerPhoto(cached, source: source, restores: restores) { _ in nil }
        XCTAssertEqual(model.activeProfile.avatarPhotoSource, source)
        XCTAssertEqual(model.activeProfile.avatarImageURL, cached.absoluteString)

        // A photo cached before fallbacks existed gains one without new pixels.
        let publicURL = URL(string: "https://plex.tv/users/kid/avatar")!
        XCTAssertNil(model.activeProfile.avatarPhotoFallbackURL)
        try model.applyServerPhoto(cached, source: source, publicURL: publicURL, restores: restores) { _ in nil }
        XCTAssertEqual(ProfileSyncDTO(profile: model.activeProfile).avatarImageURL, publicURL.absoluteString)
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "FirstRunProfileSeedModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testSeedsDefaultProfileNameAndPhoto() {
        let model = ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        XCTAssertEqual(model.profiles.first?.name, "Me")

        model.seedDefaultProfileIdentity(name: "Alice", avatarImageURL: "https://x/a.jpg")

        XCTAssertEqual(model.profiles.first?.name, "Alice")
        XCTAssertEqual(model.profiles.first?.avatarImageURL, "https://x/a.jpg")
    }

    func testSeedIgnoresEmptyValues() {
        let model = ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        model.seedDefaultProfileIdentity(name: "Alice", avatarImageURL: "https://x/a.jpg")

        // Blank name / nil photo must not clobber an already-seeded identity.
        model.seedDefaultProfileIdentity(name: "   ", avatarImageURL: nil)

        XCTAssertEqual(model.profiles.first?.name, "Alice")
        XCTAssertEqual(model.profiles.first?.avatarImageURL, "https://x/a.jpg")
    }

    func testMarkCompletePersistsAcrossReload() {
        let defaults = makeDefaults()
        let model = ProfilesModel(store: ProfileStore(defaults: defaults))
        XCTAssertFalse(model.firstRunProfileSetupComplete)

        model.seedDefaultProfileIdentity(name: "Alice", avatarImageURL: nil)
        model.markFirstRunProfileSetupComplete()
        XCTAssertTrue(model.firstRunProfileSetupComplete)

        let reloaded = ProfilesModel(store: ProfileStore(defaults: defaults))
        XCTAssertTrue(reloaded.firstRunProfileSetupComplete)
        XCTAssertEqual(reloaded.profiles.first?.name, "Alice")
    }

    func testImportedProfilesAwaitingSetupDoNotFinishFirstRun() {
        let defaults = makeDefaults()
        let model = ProfilesModel(store: ProfileStore(defaults: defaults))
        var viewer = model.activeProfile
        viewer.needsSetup = true
        model.update(viewer)
        model.add(name: "Child", isAwaitingSetup: true)
        model.add(name: "Guest", isAwaitingSetup: true)
        XCTAssertFalse(model.firstRunProfileSetupComplete)
        XCTAssertFalse(ProfilesModel(store: ProfileStore(defaults: defaults)).firstRunProfileSetupComplete)
        model.markFirstRunProfileSetupComplete()
        XCTAssertTrue(model.firstRunProfileSetupComplete)
        XCTAssertFalse(model.activeProfile.needsSetup)
        ProfileStore(defaults: defaults).setFirstRunProfileSetupComplete(false)
        XCTAssertTrue(ProfilesModel(store: ProfileStore(defaults: defaults)).firstRunProfileSetupComplete,
                      "A synced configured viewer must not repeat first-run because other Home profiles still need setup.")
    }

    func testConfiguredMultiProfileHouseholdStillSkipsLocalFirstRun() {
        let defaults = makeDefaults()
        let model = ProfilesModel(store: ProfileStore(defaults: defaults))
        model.add(name: "Configured")
        XCTAssertTrue(model.firstRunProfileSetupComplete)
        XCTAssertTrue(ProfilesModel(store: ProfileStore(defaults: defaults)).firstRunProfileSetupComplete)
    }

    func testResetToPristineDefaultCollapsesProfilesAndClearsFlag() {
        let defaults = makeDefaults()
        let model = ProfilesModel(store: ProfileStore(defaults: defaults))
        model.seedDefaultProfileIdentity(name: "Alice", avatarImageURL: "https://x/a.jpg")
        model.markFirstRunProfileSetupComplete()
        _ = model.add(name: "Bob")
        XCTAssertEqual(model.profiles.count, 2)
        XCTAssertTrue(model.firstRunProfileSetupComplete)

        model.resetToPristineDefaultForDebugging()

        // Collapses back to a single pristine "Me" and re-arms first run.
        XCTAssertEqual(model.profiles.count, 1)
        XCTAssertEqual(model.profiles.first?.name, "Me")
        XCTAssertNil(model.profiles.first?.avatarImageURL)
        XCTAssertFalse(model.firstRunProfileSetupComplete)

        // The wipe must persist so the next launch is a genuine first run.
        let reloaded = ProfilesModel(store: ProfileStore(defaults: defaults))
        XCTAssertEqual(reloaded.profiles.count, 1)
        XCTAssertEqual(reloaded.profiles.first?.name, "Me")
        XCTAssertFalse(reloaded.firstRunProfileSetupComplete)
    }
}
