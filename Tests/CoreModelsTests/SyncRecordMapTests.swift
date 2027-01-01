import XCTest
@testable import CoreModels

final class SyncRecordMapTests: XCTestCase {

    // MARK: Record key parsing / round-trip

    func testRecordKeyRoundTrip() {
        let cases: [SyncRecordKey] = [
            SyncRecordKey(kind: .descriptor, id: "acct-123"),
            SyncRecordKey(kind: .profile, id: "com.plozz.profile.default"),
            SyncRecordKey(kind: .membership, id: "P1"),
            SyncRecordKey(kind: .setting, id: "P1", subkey: "com.plozz.appTheme"),
            SyncRecordKey(kind: .setting, id: "P1", subkey: "com.plozz.homeLayout.v2"),
            SyncRecordKey(kind: .setting, id: "P1", subkey: "layout", deviceFamily: "pad"),
            SyncRecordKey(kind: .descriptor, id: "share:nfs://192.168.1.5:2049/export#guest"),
            SyncRecordKey(kind: .descriptor, id: "share:host.local/movies#brandon"),
            SyncRecordKey(kind: .removal, id: "share:smb://nas:445/media#guest"),
        ]
        for key in cases {
            let parsed = SyncRecordKey.parse(key.recordName)
            XCTAssertEqual(parsed, key, "round-trip failed for \(key.recordName)")
        }
    }

    func testRecordKeyRejectsMalformed() {
        XCTAssertNil(SyncRecordKey.parse("bogus"))
        XCTAssertNil(SyncRecordKey.parse("unknownkind:1"))
        XCTAssertNil(SyncRecordKey.parse("setting:onlyid"))     // missing subkey
        XCTAssertNil(SyncRecordKey.parse("descriptor:"))        // empty id
        XCTAssertNil(SyncRecordKey.parse(":acct"))              // empty kind
    }

    func testRecordKeyColonBearingIDIsWholeRemainder() {
        let parsed = SyncRecordKey.parse("descriptor:share:nfs://host:2049/x#u")
        XCTAssertEqual(parsed?.kind, .descriptor)
        XCTAssertEqual(parsed?.id, "share:nfs://host:2049/x#u")
    }

    // MARK: ProfileSyncDTO — cosmetic-only, canonical, round-trips exactly

