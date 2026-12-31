@testable import CoreModels
import CoreImage
import Security
import FeatureAuthCore
import FeatureLiveTVCore
import MediaTransportCore
import MediaDownloads
import ProviderIPTV
@testable import ProviderPlex
import SharedRendering
import XCTest
import SwiftUI
@testable import AppShellMac

@MainActor
final class MacLibraryTests: XCTestCase {
    func testMacAppNameAndKeychainIsolationFromLegacyItems() throws {
        XCTAssertEqual(Bundle.main.bundleURL.lastPathComponent, "Plozz.app")
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String, "Plozz")
        let service = "com.plozz.fixture.\(UUID().uuidString)"
        let key = UUID().uuidString
        let legacy: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        var item = legacy
        item[kSecValueData as String] = Data("legacy-fixture".utf8)
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { return XCTFail("Fixture setup failed") }
        defer { XCTAssertEqual(SecItemDelete(legacy as CFDictionary), errSecSuccess) }
        let store = KeychainStore(service: service)
        defer { XCTAssertNoThrow(try store.removeAll()) }
        XCTAssertNil(try store.readString(for: key))
        XCTAssertTrue(try store.insertStringIfAbsent("new-fixture", for: key))
        try store.setString("updated-fixture", for: key)
        XCTAssertEqual(try KeychainStore(service: service).readString(for: key), "updated-fixture")
        try store.removeAll()
        XCTAssertNil(try store.readString(for: key))
        var read = legacy
        read[kSecReturnData as String] = true
        var result: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(read as CFDictionary, &result), errSecSuccess)
        XCTAssertEqual(result as? Data, Data("legacy-fixture".utf8))
    }

    func testFreshMacKeychainDoesNotProbeAnotherBuildOrSwitchAfterSetup() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let apple = "com.thatcube.Plozz"
        let service = "com.plozz.app.tokens"
        func query(_ bundle: String) throws -> String {
            var query: [String: Any] = [:]
            MacKeychainScope(bundle: bundle, defaults: defaults).apply(to: &query, service: service)
            return try XCTUnwrap(query[kSecAttrService as String] as? String)
        }
        let first = try query(apple)
        XCTAssertNotEqual(first, service)
        ProfileStore(defaults: defaults).saveProfiles([Profile(name: "Viewer")])
        XCTAssertEqual(try query(apple), first)
        XCTAssertNotEqual(try query(apple + ".Mac"), first)
        XCTAssertNotEqual(try query(apple + ".Direct"), first)
        defaults.removePersistentDomain(forName: suite)
        ProfileStore(defaults: defaults).saveProfiles([Profile(name: "Existing")])
        let upgraded = try query(apple)
        XCTAssertNotEqual(upgraded, service)
        XCTAssertNotEqual(upgraded, first)
    }

    func testAccountWithoutLocalProfilesNeverOpensOrBlamesAProvider() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .jellyfin)
        _ = try store.registerAuthenticatedSession(.init(server: server, userID: "u", userName: "Viewer",
                                                         deviceID: "test", accessToken: "fixture"))
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { store }
        XCTAssertNil(session.store)
        XCTAssertNil(session.viewer)
        XCTAssertNil(session.library)
        XCTAssertEqual(session.failure, "Couldn’t open your accounts.")
        XCTAssertEqual(store.loadAccounts().count, 1)
        XCTAssertFalse(try session.profiles.hasPersistedProfiles())
    }

    func testSharedPlexServerSendsTheLinkedAccountTokenToPlex() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        var login = UserSession(server: server, userID: "u1", userName: "Viewer", deviceID: "test", accessToken: "friend-server")
        login.plexAccountToken = "friend-cloud"
        let account = try store.registerAuthenticatedSession(login).account
        let library = try MacLibrary(account: account, store: store, http: StubHTTPClient(), profileID: "guest",
                                     viewer: MacViewer(profileID: "guest", defaults: defaults))
        defer { library.deactivate() }
        let provider = try XCTUnwrap(library.provider as? PlexProvider)
        XCTAssertTrue(provider.session.accessToken == "friend-server")
        let cloud = try await provider.client.resolvingAccountToken()
        XCTAssertTrue(cloud.discoverImageURL(path: "/library/metadata/1/thumb")?.query == "X-Plex-Token=friend-cloud")
        XCTAssertTrue(library.plexAccountToken == "friend-cloud")
    }

    func testFeaturedTitlesRespectProfileSourcesWatchHistoryAndLibraryScope() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "guest", defaults: defaults)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        let login = UserSession(server: server, userID: "u1", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(login).account
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Users/u1/Items", json: """
        {"Items":[{"Id":"pick","Name":"Random pick","Type":"Movie","BackdropImageTags":["wide"]}],"TotalRecordCount":1}
        """)
        let library = try MacLibrary(account: account, store: store, http: http, profileID: "guest", viewer: viewer)
        defer { library.deactivate() }
        library.libraries = [.init(id: "1", title: "Films", kind: .movie), .init(id: "2", title: "Series", kind: .series)]
        viewer.hero.settings.randomLibraryKeys = ["\(account.id):1"]
        let key = try XCTUnwrap(library.heroRandomKey)
        XCTAssertEqual(key.libraries.map(\.libraryID), ["1"])
        let picks = await library.randomTitles(for: key)
        XCTAssertEqual(picks.first?.sourceAccountID, account.id)
        XCTAssertEqual(picks.first?.id, "pick")
        let secondDraw = await library.randomTitles(for: key)
        XCTAssertEqual(secondDraw, picks)
        XCTAssertEqual(http.sentPaths.count, 1)
        viewer.home.setEnabled(false, for: "\(account.id):1")
        XCTAssertNil(library.heroRandomKey)
        let retired = await library.randomTitles(for: key)
        XCTAssertTrue(retired.isEmpty)
        func movie(_ id: String) -> MediaItem {
            MediaItem(id: id, title: id, kind: .movie, backdropURL: server.baseURL).taggingSource(account.id)
        }
        var watched = movie("Completed")
        watched.hasBeenPlayed = true
        var poster = movie("Poster")
        poster.backdropURL = nil
        poster.posterURL = server.baseURL
        library.continuing = [movie("Resume")]
        library.recent = [watched, poster, movie("New"), movie("Second")]
        viewer.hero.settings.sources = [.recentlyAdded, .watchlist]
        viewer.hero.settings.maxItems = 2
        viewer.hero.settings.autoAdvanceSeconds = 24
        viewer.home.setGlobalRowEnabled(false, for: .watchlist)
        let saved = [movie("New"), movie("Saved")]
        XCTAssertEqual(library.featuredTitles(saved: saved, random: []).map(\.id), ["New", "Second"])
        XCTAssertEqual(library.featuredTitles(saved: [movie("Saved")], random: []).map(\.id), ["New", "Saved"])
        let selected = movie("Second").stablePresentationID
        XCTAssertEqual(library.featuredTitles(saved: [movie("Saved")], random: [], retaining: selected).map(\.id),
                       ["New", "Second"])
        library.recent[3].hasBeenPlayed = true
        XCTAssertEqual(library.featuredTitles(saved: [movie("Saved")], random: [], retaining: selected).map(\.id),
                       ["New", "Saved"])
        viewer.hero.settings.hideWatched = false
        XCTAssertEqual(library.featuredTitles(saved: [], random: []).map(\.id), ["Completed", "New"])
        XCTAssertEqual(MacViewer(profileID: "guest", defaults: defaults).hero.settings, viewer.hero.settings)
        XCTAssertEqual(MacViewer(profileID: ProfileStore.defaultProfileID, defaults: defaults).hero.settings, .default)
        viewer.hero.settings.isEnabled = false
        XCTAssertTrue(library.featuredTitles(saved: saved, random: picks).isEmpty)
    }

    func testPlexServerSelectionRestoresAllChosenServersAndRejectsStaleMembership() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults)
        session.restore { store }
        session.choosingServer = true
        let users = try ["cinema", "family"].map { id in
            let address = try XCTUnwrap(URL(string: "https://\(id).invalid"))
            let server = MediaServer(id: id, name: id, baseURL: address, provider: .plex)
            return UserSession(server: server, userID: "u", userName: "Test", deviceID: "test", accessToken: "fixture")
        }
        XCTAssertThrowsError(try session.connectServers([users[0], users[0]]))
        XCTAssertTrue(store.loadAccounts().isEmpty)
        try session.connectServers(users)
        XCTAssertFalse(session.choosingServer)
        XCTAssertEqual(session.viewer?.step, .libraries)
        let restored = MacSession(defaults: defaults)
        restored.restore { store }
        XCTAssertEqual(restored.accounts.map(\.server.id), ["cinema", "family"])
        XCTAssertEqual(restored.library?.additional.count, 1)
        restored.choosingServer = true
        ProfileStore(defaults: defaults).setActiveAccountIDs([], forProfile: restored.profileID)
        XCTAssertThrowsError(try restored.connectServers(users))
        XCTAssertTrue(restored.choosingServer)
    }

    func testWelcomeReplacesLegacyDefaultEditorWithoutSkippingAddedProfileSetup() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let checkpoints = ProfileSetupCheckpointStore(defaults: defaults)
        checkpoints.recordReached(.details, for: ProfileStore.defaultProfileID)
        let first = MacSession(defaults: defaults)
        first.restore { store }
        XCTAssertEqual(first.viewer?.step, .source)
        XCTAssertEqual(checkpoints.firstUnfinished(for: first.profileID), .source)
        let restored = MacSession(defaults: defaults)
        restored.restore { store }
        XCTAssertEqual(restored.roster.count, 1)
        XCTAssertEqual(restored.viewer?.step, .source)
        restored.choosingServer = true
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        try restored.connect(UserSession(server: server, userID: "u", userName: "Test", deviceID: "test", accessToken: "fixture"))
        let owner = try XCTUnwrap(restored.viewer)
        XCTAssertEqual(owner.step, .libraries)
        try restored.moveSetup(owner, to: .source)
        XCTAssertThrowsError(try restored.moveSetup(owner, to: .details))
        restored.addProfile(named: "Second")
        let added = try XCTUnwrap(restored.viewer)
        XCTAssertEqual(added.step, .details)
        try restored.moveSetup(added, to: .source)
        try restored.moveSetup(added, to: .details)
        XCTAssertEqual(added.step, .details)
    }

    func testOnboardingUsesSingleSelectedLogo() throws {
        for scheme in [ColorScheme.dark, .light] {
            let variant = scheme == .light ? "Cobalt" : "Pastel"
            for (brand, asset) in [(PlozzLogoChoice.standard, "BrandWordmark\(variant)"),
                                   (.mascot, "BrandTvNeutral\(variant)"), (.classic, "PlozzLogo")] {
                XCTAssertNotNil(NSImage(named: asset))
                let artwork = Image(asset).renderingMode(.original).resizable()
                let expected = (brand == .classic ? artwork.interpolation(.none) : artwork).scaledToFit()
                let actual = MacLogo(brand: brand).environment(\.themePalette, scheme == .light ? .light : .dark)
                let image = try XCTUnwrap(ImageRenderer(content: actual.frame(width: 184, height: 88)).nsImage?.tiffRepresentation)
                XCTAssertEqual(image, ImageRenderer(content: expected.frame(width: 184, height: 88)).nsImage?.tiffRepresentation)
            }
        }
    }

    func testStandaloneSetupResumesFurthestStepAndKeepsProfileWhenConnectingLater() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults)
        session.restore { store }
        let owner = try XCTUnwrap(session.viewer)
        XCTAssertEqual(owner.step, .source)
        XCTAssertThrowsError(try session.moveSetup(owner, to: .details))
        try session.saveProfile(XCTUnwrap(session.roster.first), name: "Cinema", symbol: "film")
        XCTAssertThrowsError(try session.moveSetup(owner, to: .libraries))
        try session.moveSetup(owner, to: .theme)
        owner.appearance.theme = .light
        owner.playback.settings.controlsAutoHide = .never
        try session.moveSetup(owner, to: .source)
        let restored = MacSession(defaults: defaults)
        restored.restore { store }
        let resumed = try XCTUnwrap(restored.viewer)
        XCTAssertEqual(resumed.step, .theme)
        XCTAssertEqual(resumed.appearance.theme, .light)
        XCTAssertNil(restored.library)
        XCTAssertThrowsError(try restored.moveSetup(owner, to: nil))
        try restored.moveSetup(resumed, to: .lockOffer)
        try restored.moveSetup(resumed, to: nil)
        XCTAssertFalse(restored.needsSetup)
        restored.choosingServer = true
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        try restored.connect(UserSession(server: server, userID: "u", userName: "Me", deviceID: "test", accessToken: "fixture"))
        XCTAssertEqual(restored.roster.map(\.name), ["Cinema"])
        XCTAssertNotNil(restored.library)
        XCTAssertEqual(restored.appearance?.theme, .light)
        XCTAssertEqual(restored.library?.playback.settings.controlsAutoHide, .never)
        XCTAssertFalse(restored.needsSetup)
    }

    func testFirstRunEditsSurviveRestoreAndRejectStaleProfile() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults)
        session.restore { store }
        session.choosingServer = true
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u", userName: "Me", deviceID: "test", accessToken: "fixture"))
        XCTAssertTrue(session.needsSetup)
        let original = try XCTUnwrap(session.roster.first)
        let owner = try XCTUnwrap(session.viewer)
        XCTAssertEqual(owner.step, .libraries)
        try session.saveProfile(original, name: "  Movie Night  ", symbol: "film")
        XCTAssertThrowsError(try session.saveProfile(original, name: "Stale", symbol: "tv"))
        try session.moveSetup(owner, to: .theme)
        try session.moveSetup(owner, to: .libraries)
        session.select(profile: session.profileID)
        let resumed = try XCTUnwrap(session.viewer)
        XCTAssertEqual(resumed.step, .theme)
        XCTAssertThrowsError(try session.moveSetup(owner, to: nil))
        try session.moveSetup(resumed, to: .lockOffer)
        try session.moveSetup(resumed, to: nil)
        let restored = MacSession(defaults: defaults)
        restored.restore { store }
        XCTAssertFalse(restored.needsSetup)
        XCTAssertEqual(restored.roster.first?.name, "Movie Night")
        XCTAssertEqual(restored.roster.first?.avatarSymbol, "film")
        XCTAssertThrowsError(try restored.moveSetup(owner, to: nil))
    }

    func testStandalonePINMustUnlockBeforeResumingSetup() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults)
        session.restore { store }
        let owner = try XCTUnwrap(session.viewer)
        try session.moveSetup(owner, to: .source)
        try session.moveSetup(owner, to: .theme)
        try session.moveSetup(owner, to: .lockOffer)
        try await session.setProfilePIN("1234")
        session.lockCurrentProfile()
        XCTAssertNil(session.viewer)
        XCTAssertThrowsError(try session.moveSetup(owner, to: nil))
        let restored = MacSession(defaults: defaults)
        restored.restore { store }
        XCTAssertTrue(restored.needsUnlock)
        XCTAssertNil(restored.viewer)
        try await restored.unlock(XCTUnwrap(restored.unlockRequest), pin: "1234")
        let resumed = try XCTUnwrap(restored.viewer)
        XCTAssertEqual(resumed.step, .lockOffer)
        try restored.moveSetup(resumed, to: nil)
        XCTAssertFalse(restored.needsSetup)
    }

    func testLockedProfileRequiresCurrentPINAfterRestoreAndCancellation() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfileStore(defaults: defaults)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let original = MacSession(defaults: defaults)
        original.restore { store }
        original.choosingServer = true
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        try original.connect(UserSession(server: server, userID: "u", userName: "Me", deviceID: "test", accessToken: "fixture"))
        try await original.setProfilePIN("1234")
        let retired = try XCTUnwrap(original.library)
        original.lockCurrentProfile()
        XCTAssertFalse(retired.active)
        let session = MacSession(defaults: defaults)
        session.restore { store }
        XCTAssertTrue(session.needsUnlock)
        XCTAssertNil(session.library)
        let (window, host) = profileChooserWindow(session)
        defer { window.close() }
        _ = try await renderedPoint("4-digit PIN", in: host, capture: "Startup-PIN")
        XCTAssertNil(window.attachedSheet)
        XCTAssertNil(session.viewer)
        let request = try XCTUnwrap(session.unlockRequest)
        do { try await session.unlock(request, pin: "1235"); XCTFail("Incorrect PIN opened the profile") }
        catch AppError.accessRestricted {}
        try click(window, at: CGPoint(x: host.bounds.width - 32, y: host.bounds.height - 32))
        _ = try await renderedPoint("Profiles", in: host)
        XCTAssertNil(session.unlockRequest)
        do { try await session.unlock(request, pin: "1234"); XCTFail("A cancelled request was accepted") }
        catch AppError.accessRestricted {}
        XCTAssertNil(session.library)
        session.select(profile: original.profileID)
        let current = try XCTUnwrap(session.unlockRequest)
        try await session.unlock(current, pin: "1234")
        XCTAssertEqual(session.library?.account.id, retired.account.id)
        do { try await session.setProfilePIN(nil, currentPIN: "0000"); XCTFail("Wrong PIN removed lock") }
        catch AppError.accessRestricted {}
        try await session.setProfilePIN("4567", currentPIN: "1234")
        do { try await session.setProfilePIN(nil, currentPIN: "1234"); XCTFail("Old PIN removed lock") }
        catch AppError.accessRestricted {}
        try await session.setProfilePIN(nil, currentPIN: "4567")
        XCTAssertNil(try profiles.readProfiles().first?.lock)
        try await session.setProfilePIN("1234")
        session.lockCurrentProfile()
        session.select(profile: original.profileID)
        let stale = try XCTUnwrap(session.unlockRequest)
        var roster = try profiles.readProfiles()
        roster[0].replaceLock(with: ProfileLock.make(pin: "6789"))
        profiles.saveProfiles(roster)
        do { try await session.unlock(stale, pin: "1234"); XCTFail("A replaced PIN was accepted") }
        catch AppError.accessRestricted {}
        XCTAssertNil(session.library)
    }

    func testNextEpisodeUsesProviderSeasonAndDoesNotWrap() async throws {
        let http = StubHTTPClient()
        let first = #"{"Id":"a","Name":"First","Type":"Episode","SeriesId":"show","SeasonId":"s1","ParentIndexNumber":1,"IndexNumber":1}"#
        let second = #"{"Id":"b","Name":"Second","Type":"Episode","SeriesId":"show","SeasonId":"s1","ParentIndexNumber":1,"IndexNumber":2}"#
        let third = #"{"Id":"c","Name":"Third","Type":"Episode","SeriesId":"show","SeasonId":"s2","ParentIndexNumber":2,"IndexNumber":1}"#
        http.stub(pathSuffix: "/Shows/show/Episodes", requiring: [.init(name: "SeasonId", value: "s1")],
                  json: #"{"Items":[\#(first),\#(second)]}"#)
        http.stub(pathSuffix: "/Shows/show/Episodes", requiring: [.init(name: "SeasonId", value: "s2")],
                  json: #"{"Items":[\#(third)]}"#)
        http.stub(pathSuffix: "/Users/u/Items", json: #"{"Items":[{"Id":"s2","Name":"Two","Type":"Season","IndexNumber":2}]}"#)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        let login = UserSession(server: server, userID: "u", userName: "Me", deviceID: "test", accessToken: "fixture")
        let library = try MacLibrary(account: store.registerAuthenticatedSession(login).account, store: store, http: http)
        let episodes = try await library.provider.episodes(inSeason: "s1", ofSeries: "show")
        let next = try await library.followingEpisode(after: XCTUnwrap(episodes.first))
        XCTAssertEqual(next?.id, "b")
        let following = try await library.followingEpisode(after: XCTUnwrap(next))
        XCTAssertEqual(following?.id, "c")
        let end = try await library.followingEpisode(after: XCTUnwrap(following))
        XCTAssertNil(end)
    }

    func testSwitchRestoreAndRemoveAccountAcrossProfiles() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfileStore(defaults: defaults)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults)
        session.restore { store }
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        for user in ["one", "two"] {
            session.choosingServer = true
            try session.connect(UserSession(server: server, userID: user, userName: user, deviceID: "test", accessToken: "fixture"))
        }
        let original = session.profileID
        let first = try XCTUnwrap(session.accounts.first { $0.userName == "one" })
        XCTAssertEqual(session.accounts.count, 2)
        let household = try XCTUnwrap(session.library)
        XCTAssertTrue(household.playback === household.additional.first?.playback)
        XCTAssertTrue(household.subtitles === household.additional.first?.subtitles)
        let combined = try await household.combined { provider, _ in
            [MediaItem(id: "same", title: "Fixture", kind: .movie)]
        }
        XCTAssertTrue(combined.failures.isEmpty)
        XCTAssertEqual(household.source(first.id)?.account.userName, "one")
        weak var secondary = household.additional.first
        XCTAssertNotNil(secondary)
        session.addProfile(named: "Second")
        XCTAssertNil(secondary, "Retaining the retired root must not retain its secondary libraries")
        XCTAssertNil(household.source(first.id))
        XCTAssertNil(session.library?.source(first.id))
        session.play(MediaItem(id: "same", title: "Fixture", kind: .movie).taggingSource(first.id))
        XCTAssertFalse(session.busy)
        XCTAssertNil(session.player)
        XCTAssertNotNil(session.failure)
        session.failure = nil
        let other = session.profileID
        XCTAssertNotEqual(original, other)
        XCTAssertEqual(session.accounts.map(\.userName), ["two"])
        session.select(profile: other, account: first.id)
        XCTAssertNotNil(session.failure)
        XCTAssertEqual(session.library?.account.userName, "two")
        session.select(profile: original, account: first.id)
        let restored = MacSession(defaults: defaults)
        restored.restore { store }
        XCTAssertEqual(restored.library?.account.id, first.id)
        restored.select(profile: other)
        restored.disconnect()
        XCTAssertNil(restored.library)
        XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: other), [])
        restored.select(profile: original)
        XCTAssertEqual(restored.accounts.map(\.id), [first.id])
        restored.select(profile: other)
        XCTAssertNil(restored.library)
    }

    func testMixedHouseholdRestoresOnlyExplicitAuthorizedAccounts() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfileStore(defaults: defaults)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        let accounts = try ["adult", "other"].map { user in
            try store.registerAuthenticatedSession(.init(server: server, userID: user, userName: user,
                                                         deviceID: "test", accessToken: "fixture")).account
        }
        let adult = Profile(name: "Adult")
        let other = Profile(name: "Other")
        let home = Profile(name: "Plex", plexHomeUserID: "managed", plexHomeUserAccountID: "plex")
        var pending = Profile(name: "Pending")
        pending.accountsAwaitingIdentity = ["plex"]
        let inherited = Profile(name: "Missing membership")
        profiles.saveProfiles([adult, other, home, pending, inherited])
        profiles.setActiveAccountIDs([accounts[0].id], forProfile: adult.id)
        profiles.setActiveAccountIDs([accounts[1].id], forProfile: other.id)
        profiles.setActiveProfileID(home.id)
        let session = MacSession(defaults: defaults)
        session.restore { store }
        XCTAssertNil(session.failure)
        XCTAssertNil(session.viewer)
        XCTAssertNil(session.library)
        XCTAssertFalse(session.canOpenFile)
        XCTAssertEqual(profiles.activeProfileID(), home.id)
        session.select(profile: adult.id)
        let library = try XCTUnwrap(session.library)
        XCTAssertEqual(session.accounts.map(\.id), [accounts[0].id])
        for blocked in [home, pending, inherited] {
            session.select(profile: blocked.id)
            XCTAssertNotNil(session.failure)
            session.failure = nil
            XCTAssertTrue(session.library === library)
            XCTAssertEqual(profiles.activeProfileID(), adult.id)
        }
        session.select(profile: other.id)
        XCTAssertFalse(library.active)
        XCTAssertEqual(session.accounts.map(\.id), [accounts[1].id])
        let restored = MacSession(defaults: defaults)
        restored.restore { store }
        XCTAssertEqual(restored.library?.account.id, accounts[1].id)
        XCTAssertNil(restored.library?.source(accounts[0].id))
    }

    func testLeavingKidsRequiresFreshParentalThenProfilePIN() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfileStore(defaults: defaults)
        let store = AccountStore(secureStore: InMemorySecureStore())
        var adult = Profile(name: "Adult")
        adult.replaceParentalPIN(with: try XCTUnwrap(ParentalPIN.make(pin: "2345")))
        adult.replaceLock(with: try XCTUnwrap(ProfileLock.make(pin: "6789")))
        let child = Profile(name: "Child", isKidsProfile: true)
        profiles.saveProfiles([adult, child])
        profiles.setActiveAccountIDs([], forProfile: adult.id)
        profiles.setActiveAccountIDs([], forProfile: child.id)
        profiles.setActiveProfileID(child.id)
        let session = MacSession(defaults: defaults)
        session.restore { store }
        XCTAssertEqual(session.viewer?.profileID, child.id)
        XCTAssertFalse(session.canManageProfiles)
        XCTAssertNil(session.unlockRequest)
        XCTAssertEqual(session.selectableProfiles.map(\.id), [adult.id, child.id])
        session.select(profile: adult.id)
        let first = try XCTUnwrap(session.unlockRequest)
        XCTAssertTrue(first.parental)
        do { try await session.unlock(first, pin: "6789"); XCTFail("Profile PIN bypassed parental gate") }
        catch AppError.accessRestricted {}
        try await session.unlock(first, pin: "2345")
        let second = try XCTUnwrap(session.unlockRequest)
        XCTAssertFalse(second.parental)
        XCTAssertEqual(session.viewer?.profileID, child.id)
        XCTAssertEqual(profiles.activeProfileID(), child.id)
        session.unlockRequest = nil
        do { try await session.unlock(second, pin: "6789"); XCTFail("Cancelled switch succeeded") }
        catch AppError.accessRestricted {}
        session.select(profile: adult.id)
        let retry = try XCTUnwrap(session.unlockRequest)
        XCTAssertTrue(retry.parental)
        try await session.unlock(retry, pin: "2345")
        let stale = try XCTUnwrap(session.unlockRequest)
        adult.replaceParentalPIN(with: try XCTUnwrap(ParentalPIN.make(pin: "3456")))
        profiles.saveProfiles([adult, child])
        do { try await session.unlock(stale, pin: "6789"); XCTFail("Stale parental approval was reused") }
        catch AppError.accessRestricted {}
        XCTAssertEqual(session.viewer?.profileID, child.id)
        XCTAssertEqual(profiles.activeProfileID(), child.id)
        session.select(profile: adult.id)
        try await session.unlock(XCTUnwrap(session.unlockRequest), pin: "3456")
        try await session.unlock(XCTUnwrap(session.unlockRequest), pin: "6789")
        XCTAssertEqual(session.viewer?.profileID, adult.id)
        XCTAssertEqual(profiles.activeProfileID(), adult.id)
        let restored = MacSession(defaults: defaults)
        restored.restore { store }
        XCTAssertFalse(try XCTUnwrap(restored.unlockRequest).parental)
        XCTAssertNil(restored.viewer)
    }

    func testMissingSelectionHonorsLegacyParentalGateAndRejectsChangedMembership() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfileStore(defaults: defaults)
        let adult = Profile(id: ProfileStore.defaultProfileID, name: "Adult")
        let child = Profile(name: "Child", isKidsProfile: true)
        profiles.saveProfiles([adult, child])
        profiles.setParentalPIN(try XCTUnwrap(ParentalPIN.make(pin: "2345")))
        profiles.setActiveAccountIDs([], forProfile: adult.id)
        let session = MacSession(defaults: defaults)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        XCTAssertNil(session.viewer)
        XCTAssertNil(profiles.activeProfileID())
        session.select(profile: adult.id)
        let request = try XCTUnwrap(session.unlockRequest)
        XCTAssertTrue(request.parental)
        profiles.setActiveAccountIDs(["changed"], forProfile: adult.id)
        do { try await session.unlock(request, pin: "2345"); XCTFail("Changed scope received stale approval") }
        catch AppError.accessRestricted {}
        XCTAssertNil(session.viewer)
        XCTAssertNil(profiles.activeProfileID())
        profiles.setActiveAccountIDs([], forProfile: adult.id)
        session.select(profile: adult.id)
        try await session.unlock(XCTUnwrap(session.unlockRequest), pin: "2345")
        XCTAssertEqual(session.viewer?.profileID, adult.id)
    }

    func testRestrictedRosterDoesNotRestoreAdultSession() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfileStore(defaults: defaults)
        var profile = Profile(name: "Restricted")
        profile.isKidsProfile = true
        profiles.saveProfiles([profile])
        profiles.setActiveProfileID(profile.id)
        let session = MacSession(defaults: defaults)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        XCTAssertNil(session.library)
        XCTAssertNil(session.store)
        XCTAssertNotNil(session.failure)
    }

    func testKidsMembershipSurvivesRelaunchWithoutManagementOrDiscovery() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfileStore(defaults: defaults)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { store }
        let parent = session.profileID
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        for user in ["family", "private"] {
            session.choosingServer = true
            try session.connect(.init(server: server, userID: user, userName: user, deviceID: "test", accessToken: "fixture"))
        }
        let family = try XCTUnwrap(session.accounts.first { $0.userID == "family" })
        let other = try XCTUnwrap(session.accounts.first { $0.userID == "private" })
        profiles.setFirstRunProfileSetupComplete(true)
        session.addProfile(named: "Child")
        let child = try XCTUnwrap(session.activeProfile)
        session.select(profile: parent)
        try await session.setParentalPIN("4321", currentPIN: nil)
        let owner = try XCTUnwrap(session.library?.source(family.id))
        owner.libraries = [.init(id: "films", title: "Films", kind: .movie)]
        let key = try XCTUnwrap(owner.accountLibraries.first?.key)
        try session.saveAccess(child, membership: [other.id], selected: [family.id], kids: true, libraryChanges: [key: false])
        XCTAssertTrue(owner.home.isEnabled(key))
        session.select(profile: child.id)
        XCTAssertFalse(try XCTUnwrap(session.library).home.isEnabled(key))
        XCTAssertEqual(session.accounts.map(\.id), [family.id])
        XCTAssertFalse(session.canManageProfiles)
        XCTAssertFalse(session.canOpenFile)
        XCTAssertFalse(try XCTUnwrap(session.viewer).hero.allowsDiscovery)
        XCTAssertThrowsError(try session.managementModel())
        XCTAssertNil(session.library?.source(other.id))
        session.addProfile(named: "Not allowed")
        XCTAssertEqual(session.roster.count, 2)
        session.disconnect()
        XCTAssertEqual(store.loadAccounts().count, 2)
        let restored = MacSession(defaults: defaults, initialVolume: 0)
        restored.restore { store }
        XCTAssertEqual(restored.viewer?.profileID, child.id)
        XCTAssertFalse(try XCTUnwrap(restored.library).home.isEnabled(key))
        XCTAssertFalse(restored.canManageProfiles)
        restored.select(profile: parent)
        let request = try XCTUnwrap(restored.unlockRequest)
        XCTAssertTrue(request.parental)
        try await restored.unlock(request, pin: "4321")
        XCTAssertEqual(restored.accounts.count, 2)
        XCTAssertTrue(restored.canManageProfiles)
        session.library?.deactivate()
        restored.library?.deactivate()
    }

    private func restoredHome(_ providers: [ProviderKind], http: StubHTTPClient, linked: Bool = true,
                              offline: Bool = false, addresses: [Int: URL] = [:],
                              widgets: HomeWidgetStore? = nil) throws -> MacSession {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        var profile = Profile(name: "Morgan")
        profile.avatarPhotoDeclined = true
        var ids: [String] = []
        for (index, provider) in providers.enumerated() {
            let address = try XCTUnwrap(addresses[index] ?? URL(string: "https://s\(index).invalid"))
            let server = MediaServer(id: "s\(index)", name: "Cinema \(index + 1)", baseURL: address, provider: provider)
            var login = UserSession(server: server, userID: "owner", userName: "Owner", deviceID: "test",
                                    accessToken: "server-\(index)")
            if provider == .plex, linked { login.plexAccountToken = "linked-\(index)" }
            let account = try store.registerAuthenticatedSession(login).account
            ids.append(account.id)
            if provider == .plex {
                profile = profile.settingHomeUserBinding(.init(homeUserID: "member", name: "Morgan", requiresPIN: false),
                                                         forPlexAccount: account.id)
            }
        }
        let profiles = ProfileStore(defaults: defaults)
        profiles.saveProfiles([profile])
        profiles.setActiveAccountIDs(ids, forProfile: profile.id)
        profiles.setActiveProfileID(profile.id)
        profiles.setFirstRunProfileSetupComplete(true)
        defaults.set(offline, forKey: OfflineMode.preferenceKey)
        let state = try DurableLocalStateStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults, initialVolume: 0, localState: state, homeWidgetStore: widgets)
        session.plexHome.client = { PlexAuthClient(deviceProfile: .init(clientIdentifier: $0), http: http) }
        session.restore { store }
        return session
    }

    func testPlexHomeLaunchWithAnUnsharedServerUsesOnlyTheAuthenticatedViewer() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/api/v2/home/users", json: #"{"users":[{"uuid":"member","title":"Morgan","protected":false}]}"#)
        http.stub(pathSuffix: "/api/v2/home/users/member/switch", json: #"{"authToken":"member-cloud"}"#)
        http.stub(pathSuffix: "/api/v2/resources", json: #"[{"clientIdentifier":"s1","provides":"server","accessToken":"member-server"}]"#)
        let session = try restoredHome([.plex, .plex, .jellyfin, .emby], http: http)
        defer { session.library?.deactivate() }
        let request = try XCTUnwrap(session.plexHome.pending)
        XCTAssertNil(session.viewer)
        let next = try await session.advancePlexSwitch(request, challenge: nil, pin: "")
        XCTAssertNil(next)
        let library = try XCTUnwrap(session.library)
        XCTAssertEqual(library.provider.session.userID, "member")
        XCTAssertTrue(library.provider.session.accessToken == "member-cloud")
        XCTAssertNil(library.downloads)
        let sibling = try XCTUnwrap(library.source(request.members[1].id))
        XCTAssertEqual(sibling.provider.session.userID, "member")
        XCTAssertTrue(sibling.provider.session.accessToken == "member-server")
        XCTAssertTrue(try XCTUnwrap(sibling.downloads).available)
        XCTAssertEqual(library.additional.map(\.provider.kind), [.plex, .jellyfin, .emby])
        XCTAssertFalse(session.canManageProfiles)
    }

    func testUnsharedPlexServerDoesNotBlockHomeFeedsOrWidgetsFromSharedServer() async throws {
        let unshared = try LoopbackHTTPServer { request in
            if request.target.hasPrefix("/library/sections") { return .json(#"{"MediaContainer":{"Directory":[]}}"#) }
            return .init(status: 401)
        }
        let shared = try LoopbackHTTPServer { request in
            if request.target.hasPrefix("/library/sections") {
                return .json(#"{"MediaContainer":{"Directory":[{"key":"1","title":"Movies","type":"movie"}]}}"#)
            }
            if request.target.hasPrefix("/hubs/promoted") { return .json(#"{"MediaContainer":{"Hub":[]}}"#) }
            guard request.target.hasPrefix("/hubs/continueWatching/items") ||
                request.target.hasPrefix("/library/recentlyAdded") else { return .init(status: 404) }
            return .json("""
            {"MediaContainer":{"size":1,"totalSize":1,"Metadata":[
              {"ratingKey":"movie","type":"movie","title":"Orbit","duration":7200000,"viewOffset":1800000}]}}
            """)
        }
        addTeardownBlock { await unshared.stop(); await shared.stop() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/api/v2/home/users", json: #"{"users":[{"uuid":"member","protected":false}]}"#)
        http.stub(pathSuffix: "/api/v2/home/users/member/switch", json: #"{"authToken":"member-cloud"}"#)
        http.stub(pathSuffix: "/api/v2/resources", json: #"[{"clientIdentifier":"s1","provides":"server","accessToken":"member-server"}]"#)
        let addresses = try await [0: unshared.start(), 1: shared.start()]
        let session = try restoredHome([.plex, .plex], http: http, addresses: addresses, widgets: .init(directory: directory))
        defer { session.library?.deactivate() }
        let request = try XCTUnwrap(session.plexHome.pending)
        _ = try await session.advancePlexSwitch(request, challenge: nil, pin: "")
        let root = try XCTUnwrap(session.library)
        let scope = try XCTUnwrap(session.homeWidgetScope)
        await root.refresh()
        XCTAssertNil(root.failure)
        XCTAssertEqual(root.recent.map(\.title), ["Orbit"])
        XCTAssertEqual(root.feeds.confirmedWatching(in: root)?.map(\.sourceAccountID), [request.members[1].id])
        XCTAssertEqual(session.homeWidgetScope, scope)
        let snapshot = try await root.feeds.snapshot(.continueWatching, in: root, visibility: root.home.visibility)
        XCTAssertTrue(snapshot.failures.isEmpty)
        XCTAssertEqual(snapshot.value.map(\.title), ["Orbit"])
        await root.shelves.loadServerRows(for: root)
        let requests = await unshared.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testPlexHomeLaunchNeverTreatsFailedResourceLookupAsAnEmptyShare() async throws {
        for status in [401, 500] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/api/v2/home/users", json: #"{"users":[{"uuid":"member","protected":false}]}"#)
            http.stub(pathSuffix: "/api/v2/home/users/member/switch", json: #"{"authToken":"member-cloud"}"#)
            http.stub(pathSuffix: "/api/v2/resources", json: "[]", status: status)
            let session = try restoredHome([.plex], http: http)
            let request = try XCTUnwrap(session.plexHome.pending)
            do {
                _ = try await session.advancePlexSwitch(request, challenge: nil, pin: "")
                XCTFail("Failed lookup accepted as an empty share")
            } catch let error as AppError {
                XCTAssertEqual(error, status == 401 ? .unauthorized : .invalidResponse)
            }
            XCTAssertNil(request.rejectedAccount)
            XCTAssertTrue(request.grants.isEmpty)
            XCTAssertNil(session.viewer)
            XCTAssertNil(session.library)
        }
    }

    func testPlexHomeLaunchRetriesThenRelinksTheSavedServerBeforeCheckingPINAgain() async throws {
        let http = StubHTTPClient()
        http.error = .serverUnreachable
        http.stub(pathSuffix: "/api/v2/home/users", json: "{}", status: 401)
        let session = try restoredHome([.plex], http: http, linked: false, offline: true)
        defer { session.setOfflineMode(false) }
        let store = try XCTUnwrap(session.store)
        let request = try XCTUnwrap(session.plexHome.pending)
        let account = try XCTUnwrap(request.members.first)
        let (window, host) = profileChooserWindow(session)
        defer { window.close(); session.cancelPlexSwitch(); session.library?.deactivate() }
        let online = try await renderedPoint("Go Online", in: host, capture: "Plex-Offline")
        XCTAssertNil(window.attachedSheet)
        XCTAssertTrue(http.sentPaths.isEmpty)
        try click(window, at: online)
        _ = try await renderedPoint("Check your connection", in: host, capture: "Plex-Connection")
        XCTAssertNil(request.rejectedAccount)
        http.error = nil
        try click(window, at: await renderedPoint("Retry", in: host))
        let signIn = try await renderedPoint("Sign In Again", in: host, capture: "Plex-Reconnect")
        XCTAssertEqual(request.rejectedAccount, account)
        XCTAssertTrue(http.sentHeaders.last?["X-Plex-Token"] == "server-0")
        XCTAssertNil(session.viewer)
        let pending = StubHTTPClient()
        pending.stub(pathSuffix: "/api/v2/pins", json: #"{"id":1,"code":"CODE"}"#)
        pending.stub(pathSuffix: "/api/v2/pins/1", json: #"{"id":1,"code":"CODE"}"#)
        session.plexHome.linkService = { PlexAuthService(deviceID: $0, http: pending, probeHTTP: pending) }
        try click(window, at: signIn)
        _ = try await renderedPoint("Link your Plex account", in: host)
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil))
        let qrDeadline = ContinuousClock.now + .seconds(5)
        while true {
            let bitmap = try renderedShelf(host)
            let image = CIImage(cgImage: try XCTUnwrap(bitmap.cgImage))
            if detector.features(in: image).contains(where: { ($0 as? CIQRCodeFeature)?.messageString?.contains("code=CODE") == true }) {
                try captureControl(bitmap, name: "Plex-Pairing")
                break
            }
            guard ContinuousClock.now < qrDeadline else { return XCTFail("Missing hosted Plex link code") }
            try await Task.sleep(for: .milliseconds(40))
        }
        try sendPINKey("\u{1b}", code: 53, to: window)
        let again = try await renderedPoint("Sign In Again", in: host)
        XCTAssertTrue(session.plexHome.pending === request)
        XCTAssertNil(session.viewer)
        XCTAssertTrue(store.token(for: account.id) == "server-0")

        let link = StubHTTPClient()
        link.stub(pathSuffix: "/api/v2/pins", json: #"{"id":1,"code":"CODE"}"#)
        link.stub(pathSuffix: "/api/v2/pins/1", json: #"{"id":1,"code":"CODE","authToken":"new-link"}"#)
        link.stub(pathSuffix: "/api/v2/user", json: #"{"uuid":"owner","username":"Owner"}"#)
        link.stub(pathSuffix: "/identity", json: "{}")
        link.stub(pathSuffix: "/api/v2/resources", json: """
        [{"clientIdentifier":"s0","name":"Cinema 1","provides":"server","accessToken":"new-server",
          "connections":[{"uri":"https://s0.invalid","local":true}]}]
        """)
        session.plexHome.linkService = { PlexAuthService(deviceID: $0, http: link, probeHTTP: link) }
        let fresh = StubHTTPClient()
        fresh.stub(pathSuffix: "/api/v2/home/users", json: #"{"users":[{"uuid":"member","title":"Morgan","protected":true}]}"#)
        session.plexHome.client = { PlexAuthClient(deviceProfile: .init(clientIdentifier: $0), http: fresh) }
        try click(window, at: again)
        let deadline = ContinuousClock.now + .seconds(5)
        while session.plexHome.pending?.pinUser == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let current = try XCTUnwrap(session.plexHome.pending)
        XCTAssertFalse(current === request)
        XCTAssertEqual(current.pinUser?.id, "member")
        XCTAssertEqual(current.selection, request.selection)
        XCTAssertTrue(store.plexAccountToken(for: account.id) == "new-link")
        XCTAssertTrue(store.token(for: account.id) == "new-server")
        XCTAssertTrue(fresh.sentHeaders.first?["X-Plex-Token"] == "new-link")
        XCTAssertNil(session.library)
        XCTAssertNil(session.viewer)
        _ = try await renderedPoint("Morgan", in: host, capture: "Plex-Relink-PIN")
        XCTAssertNil(window.attachedSheet)
        try sendPINKey("\u{1b}", code: 53, to: window)
        _ = try await renderedPoint("Profiles", in: host)
        XCTAssertNil(session.viewer)
    }

    func testPlexHomeChosenAfterDismissingStartupUnlockUsesTheGridInsteadOfAnotherSheet() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/api/v2/home/users", json: #"{"users":[{"uuid":"member","title":"Morgan","protected":true}]}"#)
        let session = try restoredHome([.plex], http: http)
        let (window, host) = profileChooserWindow(session)
        defer { window.close() }
        func focusedEditor() async throws -> NSTextView {
            let deadline = ContinuousClock.now + .seconds(4)
            while !(window.firstResponder is NSTextView), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            return try XCTUnwrap(window.firstResponder as? NSTextView)
        }
        _ = try await focusedEditor()
        _ = try await renderedPoint("Morgan", in: host, capture: "Plex-Startup-PIN")
        try click(window, at: CGPoint(x: host.bounds.width - 32, y: host.bounds.height - 32))
        _ = try await renderedPoint("Profiles", in: host)
        XCTAssertNil(session.viewer)
        try click(window, at: await renderedPoint("Morgan", in: host))
        let editor = try await focusedEditor()
        let name = try await renderedPoint("Morgan", in: host, capture: "Plex-Chooser-PIN") {
            $0.y > editor.convert(editor.bounds, to: nil).midY
        }
        XCTAssertGreaterThan(name.y, editor.convert(editor.bounds, to: nil).midY)
        XCTAssertNil(window.attachedSheet)
        XCTAssertTrue(window.firstResponder is NSTextView)
        XCTAssertEqual(session.plexHome.pending?.pinUser?.id, "member")
        try sendPINKey("\u{1b}", code: 53, to: window)
        _ = try await renderedPoint("Profiles", in: host)
        XCTAssertFalse(session.switchingProfile)
        XCTAssertNil(session.viewer)
        XCTAssertFalse(http.sentPaths.contains { $0.hasSuffix("/switch") })
    }

    func testPlexHomeRecoveryRejectsWrongOrSupersededLogin() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/api/v2/home/users", json: "{}", status: 403)
        let session = try restoredHome([.plex], http: http)
        let request = try XCTUnwrap(session.plexHome.pending)
        do {
            _ = try await session.advancePlexSwitch(request, challenge: nil, pin: "")
            XCTFail("Rejected sign-in opened the profile")
        } catch AppError.unauthorized {}
        let account = try XCTUnwrap(request.rejectedAccount)
        let login = account.session(token: "replacement")
        var wrong = login
        wrong.userID = "someone-else"
        XCTAssertThrowsError(try session.reconnectPlex(wrong, account: account, request: request))
        session.select(profile: request.selection.target.id)
        XCTAssertThrowsError(try session.reconnectPlex(login, account: account, request: request))
        XCTAssertTrue(session.store?.plexAccountToken(for: account.id) == "linked-0")
        XCTAssertNil(session.viewer)
    }

    func testPlexHomeRequiresFreshGrantAndNeverPublishesTheOwnerAsTheManagedUser() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let state = try DurableLocalStateStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults, initialVolume: 0, localState: state)
        session.restore { store }
        session.choosingServer = true
        let server = MediaServer(id: "cinema", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        try session.connect(.init(server: server, userID: "owner", userName: "Owner", deviceID: "test", accessToken: "owner-fixture"))
        let source = try XCTUnwrap(session.accounts.first)
        let owner = try XCTUnwrap(session.library)
        let albums = MediaLibrary(id: "albums", title: "Albums", kind: .folder, isMusic: true)
        owner.libraries = [albums]
        let music = MacMusicScope(owner: owner, provider: try XCTUnwrap(owner.provider as? any MusicProvider), section: albums)
        XCTAssertTrue(music.isCurrent(in: session))
        let ownerLanding = { [weak model = owner.musicLanding(for: albums)] in model }
        XCTAssertNotNil(ownerLanding())
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/api/v2/home/users", json: #"{"users":[{"uuid":"kid","title":"Kid","restricted":true,"protected":true}]}"#)
        http.stub(pathSuffix: "/api/v2/home/users/kid/switch", json: #"{"authToken":"cloud-fixture"}"#)
        http.stub(pathSuffix: "/api/v2/resources", json: #"[{"clientIdentifier":"cinema","provides":"server","accessToken":"server-fixture"}]"#)
        session.plexHome.client = { PlexAuthClient(deviceProfile: .init(clientIdentifier: $0), http: http) }
        try session.addPlexProfile(.init(id: "kid", name: "Kid", requiresPIN: false, isRestricted: true), from: source)
        let first = try XCTUnwrap(session.plexHome.pending)
        let challenge = try await session.advancePlexSwitch(first, challenge: nil, pin: "")
        XCTAssertEqual(challenge?.id, source.id)
        XCTAssertTrue(session.library === owner)
        XCTAssertFalse(http.sentPaths.contains { $0.hasSuffix("/switch") })
        session.cancelPlexSwitch()
        do {
            _ = try await session.advancePlexSwitch(first, challenge: challenge, pin: "1234")
            XCTFail("Cancelled activation was published")
        } catch is CancellationError {}
        session.select(profile: first.selection.target.id)
        let pending = try XCTUnwrap(session.plexHome.pending)
        let next = try await session.advancePlexSwitch(pending, challenge: nil, pin: "")
        let done = try await session.advancePlexSwitch(pending, challenge: next, pin: "1234")
        XCTAssertNil(done)
        let child = try XCTUnwrap(session.library)
        XCTAssertFalse(owner.active)
        XCTAssertFalse(music.isCurrent(in: session))
        XCTAssertNil(ownerLanding())
        child.libraries = [albums]
        XCTAssertNil(child.musicLanding(for: albums).state.value)
        XCTAssertEqual(child.resolvedAccount.plexHomeUserID, "kid")
        XCTAssertNil(child.downloads)
        XCTAssertEqual(child.provider.session.userID, "kid")
        XCTAssertTrue(child.provider.session.accessToken == "server-fixture")
        XCTAssertNotEqual(child.account.credentialRevision, source.credentialRevision)
        XCTAssertTrue(store.token(for: source.id) == "owner-fixture")
        XCTAssertFalse(session.canManageProfiles)
        let restored = MacSession(defaults: defaults, initialVolume: 0)
        restored.restore { store }
        XCTAssertNil(restored.library)
        let stale = try XCTUnwrap(restored.plexHome.pending)
        restored.plexHome.client = session.plexHome.client
        let freshChallenge = try await restored.advancePlexSwitch(stale, challenge: nil, pin: "")
        let count = http.sentPaths.count
        ProfileStore(defaults: defaults).setActiveAccountIDs([], forProfile: session.profileID)
        do {
            _ = try await restored.advancePlexSwitch(stale, challenge: freshChallenge, pin: "1234")
            XCTFail("The changed profile membership admitted a stale PIN")
        } catch AppError.accessRestricted {}
        XCTAssertEqual(http.sentPaths.count, count)
        XCTAssertNil(restored.library)
        XCTAssertNil(restored.plexHome.pending)
        session.lockCurrentProfile()
        XCTAssertFalse(child.authorized)
        XCTAssertNil(session.library)
    }

    func testDownloadsRequireVerifiedPlexHomeViewerAndRejectRevokedMembership() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = try DurableLocalStateStore(secureStore: InMemorySecureStore())
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults, initialVolume: 0, localState: state)
        session.restore { store }
        session.choosingServer = true
        let server = MediaServer(id: suite, name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        try session.connect(.init(server: server, userID: "owner", userName: "Owner", deviceID: "test", accessToken: "fixture"))
        let source = try XCTUnwrap(session.accounts.first)
        let owner = try XCTUnwrap(session.library?.downloads)
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/api/v2/home/users", json: #"{"users":[{"uuid":"adult","title":"Adult","restricted":false,"protected":true}]}"#)
        http.stub(pathSuffix: "/api/v2/home/users/adult/switch", json: #"{"authToken":"cloud-fixture"}"#)
        http.stub(pathSuffix: "/api/v2/resources", json: #"[{"clientIdentifier":"\#(suite)","provides":"server","accessToken":"server-fixture"}]"#)
        session.plexHome.client = { PlexAuthClient(deviceProfile: .init(clientIdentifier: $0), http: http) }
        try session.addPlexProfile(.init(id: "adult", name: "Adult", requiresPIN: true), from: source)
        let pending = try XCTUnwrap(session.plexHome.pending)
        XCTAssertFalse(MacNavigationSettings.canEdit(session))
        XCTAssertFalse(owner.available)
        let challenge = try await session.advancePlexSwitch(pending, challenge: nil, pin: "")
        _ = try await session.advancePlexSwitch(pending, challenge: challenge, pin: "1234")
        let downloads = try XCTUnwrap(session.library?.downloads)
        XCTAssertTrue(downloads.available)
        XCTAssertEqual(downloads.account.userID, "adult")
        XCTAssertFalse(session.canOpenFile)
        XCTAssertFalse(session.canManageProfiles)
        XCTAssertTrue(MacNavigationSettings.canEdit(session))
        XCTAssertFalse(owner.available)
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, sourceAccountID: source.id)
        let record = DownloadedMediaRecord(
            identity: .sameItemID(item.id), sourceKind: .managedHTTP, status: .paused,
            managedHTTPSource: .init(provider: .plex, accountID: source.id, itemID: item.id),
            localFileName: "media.mp4", snapshot: .init(item: item, sourceUserID: "owner")
        )
        _ = try await downloads.registry.beginDownload(record)
        await downloads.reload()
        XCTAssertTrue(downloads.records.isEmpty)
        ProfileStore(defaults: defaults).setActiveAccountIDs([], forProfile: session.profileID)
        XCTAssertFalse(downloads.available)
        do {
            _ = try await downloads.offline.latest(limit: 1)
            XCTFail("A revoked grant could still read the catalog")
        } catch AppError.accessRestricted {}
        session.lockCurrentProfile()
        XCTAssertNil(session.library)
    }

    func testMatchedPlexHomeUsesPromotedRowsAndBatchesTheLibraryRequest() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "viewer", defaults: defaults)
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections", json: """
        {"MediaContainer":{"Directory":[{"key":"1","type":"movie","title":"Movies"}]}}
        """)
        http.stub(pathSuffix: "/hubs/promoted", json: """
        {"MediaContainer":{"Hub":[
          {"hubIdentifier":"movie.custom","title":"Staff picks","type":"movie","size":1,
           "Metadata":[{"ratingKey":"pick","title":"Orbit","type":"movie","librarySectionID":1}]},
          {"hubIdentifier":"movie.recentlyadded.1","title":"Fresh","type":"movie","size":1,
           "Metadata":[{"ratingKey":"new","title":"Sunset","type":"movie","librarySectionID":1}]}
        ]}}
        """)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        let login = UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(login).account
        let root = try MacLibrary(account: account, store: store, http: http, profileID: viewer.profileID, viewer: viewer)
        defer { root.deactivate() }
        await root.shelves.loadServerRows(for: root)
        XCTAssertEqual(root.homePresentations(saved: []).map(\.choice.title), ["Staff picks", "Fresh"])
        XCTAssertEqual(root.shelves.serverRows.flatMap(\.items).map(\.id), ["pick", "new"])
        XCTAssertEqual(http.sentPaths.filter { $0 == "/hubs/promoted" }.count, 2)
        XCTAssertFalse(root.serverRowsFailed)
        root.home.setEnabled(false, for: "\(account.id):1")
        await root.shelves.loadServerRows(for: root)
        XCTAssertTrue(root.homePresentations(saved: []).isEmpty)
        XCTAssertEqual(http.sentPaths.filter { $0 == "/hubs/promoted" }.count, 2)
    }

    func testPlexHomeRestoresViewerAndKeepsMusicLibrary() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "viewer", defaults: defaults)
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections", json: """
        {"MediaContainer":{"size":2,"Directory":[
         {"key":"1","title":"Movies","type":"movie"},
         {"key":"2","title":"Albums","type":"artist"}]}}
        """)
        let page = """
        {"MediaContainer":{"size":1,"totalSize":1,"Metadata":[
         {"ratingKey":"101","type":"movie","title":"Movie","duration":7200000,"viewOffset":1800000}]}}
        """
        http.stub(pathSuffix: "/library/onDeck", json: page)
        http.stub(pathSuffix: "/library/recentlyAdded", json: page)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        let session = UserSession(server: server, userID: "u1", userName: "Test", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(session).account
        let library = try MacLibrary(account: account, store: store, http: http, profileID: viewer.profileID, viewer: viewer)
        await library.refresh()
        XCTAssertNil(library.failure)
        XCTAssertEqual(library.libraries.first(where: \.isMusic)?.id, "2")
        XCTAssertEqual(library.continuing.first?.resumePosition, 1800)
        XCTAssertEqual(library.recent.first?.id, "101")
        http.stub(pathSuffix: "/library/sections/watchlist/all", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"global","guid":"plex://movie/global","type":"movie","title":"Movie"}]}}
        """)
        let local = """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"101","guid":"plex://movie/global","type":"movie","title":"Movie"}]}}
        """
        http.stub(pathSuffix: "/library/all", json: local)
        http.stub(pathSuffix: "/library/metadata/101", json: local)
        async let home = library.combinedWatchlist()
        async let sidebar = library.savedItems()
        let (combined, saved) = try await (home, sidebar)
        let entry = try XCTUnwrap(saved.first)
        XCTAssertEqual(combined.value.first?.id, entry.id)
        XCTAssertFalse(entry.locallyValidatedPlayableSource)
        let request = try XCTUnwrap(MacHeroLibraryRequest(entry, in: library))
        let target = await request.resolve(in: library)
        XCTAssertEqual(target?.id, "101")
        XCTAssertEqual(target?.sourceAccountID, account.id)
        XCTAssertEqual(target?.heroCTA(seerConnected: false), .play)
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/library/metadata/101") }.count, 1)
        XCTAssertFalse(http.sentPaths.contains { $0.hasSuffix("/library/metadata/global") })
        XCTAssertNil(MacHeroLibraryRequest(try XCTUnwrap(target), in: library))
        let detail = try await library.detail(for: entry)
        let copy = try await library.resolvingFavorite(detail)
        XCTAssertEqual(copy.id, "101")
        XCTAssertTrue(copy.isFavorite)
        XCTAssertTrue(copy.locallyValidatedPlayableSource)
        XCTAssertTrue(library.canToggleFavorite(copy))
        let path = "/library/sections/watchlist/all"
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix(path) }.count, 1)
        library.revision = UUID()
        XCTAssertFalse(library.canToggleFavorite(copy))
        let retired = await request.resolve(in: library)
        XCTAssertNil(retired)
        http.error = .invalidResponse
        do {
            _ = try await library.savedItems()
            XCTFail("A failed refresh must not reuse the previous Watchlist.")
        } catch { XCTAssertNotNil(error as? AppError) }
        http.error = nil
        http.stubSequence(pathSuffix: path, jsons: [#"{"MediaContainer":{"size":0,"Metadata":[]}}"#])
        let refreshed = try await library.resolvingFavorite(detail)
        XCTAssertFalse(refreshed.isFavorite)
        XCTAssertTrue(library.canToggleFavorite(refreshed))
        XCTAssertFalse(library.canToggleFavorite(copy))
        try store.remove(id: account.id)
        do {
            _ = try await library.savedItems()
            XCTFail("A removed account must not return its cached Watchlist.")
        } catch { XCTAssertEqual(error as? AppError, .accessRestricted) }
        XCTAssertThrowsError(try MacLibrary(account: account, store: store, http: http))
    }

    func testWatchlistHeroRejectsConflictingAndHiddenLiveCopies() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "guest", defaults: defaults)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .plex)
        let login = UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(login).account
        let http = StubHTTPClient()
        let library = try MacLibrary(account: account, store: store, http: http, profileID: "guest", viewer: viewer)
        defer { library.deactivate() }
        var entry = MediaItem(id: "global", title: "Film", kind: .movie, locallyValidatedPlayableSource: false,
                              sourceAccountID: account.id)
        XCTAssertNil(MacHeroLibraryRequest(entry, in: library))
        entry.providerIDs["PlexGuid"] = "plex://movie/global"
        func record(_ guid: String, section: Int) -> String {
            """
            {"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"42","guid":"plex://movie/\(guid)",
             "type":"movie","title":"Film","librarySectionID":\(section)}]}}
            """
        }
        http.stub(pathSuffix: "/library/all", json: record("global", section: 1))
        http.stubSequence(pathSuffix: "/library/metadata/42", jsons: [record("different", section: 1), record("global", section: 2)])
        viewer.home.setEnabled(false, for: "\(account.id):2")
        let request = try XCTUnwrap(MacHeroLibraryRequest(entry, in: library))
        let conflict = await request.resolve(in: library)
        XCTAssertNil(conflict)
        let hidden = await request.resolve(in: library)
        XCTAssertNil(hidden)
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/library/metadata/42") }.count, 2)
    }

    func testExplicitVersionCheckHydratesMissingFileChoicesOnTheOwningServer() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = StubHTTPClient()
            http.stubPresentation("movie", user: "u", kind: kind, json: #"{"Id":"movie","Name":"Cinema","Type":"Movie"}"#)
            http.stub(pathSuffix: "/Items/movie/PlaybackInfo", json: """
            {"MediaSources":[{"Id":"hd","Container":"mp4","SupportsDirectPlay":true},
                             {"Id":"uhd","Container":"mkv","SupportsDirectPlay":true}]}
            """)
            let store = AccountStore(secureStore: InMemorySecureStore())
            let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: kind)
            let session = UserSession(server: server, userID: "u", userName: "Test", deviceID: "test", accessToken: "fixture")
            let account = try store.registerAuthenticatedSession(session).account
            let library = try MacLibrary(account: account, store: store, http: http)
            let title = MediaItem(id: "movie", title: "Cinema", kind: .movie)
            let full = try await library.playbackInventory(for: title)
            XCTAssertEqual(full.sourceAccountID, account.id)
            XCTAssertEqual(full.versions.map(\.id), ["hd", "uhd"])
            do {
                _ = try await library.playbackInventory(for: title.taggingSource("other"))
                XCTFail("A different account supplied the version inventory")
            } catch AppError.accessRestricted {}
        }
    }

    func testHomeWatchlistUsesTheSeriesOnTheOwningAccount() async throws {
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        let login = UserSession(server: server, userID: "u1", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(login).account
        let http = StubHTTPClient()
        let show = #"{"Items":[{"Id":"show","Type":"Series","Name":"Show","UserData":{"IsFavorite":true}}],"TotalRecordCount":1}"#
        // Jellyfin uses the same path for series detail and Watchlist membership reads.
        http.stubSequence(pathSuffix: "/Users/u1/Items", jsons: [show, show, show, #"{"Items":[],"TotalRecordCount":0}"#])
        http.stub(pathSuffix: "/Users/u1/FavoriteItems/show", json: "{}")
        let library = try MacLibrary(account: account, store: store, http: http)
        defer { library.deactivate() }
        var episode = MediaItem(id: "episode", title: "Pilot", kind: .episode)
        episode.seriesID = "show"
        do {
            _ = try await library.heroWatchlistItem(episode.taggingSource("other"))
            XCTFail("Accepted another account")
        } catch AppError.accessRestricted {}
        XCTAssertTrue(http.sentPaths.isEmpty)
        let subject = try await library.heroWatchlistItem(episode.taggingSource(account.id))
        XCTAssertTrue(subject.isFavorite)
        try await library.toggle(subject, favorite: true)
        XCTAssertEqual(http.sentPaths.last, "/Users/u1/FavoriteItems/show")
        XCTAssertEqual(http.sentMethods.last, .delete)
        let reloaded = try await library.heroWatchlistItem(episode.taggingSource(account.id))
        XCTAssertFalse(reloaded.isFavorite, "A stale series record must not override refreshed membership.")
        XCTAssertTrue(http.sentQueryItems.last?.contains(URLQueryItem(name: "Filters", value: "IsFavorite")) == true)
    }

    func testHiddenWatchlistOnlyLoadsTheFeaturedTitle() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        let login = UserSession(server: server, userID: "u1", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(login).account
        let http = StubHTTPClient()
        http.stubPresentation("film", json: #"{"Id":"film","Type":"Movie","Name":"Film","UserData":{"IsFavorite":true}}"#)
        let viewer = MacViewer(profileID: "guest", defaults: defaults)
        viewer.home.setGlobalRowEnabled(false, for: .watchlist)
        viewer.hero.settings.sources = [.continueWatching]
        let library = try MacLibrary(account: account, store: store, http: http, profileID: "guest", viewer: viewer)
        defer { library.deactivate() }
        let title = MediaItem(id: "film", title: "Film", kind: .movie).taggingSource(account.id)
        let resolved = try await library.heroWatchlistItem(title)
        XCTAssertTrue(resolved.isFavorite)
        XCTAssertEqual(http.sentQueryItems.count, 1)
        XCTAssertTrue(http.sentQueryItems[0].contains(URLQueryItem(name: "Ids", value: "film")))
    }

    func testManagedHomeSearchResumeAndPlaybackGrant() async throws {
        let http = StubHTTPClient()
        let movie = """
        {"Id":"i1","Name":"Movie","Type":"Movie","RunTimeTicks":36000000000,
         "UserData":{"PlaybackPositionTicks":18000000000,"PlayedPercentage":50.0,"Played":false}}
        """
        let page = #"{"Items":[\#(movie)],"TotalRecordCount":1}"#
        http.stub(pathSuffix: "/Users/u1/Views", json: #"{"Items":[{"Id":"lib","Name":"Movies","CollectionType":"movies"}]}"#)
        http.stub(pathSuffix: "/Users/u1/Items/Resume", json: page)
        http.stub(pathSuffix: "/Shows/NextUp", json: #"{"Items":[]}"#)
        http.stub(pathSuffix: "/Users/u1/Items/Latest", json: "[\(movie)]")
        http.stub(pathSuffix: "/Users/u1/Items", json: page)
        http.stub(pathSuffix: "/Users/u1/Items/i1", json: movie)
        http.stub(pathSuffix: "/Items/i1/PlaybackInfo", json: """
        {"MediaSources":[{"Id":"source","Container":"mp4","SupportsDirectPlay":true,
          "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264"}]}],"PlaySessionId":"play"}
        """)
        for kind in [ProviderKind.jellyfin, .emby] {
            let store = AccountStore(secureStore: InMemorySecureStore())
            let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: kind)
            let session = UserSession(server: server, userID: "u1", userName: "Test", deviceID: "test", accessToken: "fixture")
            let account = try store.registerAuthenticatedSession(session).account
            let library = try MacLibrary(account: account, store: store, http: http)
            await library.refresh()
            XCTAssertNil(library.failure)
            XCTAssertEqual(library.libraries.first?.id, "lib")
            XCTAssertEqual(library.continuing.first?.resumePosition, 1800)
            XCTAssertEqual(library.recent.first?.id, "i1")
            let matches = try await library.provider.search(query: "Movie", limit: 10)
            XCTAssertEqual(matches.first?.id, "i1")
            let request = try await library.provider.playbackInfo(for: "i1")
            XCTAssertEqual(request.startPosition, 1800)
            guard case .authenticatedHTTP(let locator) = request.playbackSource else {
                return XCTFail("Expected a managed playback grant")
            }
            let url = try await library.resolver.resolve(locator)
            XCTAssertEqual(url.path, "/Videos/i1/stream.mp4")
            let record = DownloadedMediaRecord(
                identity: .external(source: "fixture", value: "i1"), sourceKind: .managedHTTP,
                managedHTTPSource: .init(provider: kind, accountID: account.id, itemID: "i1"),
                localFileName: "media.mp4",
                snapshot: .init(title: "Fixture", kind: .movie, sourceAccountID: account.id, sourceItemID: "i1", sourceUserID: "u1")
            )
            let original = try await library.originalURL(record)
            XCTAssertEqual(original.path, url.path)
            var wrongUser = record
            wrongUser.snapshot.sourceUserID = "another"
            XCTAssertFalse(library.authorizes(wrongUser))
            library.deactivate()
            XCTAssertFalse(library.authorizes(record))
            do {
                _ = try await library.resolver.resolve(locator)
                XCTFail("An inactive account resolved a playback grant")
            } catch AppError.unauthorized {}
        }
    }

    func testLiveGuideSettingsPreserveProfileFiltersAndChannelIdentity() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "guest", defaults: defaults, liveTVStorage: InMemorySecureStore())
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "TV", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        let login = UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(login).account
        let library = try MacLibrary(account: account, store: store, profileID: viewer.profileID, viewer: viewer)
        defer { library.deactivate() }
        let settings = LiveTVViewSettingsStore(defaults: defaults, namespace: viewer.namespace)
        settings.save(.init(sortByName: true, cleanChannelNames: false, guideUpdateInterval: .hourly))
        let catalog = library.liveCatalog
        let model = catalog.model
        try model.replaceChannels([
            .init(id: "1", number: 1, name: "Zulu", category: "News", symbol: "tv", accent: 0,
                  source: .iptv, tagline: "", configuredSourceID: "local"),
            .init(id: "2", number: 2, name: "Alpha  H D", category: "News", symbol: "tv", accent: 0,
                  source: .iptv, tagline: "", configuredSourceID: "local")
        ])
        XCTAssertEqual(model.visibleChannels.map(\.name), ["Alpha  H D", "Zulu"])
        model.configuredSourceID = "local"
        model.query = "news"
        model.toggleFavorite("2")
        var external = settings.load()
        external.wifiOnly = true
        settings.save(external)
        catalog.setViewSetting(\.cleanChannelNames, to: true)
        catalog.setViewSetting(\.sortByName, to: false)
        XCTAssertEqual(model.visibleChannels.map(\.name), ["Zulu", "Alpha HD"])
        XCTAssertEqual(model.favoriteIDs, ["2"])
        XCTAssertEqual(model.query, "news")
        XCTAssertEqual(try viewer.liveTVPreferences.load().browse.configuredSourceID, "local")
        XCTAssertTrue(settings.load().wifiOnly)
        XCTAssertEqual(settings.load().guideUpdateInterval, .hourly)
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults).load(), LiveTVViewSettings())
        let restored = MacLiveCatalog(root: library, preferences: viewer.liveTVPreferences)
        XCTAssertEqual(restored.viewSettings, settings.load())
        XCTAssertEqual(restored.model.sort, .channelNumber)
        XCTAssertTrue(restored.model.cleanChannelNames)
    }

    func testImportedPlaylistOnlyListsChannelsWithoutTuning() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("channels.m3u")
        try Data("#EXTM3U\n#EXTINF:-1,Fixture\nhttps://example.invalid/channel.ts\n".utf8).write(to: file)
        let credential = try IPTVCredential(mode: .file, address: XCTUnwrap(URL(string: "https://imported-playlist.invalid")))
        let login = try await IPTVProvider.importFile(file, credential: credential, name: "Test", deviceID: "test", cacheDirectory: root)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let account = try store.registerAuthenticatedSession(login).account
        let library = try MacLibrary(account: account, store: store, playlistDirectory: root)
        let source = try XCTUnwrap(library.provider as? any ServerLiveTVProviding)
        let availability = try await source.liveTVAvailability()
        XCTAssertTrue(availability.supportsPlayback)
        let channels = try await source.liveTVChannels()
        XCTAssertEqual(channels.map(\.name), ["Fixture"])
        await (library.provider as? any ProviderTeardown)?.teardown()
    }
}
