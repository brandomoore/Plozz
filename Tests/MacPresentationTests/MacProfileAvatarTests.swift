import CoreModels
import FeatureAuthCore
import SharedRendering
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacProfileAvatarTests: XCTestCase {
    func testChooserRespectsPhotoChoiceAndNeverSubstitutesPlexOwnerForMember() throws {
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        let account = Account(server: server, userID: "owner", userName: "Owner", deviceID: "fixture")
        var profile = Profile(name: "Viewer", linkedAccountID: account.id, plexHomeUserID: "viewer",
                              plexHomeUserAccountID: account.id)
        XCTAssertEqual(MacProfilePortraits.source(for: profile, members: [account]),
                       .init(accountID: account.id, homeUserID: "viewer"))
        XCTAssertNil(MacProfilePortraits.source(for: profile, members: []))
        MacAvatarChoice.emoji("🍿", color: nil).apply(to: &profile)
        XCTAssertNil(MacProfilePortraits.source(for: profile, members: [account]))
        profile.setAvatarPhoto(nil, source: .init(accountID: account.mediaLinkSourceID, homeUserID: "other"))
        XCTAssertEqual(MacProfilePortraits.source(for: profile, members: [account]),
                       .init(accountID: account.id, homeUserID: "other"))
        profile.avatarPhotoFallbackURL = "https://plex.tv/users/other/avatar?X-Plex-Token=fixture"
        XCTAssertNil(MacProfileAvatar.publicURL(profile))
    }

    func testEmojiAndSymbolEditsSurviveRestoreAndNameOnlyEdit() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults)
        session.restore { store }
        let original = try XCTUnwrap(session.roster.first)
        try session.saveProfile(original, name: "  Movie Night  ", avatar: .emoji("🍿", color: 13))
        let emoji = try XCTUnwrap(session.roster.first)
        XCTAssertEqual(emoji.name, "Movie Night")
        try session.saveProfile(emoji, name: "Screening", symbol: emoji.avatarSymbol)
        let restored = MacSession(defaults: defaults)
        restored.restore { store }
        let current = try XCTUnwrap(restored.roster.first)
        XCTAssertEqual(current.avatarEmoji, "🍿")
        XCTAssertEqual(current.avatarEmojiColorIndex, 13)
        XCTAssertThrowsError(try restored.saveProfile(emoji, name: "Stale", avatar: .emoji("🍕", color: nil)))
        try restored.saveProfile(current, name: current.name, avatar: .symbol(current.avatarSymbol, color: 21))
        let symbol = try XCTUnwrap(ProfileStore(defaults: defaults).readProfiles().first)
        XCTAssertNil(symbol.avatarEmoji)
        XCTAssertNil(symbol.avatarEmojiColorIndex)
        XCTAssertEqual(symbol.colorIndex, 21)
        XCTAssertFalse(symbol.awaitsServerPhoto)
    }

    func testOnlyRealCredentialFreeAccountPhotosAreEligible() throws {
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        var account = Account(server: server, userID: "u", userName: "Test", deviceID: "fixture")
        XCTAssertFalse(MacAvatarPhoto.eligible(account))
        for address in ["file:///photo.png", "https://plex.tv/users/u/avatar?X-Plex-Token=fixture",
                        "https://plex.tv/assets/default-avatar.png", "https://gravatar.com/avatar/test?d=mm"] {
            account.avatarURL = try XCTUnwrap(URL(string: address))
            XCTAssertFalse(MacAvatarPhoto.eligible(account))
        }
        account.avatarURL = try XCTUnwrap(URL(string: "https://plex.tv/users/u/avatar"))
        XCTAssertTrue(MacAvatarPhoto.eligible(account))
        account.server.provider = .mediaShare
        XCTAssertFalse(MacAvatarPhoto.eligible(account))
    }

    func testPhotoSaveRechecksMembershipAndPersistsOnlyLocalReference() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults)
        session.restore { store }
        session.choosingServer = true
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u", userName: "Me", deviceID: "test", accessToken: "fixture"))
        let account = try XCTUnwrap(session.accounts.first)
        let original = try XCTUnwrap(session.roster.first)
        let source = ProfilePhotoSource(accountID: account.id)
        let cache = ProfilePhotoCache.shared
        let pixels = try XCTUnwrap(ImageRenderer(content: Color.red.frame(width: 8, height: 8)).nsImage?.tiffRepresentation)
        let snapshot = try await cache.prepare(.bytes(pixels), source: source)
        let file = try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
            .appendingPathComponent("ServerProfilePhotos").appendingPathComponent(try XCTUnwrap(snapshot.url.host))
        defer { try? FileManager.default.removeItem(at: file) }
        try cache.save(snapshot)
        XCTAssertThrowsError(try cache.read(snapshot.url, for: .init(accountID: account.id, homeUserID: "other")))
        let choice = MacAvatarChoice.photo(.init(account: account, url: snapshot.url))
        let profiles = ProfileStore(defaults: defaults)
        profiles.setActiveAccountIDs([], forProfile: original.id)
        XCTAssertThrowsError(try session.saveProfile(original, name: "Me", avatar: choice))
        profiles.setActiveAccountIDs([account.id], forProfile: original.id)
        try session.saveProfile(original, name: "Me", avatar: choice)
        let saved = try XCTUnwrap(profiles.readProfiles().first)
        XCTAssertEqual(saved.avatarPhotoSource, source)
        XCTAssertEqual(saved.avatarImageURL, snapshot.url.absoluteString)
        XCTAssertNil(saved.avatarPhotoFallbackURL)
        try session.saveProfile(saved, name: "Me", avatar: .emoji("🦊", color: nil))
        let updated = try XCTUnwrap(profiles.readProfiles().first)
        XCTAssertNil(updated.avatarPhotoSource)
        XCTAssertNil(updated.avatarImageURL)
        XCTAssertTrue(updated.avatarPhotoDeclined == true)
    }
}