    func testProfileImportIdentitySurvivesSyncWithoutGrantingPlexAccess() throws {
        let origin = PlexHomeImportIdentity(ownerUserID: "owner", homeUserID: "child")
        let profile = Profile(
            name: "Customized", plexHomeUserBindings: [
                "local-account": .init(homeUserID: "child", name: "Child", requiresPIN: true)
            ],
            plexHomeImportIdentity: origin
        )
        let bytes = try XCTUnwrap(CanonicalJSON.encode(ProfileSyncDTO(profile: profile)))
        let decoded = try XCTUnwrap(CanonicalJSON.decode(ProfileSyncDTO.self, from: bytes))
        let restored = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(decoded.makeProfile()))
        XCTAssertEqual(restored.plexHomeImportIdentity, origin)
        XCTAssertNil(restored.plexHomeUserBindings)
        XCTAssertNil(restored.plexHomeUserID)
        XCTAssertNil(restored.linkedAccountID)
        XCTAssertEqual(CanonicalJSON.encode(ProfileSyncDTO(profile: restored)), bytes)
        XCTAssertEqual(CanonicalJSON.encode(ProfileSyncDTO(profile: decoded.merged(into: profile))), bytes)
        XCTAssertNil(restored.settingHomeUserBinding(
            .init(homeUserID: "different", name: "Other", requiresPIN: false),
            forPlexAccount: "local-account"
        ).plexHomeImportIdentity)
    }

    func testSourcedPhotoSyncsPublicFallbackInsteadOfDeviceCache() {
        let source = ProfilePhotoSource(accountID: "acct", homeUserID: "kid")
        var local = Profile(id: "P1", name: "Kid")
        local.setAvatarPhoto("plozz-profile-photo://owner/rev", source: source,
                             publicURL: "https://plex.tv/users/kid/avatar?X-Plex-Token=secret")
        let dto = ProfileSyncDTO(profile: local)
        XCTAssertEqual(dto.avatarImageURL, "https://plex.tv/users/kid/avatar")
        XCTAssertEqual(ProfileSyncDTO(profile: dto.merged(into: local)), dto)
        XCTAssertEqual(dto.merged(into: local).avatarImageURL, local.avatarImageURL)

        let peer = dto.makeProfile()
        XCTAssertEqual(peer.avatarImageURL, "https://plex.tv/users/kid/avatar")
        XCTAssertEqual(ProfileSyncDTO(profile: peer), dto)

        // Older peers echo the avatar photo without its source.
        var echo = dto
        echo.avatarPhotoSource = nil
        let adopted = echo.merged(into: local)
        XCTAssertEqual(adopted.avatarImageURL, "https://plex.tv/users/kid/avatar")
        XCTAssertNil(adopted.avatarPhotoSource)
        XCTAssertEqual(ProfileSyncDTO(profile: adopted), echo)
    }

    func testPhotoSourceSyncsDeviceIndependentAccountIdentity() {
        let server = MediaServer(id: "machine", name: "Home", baseURL: URL(string: "http://x")!, provider: .plex)
        let account = Account(id: "legacy-random", server: server, userID: "7", userName: "Owner", deviceID: "d")
        let map = ProfilePhotoSourceSyncMap(accounts: [account])
        var profile = Profile(id: "P1", name: "Kid")
        profile.setAvatarPhoto("https://plex.tv/a", source: .init(accountID: account.id, homeUserID: "kid"))
        let dto = ProfileSyncDTO(profile: profile, photoSources: map)
        XCTAssertEqual(dto.avatarPhotoSource, .init(accountID: "plex|machine|7", homeUserID: "kid"))
        XCTAssertEqual(dto.makeProfile(photoSources: map).avatarPhotoSource, profile.avatarPhotoSource)
        XCTAssertEqual(ProfileSyncDTO(profile: dto.merged(into: profile, photoSources: map), photoSources: map), dto)
        let unknown = ProfilePhotoSource(accountID: "elsewhere")
        XCTAssertEqual(map.local(unknown), unknown)
        XCTAssertEqual(map.synced(unknown), unknown)
    }

    func testProfileDTOExcludesDeviceLocalFields() {
        var p = Profile(name: "Kid", avatarSymbol: "star.fill", colorIndex: 3,
                        avatarEmoji: "🦊", avatarEmojiColorIndex: 7)
        p.linkedAccountID = "acct-9"
        p.plexHomeUserID = "home-1"
        p.plexHomeUserAccountID = "plex-acct"
        p.seerrUserID = 42
        p.seerrServerIdentity = SeerServerIdentity(baseURL: URL(string: "https://requests.example.com")!)
        let dto = ProfileSyncDTO(profile: p)
        let data = CanonicalJSON.encode(dto)!
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(json.contains("linkedAccountID"))
        XCTAssertFalse(json.contains("plexHomeUser"))
        XCTAssertFalse(json.contains("seerr"))
        XCTAssertTrue(json.contains("Kid"))
    }

    func testProfileDTOCanonicalCaptureAfterApplyIsIdentity() {
        var local = Profile(id: "P1", name: "Old", avatarSymbol: "person.fill", colorIndex: 0)
        local.plexHomeUserID = "home-xyz"       // device-local, must be preserved + ignored
        local.seerrUserID = 5
        local.seerrServerIdentity = SeerServerIdentity(baseURL: URL(string: "https://requests.example.com")!)

        let incoming = ProfileSyncDTO(profile: Profile(
            id: "P1", name: "New Name", avatarSymbol: "star.fill", colorIndex: 4,
            createdAt: Date(timeIntervalSince1970: 1_000_000),
            avatarImageURL: "http://x/y.jpg", avatarEmoji: "🎉", avatarEmojiColorIndex: 2))
        let incomingBytes = CanonicalJSON.encode(incoming)!

        let applied = incoming.merged(into: local)
        XCTAssertEqual(applied.plexHomeUserID, "home-xyz", "device-local field lost on apply")
        XCTAssertEqual(applied.seerrUserID, 5)
        XCTAssertEqual(applied.seerrServerIdentity, local.seerrServerIdentity)

        let recaptured = CanonicalJSON.encode(ProfileSyncDTO(profile: applied))!
        XCTAssertEqual(recaptured, incomingBytes, "capture(apply(x)) != x — would clobber peers")
    }

    func testProfileDTOCanonicalIsStableAcrossReencodes() {
        let p = Profile(id: "P1", name: "Stable", avatarSymbol: "person.fill", colorIndex: 1,
                        createdAt: Date(timeIntervalSince1970: 12345), avatarEmoji: "😀")
        let a = CanonicalJSON.encode(ProfileSyncDTO(profile: p))!
        let b = CanonicalJSON.encode(ProfileSyncDTO(profile: p))!
        XCTAssertEqual(a, b, "canonical encoding is not deterministic")
        let decoded = CanonicalJSON.decode(ProfileSyncDTO.self, from: a)
        XCTAssertEqual(decoded, ProfileSyncDTO(profile: p))
    }

    // MARK: C1 — no credential in a synced avatar URL; local token preserved

    func testProfileDTOStripsTokenFromAvatarURL() {
        let p = Profile(id: "P1", name: "Kid", avatarSymbol: "star.fill", colorIndex: 1,
                        avatarImageURL: "https://media.example.com/Users/u/Images/Primary?api_key=SECRETTOKEN")
        let dto = ProfileSyncDTO(profile: p)
        let json = String(decoding: CanonicalJSON.encode(dto)!, as: UTF8.self)
        XCTAssertFalse(json.contains("SECRETTOKEN"), "avatar token leaked into synced DTO")
        XCTAssertFalse(json.lowercased().contains("api_key"))
    }

    func testMergePreservesLocalTokenWhileCaptureStaysStripped() {
        let tokenized = "https://media.example.com/Users/u/Images/Primary?api_key=SECRETTOKEN"
        let stripped = SyncURLSanitizer.sanitize(string: tokenized)
        var local = Profile(id: "P1", name: "Kid", avatarSymbol: "star.fill", colorIndex: 1,
                            avatarImageURL: tokenized)
        local.plexHomeUserID = "home-1"

        var remote = local
        remote.avatarImageURL = stripped
        remote.plexHomeUserID = nil
        let dto = ProfileSyncDTO(profile: remote)

        let applied = dto.merged(into: local)
        XCTAssertEqual(applied.avatarImageURL, tokenized, "local token must be preserved for rendering")
        XCTAssertEqual(applied.plexHomeUserID, "home-1", "device-local field lost")

        let recaptured = CanonicalJSON.encode(ProfileSyncDTO(profile: applied))!
        XCTAssertEqual(recaptured, CanonicalJSON.encode(dto)!, "capture(apply) != x with tokenized local avatar")
    }

    func testDescriptorStripsTokenAndPreservesSemantics() {
        let tokenized = SyncedAccountDescriptor(
            id: "A1", provider: .jellyfin, serverID: "s1", serverName: "Home",
            userID: "u1", userName: "User",
            avatarURL: URL(string: "http://192.168.1.2:8096/Users/u1/Images/Primary?api_key=SECRETTOKEN"),
            candidateBaseURLs: [URL(string: "http://192.168.1.2:8096?X-Plex-Token=T0K3N")!])
        let clean = tokenized.sanitizingURLs()
        let json = String(decoding: CanonicalJSON.encode(clean)!, as: UTF8.self)
        XCTAssertFalse(json.contains("SECRETTOKEN"), "descriptor avatar token leaked")
        XCTAssertFalse(json.contains("T0K3N"), "descriptor candidate-URL token leaked")
        XCTAssertEqual(clean.serverName, "Home")
        XCTAssertEqual(clean.userID, "u1")
    }

    // MARK: C5 capture fallback (out-of-order vs deletion)

    func testCaptureKeepsOtherFamiliesUntilTheirProfileIsDeleted() {
        let saved = Data([1])
        let fallback = ["profile:P1": saved, "setting:family.tv:P1:layout": saved,
                        "setting:family.pad:P1:layout": saved, "setting:family.pad:P2:layout": saved]
        let live = SyncCaptureFallback.merge(live: ["profile:P1": saved], fallback: fallback,
                                             localProfileIDs: ["P1"], deviceFamily: "tv")
        XCTAssertNil(live["setting:family.tv:P1:layout"])
        XCTAssertEqual(live["setting:family.pad:P1:layout"], saved)
        let deleted = SyncCaptureFallback.merge(live: [:], fallback: fallback, localProfileIDs: [], deviceFamily: "tv")
        XCTAssertEqual(deleted, ["setting:family.pad:P2:layout": saved])
    }

    func testFallbackBackfillsNotYetHydratedChildren() {
        let live: [SyncRecordID: Data] = ["profile:P1": Data("p1".utf8)]
        let fallback: [SyncRecordID: Data] = [
            "profile:P1": Data("p1".utf8),
            "setting:P2:theme": Data("dark".utf8),
            "membership:P2": Data("[]".utf8),
        ]
        let merged = SyncCaptureFallback.merge(live: live, fallback: fallback, localProfileIDs: ["P1"])
        XCTAssertEqual(merged["setting:P2:theme"], Data("dark".utf8), "not-yet-hydrated child must be preserved")
        XCTAssertEqual(merged["membership:P2"], Data("[]".utf8))
    }

    func testFallbackDoesNotResurrectDeletedProfileChildren() {
        let live: [SyncRecordID: Data] = ["profile:P1": Data("p1".utf8)]
        let fallback: [SyncRecordID: Data] = [
            "profile:P1": Data("p1".utf8),
            "profile:P2": Data("p2".utf8),          // still synced ⇒ deletion in progress
            "setting:P2:theme": Data("dark".utf8),
            "membership:P2": Data("[]".utf8),
        ]
        let merged = SyncCaptureFallback.merge(live: live, fallback: fallback, localProfileIDs: ["P1"])
        XCTAssertNil(merged["setting:P2:theme"], "deleted profile's setting must not be resurrected")
        XCTAssertNil(merged["membership:P2"], "deleted profile's membership must not be resurrected")
        XCTAssertNil(merged["profile:P2"], "deleted profile itself is not back-filled")
    }

    func testFallbackNeverBackfillsDescriptors() {
        let live: [SyncRecordID: Data] = [:]
        let fallback: [SyncRecordID: Data] = ["descriptor:A1": Data("srv".utf8)]
        let merged = SyncCaptureFallback.merge(live: live, fallback: fallback, localProfileIDs: [])
        XCTAssertNil(merged["descriptor:A1"], "descriptors are authoritative; absence = deletion")
    }

    func testMergeSanitizesTokenizedIncomingURL() {
        let tokenized = "https://media.example.com/Users/u/Images/Primary?api_key=SECRETTOKEN"
        var remote = Profile(id: "P1", name: "Kid", avatarSymbol: "star.fill", colorIndex: 1)
        remote.avatarImageURL = tokenized
        var dto = ProfileSyncDTO(profile: remote)
        dto.avatarImageURL = tokenized

        let fresh = dto.makeProfile()
        XCTAssertFalse(fresh.avatarImageURL?.contains("SECRETTOKEN") ?? false, "makeProfile stored a token")
        let mergedInto = dto.merged(into: Profile(id: "P1", name: "x", avatarSymbol: "y", colorIndex: 0))
        XCTAssertFalse(mergedInto.avatarImageURL?.contains("SECRETTOKEN") ?? false, "merged stored a token")
    }

    func testStableDescriptorBytesSanitizesLegacyFallback() {
        let legacy = SyncedAccountDescriptor(
            id: "A1", provider: .jellyfin, serverID: "s1", serverName: "Home",
            userID: "u1", userName: "User",
            candidateBaseURLs: [URL(string: "http://h:8096?X-Plex-Token=T0K3N")!])
        let fallback = CanonicalJSON.encode(legacy)!
        let live = legacy.sanitizingURLs()
        let bytes = AppStateStableDescriptorShim.stableDescriptorBytes(live, fallback: fallback)!
        let json = String(decoding: bytes, as: UTF8.self)
        XCTAssertFalse(json.contains("T0K3N"), "legacy token re-published from fallback")
    }
}

enum AppStateStableDescriptorShim {
    static func stableDescriptorBytes(_ d: SyncedAccountDescriptor, fallback: Data?) -> Data? {
        if let fallback,
           let prev = CanonicalJSON.decode(SyncedAccountDescriptor.self, from: fallback) {
            let cleanPrev = prev.sanitizingURLs()
            if cleanPrev.semanticallyEqualForSync(to: d) {
                return CanonicalJSON.encode(cleanPrev)
            }
        }
        return CanonicalJSON.encode(d)
    }
}
