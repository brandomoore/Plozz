import XCTest
@testable import FeatureProfiles
@testable import CoreModels

#if canImport(SwiftUI)
final class ProfileTileColorTests: XCTestCase {
    func testColorForProfileMatchesClampedIndex() {
        // Out-of-range indices wrap into the palette rather than crashing.
        let p = Profile(name: "A", colorIndex: Profile.tileColorCount + 2)
        XCTAssertEqual(ProfileTileColor.color(for: p),
                       ProfileTileColor.color(forIndex: p.clampedColorIndex))
    }

    func testColorForIndexWrapsNegatives() {
        XCTAssertEqual(ProfileTileColor.color(forIndex: -1),
                       ProfileTileColor.color(forIndex: ProfileTileColor.palette.count - 1))
    }

    func testPaletteCoversTileColorCount() {
        XCTAssertGreaterThanOrEqual(ProfileTileColor.palette.count, Profile.tileColorCount)
    }

    func testLegibleForegroundContrastsWithTile() {
        // White tile (index of the white swatch) must take a dark glyph; the
        // black tile a white one. Find them by luminance extremes.
        let rgb = ProfileTileColor.paletteRGB
        let whiteIndex = rgb.firstIndex { $0.r > 0.98 && $0.g > 0.98 && $0.b > 0.98 }
        let blackIndex = rgb.firstIndex { $0.r < 0.15 && $0.g < 0.15 && $0.b < 0.15 }
        XCTAssertNotNil(whiteIndex, "palette should include a white")
        XCTAssertNotNil(blackIndex, "palette should include a black")
        if let w = whiteIndex {
            XCTAssertEqual(ProfileTileColor.legibleForeground(forIndex: w), .black)
        }
        if let b = blackIndex {
            XCTAssertEqual(ProfileTileColor.legibleForeground(forIndex: b), .white)
        }
    }
}

final class ProfileDraftTests: XCTestCase {
    func testDraftCarriesEditedFields() {
        let draft = ProfileDraft(
            id: "p1",
            name: "Sister",
            avatarSymbol: "star.circle.fill",
            colorIndex: 2,
            linkedAccountID: "plex-1",
            activeAccountIDs: ["plex-1", "jelly-1"]
        )
        XCTAssertEqual(draft.id, "p1")
        XCTAssertEqual(draft.name, "Sister")
        XCTAssertEqual(draft.linkedAccountID, "plex-1")
        XCTAssertEqual(Set(draft.activeAccountIDs), ["plex-1", "jelly-1"])
    }
}

final class ProfilePhotoCandidateTests: XCTestCase {
    private func url(_ s: String) -> URL { URL(string: s)! }

    func testNameEditDoesNotRestoreReplacedOrRemovedServerPhoto() {
        let source = ProfilePhotoSource(accountID: "borrowed")
        var profile = Profile(name: "Viewer", avatarImageURL: nil, avatarPhotoSource: source)
        var draft = ProfileDraft(id: profile.id, name: "New name", avatarSymbol: "star", colorIndex: 0,
                                 avatarImageURL: "https://example.test/old")
        draft.applyAvatar(to: &profile)
        XCTAssertNil(profile.avatarImageURL)
        XCTAssertEqual(profile.avatarPhotoSource, source)
        profile.avatarImageURL = "https://example.test/new"
        draft.avatarPhotoSource = source
        draft.applyAvatar(to: &profile)
        XCTAssertEqual(profile.avatarImageURL, "https://example.test/new")
        draft.avatarImageURL = nil
        draft.avatarPhotoSource = nil
        draft.avatarEmoji = "X"
        draft.applyAvatar(to: &profile)
        XCTAssertNil(profile.avatarPhotoSource)
        XCTAssertNil(profile.avatarImageURL)
        XCTAssertEqual(profile.avatarEmoji, "X")
    }

    func testOnlyAnAvatarChoiceTouchesTheServerPhoto() {
        let source = ProfilePhotoSource(accountID: "plex", homeUserID: "kid")
        var restored = Profile(name: "Viewer")
        restored.setAvatarPhoto("plozz-profile-photo://kid/r", source: source)
        // Opened before the photo was restored; only the name changed.
        let rename = ProfileDraft(id: restored.id, name: "New name", avatarSymbol: restored.avatarSymbol,
                                  colorIndex: 0, avatarPhotoChanged: false)
        rename.applyAvatar(to: &restored)
        XCTAssertEqual(restored.avatarPhotoSource, source)
        XCTAssertNil(restored.avatarPhotoDeclined)
        XCTAssertNil(rename.declinesServerPhoto)

        let symbol = ProfileDraft(id: nil, name: "Kid", avatarSymbol: "star.fill", colorIndex: 0)
        XCTAssertEqual(symbol.declinesServerPhoto, true)
        symbol.applyAvatar(to: &restored)
        XCTAssertNil(restored.avatarPhotoSource)
        XCTAssertFalse(restored.awaitsServerPhoto)

        // Live-saved Symbol, then back to the original photo, must reinstate it.
        let back = ProfileDraft(id: restored.id, name: "Viewer", avatarSymbol: restored.avatarSymbol, colorIndex: 0,
                                avatarImageURL: "plozz-profile-photo://kid/r", avatarPhotoSource: source)
        back.applyAvatar(to: &restored)
        XCTAssertEqual(restored.avatarPhotoSource, source)
        XCTAssertNil(restored.avatarPhotoDeclined)
    }

    @MainActor
    func testUntouchedSuggestedEmojiCanAcquirePhotoButPickedEmojiCannot() throws {
        let suite = "ProfilePhotoSuggestion.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ProfilesModel(store: ProfileStore(defaults: defaults))
        var draft = ProfileDraft(id: nil, name: "Viewer", avatarSymbol: "person.fill", colorIndex: 1,
                                 linkedAccountID: "server", avatarEmoji: "X", avatarPhotoChanged: false)
        let suggested = model.addAwaitingSetup(draft, isKids: false)
        draft.avatarPhotoChanged = true
        let picked = model.addAwaitingSetup(draft, isKids: false)
        let source = ProfilePhotoSource(accountID: "server")
        try model.applyServerPhoto(URL(string: "plozz-profile-photo://server/one"), source: source,
                                   restores: { $0.linkedAccountID == "server" }) { _ in nil }
        XCTAssertEqual(model.profiles.first { $0.id == suggested.id }?.avatarPhotoSource, source)
        XCTAssertEqual(model.profiles.first { $0.id == picked.id }, picked)
        var customized = model.activeProfile
        draft.applyAvatar(to: &customized)
        model.update(customized)
        model.seedDefaultProfileIdentity(name: "Viewer", avatarImageURL: "https://example.test/owner", photoSource: source)
        XCTAssertNil(model.activeProfile.avatarPhotoSource)
        XCTAssertEqual(model.activeProfile.avatarEmoji, "X")
    }

    func testGravatarDefaultsAreRecognized() {
        XCTAssertEqual(ServerProfilePhoto.gravatarPhotoProbe(url("https://gravatar.com/avatar/abc?s=240&default=mm")),
                       url("https://gravatar.com/avatar/abc?s=240&d=404"))
        XCTAssertTrue(ProfilePhotoCandidate.isLikelyDefaultAvatar(
            url("https://www.gravatar.com/avatar/abc123?s=200&d=mm")))
        XCTAssertTrue(ProfilePhotoCandidate.isLikelyDefaultAvatar(
            url("https://gravatar.com/avatar/abc?d=404")))
        XCTAssertTrue(ProfilePhotoCandidate.isLikelyDefaultAvatar(
            url("https://gravatar.com/avatar/abc?default=blank")))
    }

    func testPlexDefaultSilhouetteIsRecognized() {
        XCTAssertTrue(ProfilePhotoCandidate.isLikelyDefaultAvatar(
            url("https://plex.tv/assets/images/avatar/default")))
    }

    func testRealPhotosAreNotFiltered() {
        // A custom gravatar (identicon fallback, or a real uploaded image) and a
        // Plex user thumb are genuine photos and must be kept.
        XCTAssertFalse(ProfilePhotoCandidate.isLikelyDefaultAvatar(
            url("https://www.gravatar.com/avatar/abc123?s=200&d=identicon")))
        XCTAssertFalse(ProfilePhotoCandidate.isLikelyDefaultAvatar(
            url("https://plex.tv/users/abcdef/avatar?c=1700000000")))
        XCTAssertFalse(ProfilePhotoCandidate.isLikelyDefaultAvatar(
            url("https://jelly.example.com/Users/1/Images/Primary")))
    }

    func testMakeDropsDefaultPlexHomeUserAvatars() {
        let account = Account(
            id: "plex-1",
            server: MediaServer(
                id: "srv",
                name: "Home",
                baseURL: URL(string: "https://plex.host:32400")!,
                provider: .plex
            ),
            userID: "u",
            userName: "Owner",
            deviceID: "dev"
        )
        let realUser = PlexHomeUser(
            id: "real",
            name: "Mom",
            requiresPIN: false,
            avatarURL: URL(string: "https://plex.tv/users/mom/avatar?c=1")
        )
        let defaultUser = PlexHomeUser(
            id: "default",
            name: "Kid",
            requiresPIN: false,
            avatarURL: URL(string: "https://www.gravatar.com/avatar/xyz?d=mm")
        )
        let candidates = ProfilePhotoCandidate.make(
            accounts: [account],
            plexHomeUsersByAccount: ["plex-1": [realUser, defaultUser]]
        )
        XCTAssertEqual(candidates.map(\.detailLabel), ["Mom on Home"])
    }
}
#endif
