#if os(iOS)
import CoreModels
import CoreUI
import FeatureAuth
@testable import FeatureMusic
@testable import FeatureHomeCore
@testable import HomeBrowseKit
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import AppShelliOS
@testable import FeatureSettings

@MainActor
final class LibraryNavigationTests: XCTestCase {
    func testFirstWidgetPublicationEnrichesLaterRowsWhenFirstTwoThumbnailsAreWarm() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = HomeWidgetStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try makeApp(homeWidgetStore: store)
        let scope = try XCTUnwrap(app.homeWidgetScope)
        app.homeWidgets.authorize(scope)
        let bytes = UIGraphicsImageRenderer(size: .init(width: 16, height: 9)).pngData { ctx in
            UIColor.purple.setFill()
            ctx.fill(.init(x: 0, y: 0, width: 16, height: 9))
        }
        let films = try (0..<5).map { index in
            MediaItem(id: "film-\(index)", title: "Film \(index)", kind: .movie, posterURL: try cacheWidgetImageResponse(bytes))
        }
        for film in films.prefix(2) {
            let image = await ArtworkImageCache.shared.image(for: try XCTUnwrap(film.posterURL), variant: .landscapeCard)
            XCTAssertNotNil(image)
        }
        let warm = await PlozziOSHomeWidgetCards.make(watching: films, upcoming: [], appModel: app, allowsArtworkFetch: false)
        XCTAssertEqual(warm.watching.map { $0.artwork != nil }, [true, true, false, false, false])
        await app.homeWidgets.publish(.init(scope: scope, watching: films, upcoming: nil, language: "en"), appModel: app)
        let saved = try XCTUnwrap(store.loadCurrent())
        XCTAssertEqual(saved.watching.map(\.title), films.map(\.title))
        XCTAssertTrue(saved.watching.allSatisfy { $0.artwork != nil })
    }

    func testWidgetPublishesAdmittedProfileDespiteUnrelatedPINsAndRevokesForActivePIN() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = HomeWidgetStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try makeApp(homeWidgetStore: store)
        let profile = app.profiles.activeProfile
        let binding = PlexHomeUserBinding(homeUserID: "other", name: "Other", requiresPIN: true)
        app.profiles.update(profile.settingHomeUserBinding(binding, forPlexAccount: "inactive-plex"))
        app.profiles.setParentalPIN(try XCTUnwrap(ParentalPIN.make(pin: "1234", iterations: 1)))
        let scope = try XCTUnwrap(app.homeWidgetScope)
        app.homeWidgets.authorize(scope)
        let film = MediaItem(id: "film", title: "From my library", kind: .movie, sourceAccountID: "jellyfin")
        await app.homeWidgets.publish(.init(scope: scope, watching: [film], upcoming: nil, language: "en"), appModel: app)
        let before = try XCTUnwrap(store.loadCurrent())
        let picker = ShelfProvider(shelf: .watching)
        XCTAssertEqual(picker.entry(snapshot: before, now: .now, family: .systemMedium).items.first?.title, film.title)

        app.profiles.update(profile.settingHomeUserBinding(binding, forPlexAccount: "plex"))
        XCTAssertNil(app.homeWidgetScope)
        app.homeWidgets.authorize(app.homeWidgetScope)
        XCTAssertTrue(picker.entry(snapshot: store.loadCurrent(), now: .now, family: .systemMedium).items.isEmpty)
    }

    func testEnablingTrackerHistoryRevokesPublishedServerWidgetCards() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = HomeWidgetStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try makeApp(homeWidgetStore: store)
        let playback = app.settings.playback
        let previous = playback.settings.trackerOnlyWatchHistory
        defer { playback.settings.trackerOnlyWatchHistory = previous }
        playback.settings.trackerOnlyWatchHistory = false
        let serverScope = try XCTUnwrap(app.homeWidgetScope)
        app.homeWidgets.authorize(serverScope)
        let film = MediaItem(id: "film", title: "Server resume", kind: .movie, sourceAccountID: "jellyfin")
        let input = PlozziOSHomeWidgetPublisher.Input(scope: serverScope, watching: [film], upcoming: nil, language: "en")
        await app.homeWidgets.publish(input, appModel: app)
        XCTAssertEqual(store.loadCurrent()?.watching.first?.title, film.title)
        playback.settings.trackerOnlyWatchHistory = true
        XCTAssertNotEqual(app.homeWidgetScope, serverScope)
        app.homeWidgets.authorize(app.homeWidgetScope)
        await app.homeWidgets.publish(input, appModel: app)
        XCTAssertNil(store.loadCurrent())
    }

    func testWidgetWithholdsHistoryWhileLeavingAKidsProfileNeedsParentalApproval() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = try makeApp(homeWidgetStore: HomeWidgetStore(directory: directory))
        let adult = app.profiles.activeProfile
        let kid = app.profiles.add(name: "Kids", activeAccountIDs: ["jellyfin"], isAwaitingSetup: false, isKidsProfile: true)
        app.profiles.setParentalPIN(try XCTUnwrap(ParentalPIN.make(pin: "1234", iterations: 1)))
        app.profiles.select(kid.id)
        app.accountsProviders.reloadAccounts()
        XCTAssertNotNil(app.homeWidgetScope)
        app.selectProfile(adult.id)
        XCTAssertNotNil(app.parentalSwitch)
        XCTAssertNil(app.homeWidgetScope)
    }

    func testWidgetPublisherReplacesCatalogOnlyReleaseAndRevokesItWhenSpoilerPolicyChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = HomeWidgetStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try makeApp(homeWidgetStore: store)
        let scope = try XCTUnwrap(app.homeWidgetScope)
        app.homeWidgets.authorize(scope)
        let announced = MediaItem(id: "announcement", title: "Winter Tide", kind: .movie,
                                  locallyValidatedPlayableSource: false)
        let release = UpcomingRelease(id: "winter", titleKey: "winter", item: announced,
                                      date: .now.addingTimeInterval(86_400), datePrecision: .dateOnly,
                                      kind: .digital, interests: [.watchlist])
        await app.homeWidgets.publish(.init(scope: scope, watching: [], upcoming: [release], language: "en"), appModel: app)
        let snapshot = try XCTUnwrap(store.loadCurrent())
        let entry = try XCTUnwrap(ShelfProvider(shelf: .upcoming)
            .timeline(snapshot: snapshot, now: .now, family: .systemMedium).entries.first?.items.first)
        let tap = try XCTUnwrap(entry.link)
        XCTAssertEqual(snapshot.route(for: tap, authorizedScope: app.homeWidgetScope),
                       .upcoming(PlozziOSHomeWidgetCards.upcomingID(release)))
        XCTAssertNil(snapshot.upcoming.first?.destination)
        await app.homeWidgets.publish(.init(scope: scope, watching: nil, upcoming: [], language: "en"), appModel: app)
        XCTAssertEqual(store.loadCurrent()?.upcoming, [])
        XCTAssertNil(store.loadCurrent()?.route(for: tap, authorizedScope: scope))

        let original = app.settings.spoilers.settings
        defer { app.settings.spoilers.settings = original }
        app.settings.spoilers.settings.isEnabled.toggle()
        XCTAssertNotEqual(scope, app.homeWidgetScope)
        app.homeWidgets.authorize(app.homeWidgetScope)
        XCTAssertNil(store.loadCurrent())
        XCTAssertNil(snapshot.route(for: tap, authorizedScope: app.homeWidgetScope))
    }

    func testWidgetTapRequiresItsPublishingViewerAndOpensAuthorizedDetail() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = HomeWidgetStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try makeApp(homeWidgetStore: store)
        let scope = try XCTUnwrap(app.homeWidgetScope)
        let account = try XCTUnwrap(app.accountsProviders.resolvedActiveAccounts.first { $0.account.id == "plex" })
        let url = try XCTUnwrap(MediaDeepLink.itemURL(accountID: account.account.mediaLinkSourceID, itemID: "4242"))
        let tap = try XCTUnwrap(HomeWidgetStore.link(scope: scope, cardID: "watching-film"))
        let card = HomeWidgetCard(id: "watching-film", title: "Lighthouse", destination: url)
        app.homeWidgets.authorize(scope)
        let old = HomeWidgetSnapshot(scope: scope, updatedAt: .now, watching: [card], upcoming: [])
        XCTAssertTrue(try store.install(store.stage(old), scope: scope))
        let fresh = try XCTUnwrap(store.loadCurrent())
        XCTAssertEqual(fresh.route(for: tap, authorizedScope: app.homeWidgetScope), .watching(url))
        try await assertLinkShowsDetail(XCTUnwrap(MediaDeepLink.parse(url)), app: app, expectedTitle: "Lighthouse")

        let pending = try store.stage(old)
        defer { try? FileManager.default.removeItem(at: pending) }
        app.homeWidgets.authorize(nil)
        XCTAssertNil(store.loadCurrent())
        XCTAssertFalse(try store.install(pending, scope: scope))
        XCTAssertNil(fresh.route(for: tap, authorizedScope: nil))
        XCTAssertNil(fresh.route(for: tap, authorizedScope: "different-viewer"))
        XCTAssertNil(fresh.route(for: tap, authorizedScope: scope, now: fresh.expiresAt))
    }

    func testItemLinkWaitsForAdmissionThenShowsTheChosenServersDetail() async throws {
        let fixture = LibraryNavigationFixture()
        let app = try makeApp(fixture: fixture)
        let accounts = app.accountsProviders.resolvedActiveAccounts.map(\.account)
        let owner = try XCTUnwrap(accounts.first { $0.id == "plex" })
        let url = try XCTUnwrap(MediaDeepLink.itemURL(accountID: owner.mediaLinkSourceID, itemID: "4242"))
        try await assertLinkShowsDetail(XCTUnwrap(MediaDeepLink.parse(url)), app: app, expectedTitle: "Lighthouse")
    }

    func testTMDBEpisodeLinkOpensEpisodeAsTheSubjectWithoutLeavingSearch() async throws {
        let app = try makeApp(fixture: .init(hasLinkedShow: true))
        let url = try XCTUnwrap(URL(string: "plozz://tmdb/tv/42-2-3"))
        try await assertLinkShowsDetail(XCTUnwrap(MediaDeepLink.parse(url)), app: app, expectedTitle: "Moonrise")
    }

    func testSpokenSearchOpensSearchAndSubmitsToTheCurrentLibrary() async throws {
        let fixture = LibraryNavigationFixture()
        let app = try makeApp(fixture: fixture)
        let voice = SiriMediaSession.shared
        let previousSource = voice.source
        voice.source = app
        defer { voice.source = previousSource }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let host = UIHostingController(rootView: makeShell(app: app)
            .environment(app).environment(app.settings.playback).environment(app.settings.homeVisibility)
            .environment(app.settings.navigation).environment(PlozziOSSidebarGeometryModel())
            .environment(HeroTrailerController()).environment(\.themePalette, .dark)
            .environment(\.scenePhase, .active)
            .environment(\.locale, Locale(identifier: "en")))
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await waitUntil(window: window, timeout: .seconds(15)) { self.tabController(in: host)?.delegate != nil }
        let searched = expectation(description: "Dictated query reached the selected profile's provider")
        await fixture.observeSearch(searched)
        try voice.openSpokenSearch("  Lighthouse 2026  ")
        await fulfillment(of: [searched], timeout: 8)
        let tabs = try XCTUnwrap(tabController(in: host))
        XCTAssertEqual(tabs.selectedTab?.title ?? tabs.selectedViewController?.tabBarItem.title, "Search")
        XCTAssertNil(voice.search)
    }

    func testSpokenSeasonReviewResolvesTheShowBeforeCheckingSeerr() async throws {
        let app = try makeApp(fixture: .init(hasLinkedShow: true))
        try await assertLinkShowsDetail(.spokenTitle("Night Sky", action: .reviewMissingSeasons), app: app,
                                       expectedTitle: "Connect Seerr in Settings")
    }

    func testClosingSiriPlayerReturnsToTitleDetailWithoutReplaying() async throws {
        let fixture = LibraryNavigationFixture()
        let app = try makeApp(fixture: fixture)
        try await assertLinkShowsDetail(.spokenTitle("Lighthouse 2026", action: .play), app: app,
                                       expectedTitle: "Lighthouse", closePlayer: { player in
            let replay = self.expectation(description: "Siri lookup repeated after closing player")
            replay.isInverted = true
            await fixture.observeSearch(replay)
            player.orientation.close()
            await self.fulfillment(of: [replay], timeout: 1.5)
        })
    }

    private func assertLinkShowsDetail(
        _ link: MediaDeepLink, app: PlozziOSAppModel, expectedTitle: String,
        closePlayer: ((PlozziOSOrientationHostingController) async -> Void)? = nil
    ) async throws {
        var inbox = PlozziOSMediaLinkInbox()
        let cold = PlozziOSMediaLinkInbox.Context(viewer: "viewer", scope: nil, ready: false)
        inbox.receive(link, context: cold)
        XCTAssertNil(inbox.take(in: cold))
        let scope = PlozziOSMediaLinkRequest.Scope(
            authorization: app.accountsProviders.liveTVAuthorizationID, identity: app.navigationLibrariesScopeKey, hiddenLibraries: []
        )
        let request = try XCTUnwrap(inbox.take(in: .init(viewer: "viewer", scope: scope, ready: true)))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let route = HostedMediaLink()
        let host = UIHostingController(rootView:
            PlozziOSTabShell(
                appModel: app, homeViewModelBox: LazyViewState<HomeViewModel>(), onAddServer: {},
                showingSettings: .constant(false), showingProfileSwitcher: .constant(false),
                deferredPairingURL: .constant(nil), presentedMediaLink: Binding(get: { route.request }, set: { route.request = $0 }),
                mediaLinkIsCurrent: { route.request?.id == $0.id }, systemColorScheme: .dark
            )
                .environment(app)
                .environment(app.settings.playback)
                .environment(app.settings.homeVisibility)
                .environment(app.settings.navigation)
                .environment(PlozziOSSidebarGeometryModel())
                .environment(HeroTrailerController())
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en"))
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await waitUntil(window: window, timeout: .seconds(25)) { self.tabController(in: host)?.delegate != nil }
        let tabs = try XCTUnwrap(tabController(in: host))
        if let search = tabs.tabs.first(where: { $0.title == "Search" }) {
            let previous = tabs.selectedTab
            XCTAssertNotEqual(tabs.delegate?.tabBarController?(tabs, shouldSelectTab: search), false)
            tabs.selectedTab = search
            tabs.delegate?.tabBarController?(tabs, didSelectTab: search, previousTab: previous)
        } else {
            let search = try XCTUnwrap(tabs.viewControllers?.first { $0.tabBarItem.title == "Search" })
            XCTAssertNotEqual(tabs.delegate?.tabBarController?(tabs, shouldSelect: search), false)
            tabs.selectedViewController = search
            tabs.delegate?.tabBarController?(tabs, didSelect: search)
        }
        XCTAssertEqual(tabs.selectedTab?.title ?? tabs.selectedViewController?.tabBarItem.title, "Search")
        route.request = request
        try await waitUntil(window: window, timeout: .seconds(25)) { host.presentedViewController?.viewIfLoaded?.window != nil }
        let destination = try XCTUnwrap(host.presentedViewController)
        if let closePlayer {
            try await waitUntil(window: window, timeout: .seconds(15)) {
                destination.presentedViewController is PlozziOSOrientationHostingController
            }
            let player = try XCTUnwrap(destination.presentedViewController as? PlozziOSOrientationHostingController)
            await closePlayer(player)
            try await waitUntil(window: window) { destination.presentedViewController == nil }
            XCTAssertIdentical(route.request, request)
            XCTAssertIdentical(host.presentedViewController, destination)
        }
        let cover = try XCTUnwrap(destination.viewIfLoaded)
        let deadline = ContinuousClock.now + .seconds(12)
        var visibleText: [String] = []
        repeat {
            try await Task.sleep(for: .milliseconds(50))
            cover.layoutIfNeeded()
            let capture = UIGraphicsImageRenderer(bounds: cover.bounds).image { _ in
                cover.drawHierarchy(in: cover.bounds, afterScreenUpdates: true)
            }
            let text = VNRecognizeTextRequest()
            try VNImageRequestHandler(cgImage: XCTUnwrap(capture.cgImage)).perform([text])
            visibleText = text.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
            if visibleText.contains(where: { $0.localizedCaseInsensitiveContains(expectedTitle) }) {
                let evidence = XCTAttachment(image: capture)
                evidence.name = "media-link-selected-source-detail"
                evidence.lifetime = .keepAlways
                add(evidence)
                XCTAssertEqual(tabs.selectedTab?.title ?? tabs.selectedViewController?.tabBarItem.title, "Search")
                return
            }
        } while ContinuousClock.now < deadline
        XCTFail("The linked detail did not show \(expectedTitle). Visible text: \(visibleText)")
    }

    func testPendingFileLinkRejectsChangedViewer() throws {
        let url = try XCTUnwrap(MediaDeepLink.itemURL(accountID: "stable-local-b", itemID: "edition", versionID: "file"))
        let viewer = PlozziOSMediaLinkRequest.Scope(authorization: "first", identity: "user", hiddenLibraries: [])
        var inbox = PlozziOSMediaLinkInbox()
        inbox.receive(try XCTUnwrap(MediaDeepLink.parse(url)), context: .init(viewer: "user", scope: viewer, ready: false))
        XCTAssertNil(inbox.take(in: .init(viewer: "user", scope: viewer, ready: false)))
        XCTAssertNil(inbox.take(in: .init(viewer: "user", scope: .init(authorization: "new", identity: "user", hiddenLibraries: []), ready: true)))
        XCTAssertNil(inbox.take(in: .init(viewer: "user", scope: viewer, ready: true)))
    }

    func testMediaLinkEpisodeCanInheritOnlyItsOwnParentsVisibleLibrary() {
        let show = MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: "a", libraryID: "allowed")
        var episode = MediaItem(id: "episode", title: "Episode", kind: .episode, seriesID: "show", sourceAccountID: "a")
        let scope = LibraryMatchScope(accountIDs: ["a", "b"], disabledKeys: ["a:hidden"])
        XCTAssertTrue(scope.allowsPlaybackTarget(episode, for: show))
        episode.libraryID = "hidden"
        XCTAssertFalse(scope.allowsPlaybackTarget(episode, for: show))
        episode.libraryID = nil
        episode.seriesID = "other"
        XCTAssertFalse(scope.allowsPlaybackTarget(episode, for: show))
        episode.libraryID = "allowed"
        XCTAssertFalse(scope.allowsPlaybackTarget(episode, for: show))
        episode.seriesID = "show"
        episode.sourceAccountID = "b"
        XCTAssertFalse(scope.allowsPlaybackTarget(episode, for: show))
    }

    func testUpcomingVisibilityFollowsActiveProfileAndAllowsExplicitShowWithoutSources() throws {
        let app = try makeApp()
        XCTAssertTrue(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.upcoming))
        let profile = app.profiles.add(name: "Live only", isAwaitingSetup: false)
        app.profiles.setActiveAccountIDs([], for: profile.id)
        app.profiles.select(profile.id)
        app.refreshActiveProfileSettings()
        app.accountsProviders.reloadAccounts()
        XCTAssertFalse(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.upcoming))

        let navigation = app.settings.navigation
        let available = NavigationDestinationDefaults.iOS
        navigation.automaticallyHiddenKeys = NavigationDestinationDefaults.iOSAutomaticallyHiddenKeys(
            available: available, hasUpcomingContent: false
        )
        let sections = navigation.librarySections(available: available)
        let key = NavigationLibraryLayout.upcomingKey
        navigation.applyLibrarySections(
            .init(enabled: sections.enabled + [key], disabled: sections.disabled.filter { $0 != key }),
            available: available
        )
        XCTAssertTrue(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.upcoming))
        app.refreshActiveProfileSettings()
        XCTAssertTrue(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.upcoming))
        app.settings.navigation.resetLibraryLayout()
        XCTAssertFalse(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.upcoming))
    }

    func testNativeNavigationNamesUpdateWithoutChangingDestinations() async throws {
        let app = try makeApp()
        app.settings.navigation.showsWatchlist = true
        let destinations = PlozziOSTabShell.configuredDestinations(appModel: app)
        try await withTabs(app: app) { tabs, window in
            for (key, name) in [
                (NavigationLibraryLayout.homeKey, "Start"),
                (NavigationLibraryLayout.upcomingKey, "Calendar"),
                (NavigationLibraryLayout.downloadsKey, "Offline"),
                (NavigationLibraryLayout.searchKey, "Find"),
                (NavigationLibraryLayout.watchlistKey, "Queue")
            ] {
                app.settings.navigation.renameDestination(key, to: name, homeVisibility: app.settings.homeVisibility)
            }
            try await self.waitUntil(window: window) {
                Set(self.tabTitles(tabs)) == Set(["Start", "Calendar", "Offline", "Find", "Queue"])
            }
            XCTAssertEqual(PlozziOSTabShell.configuredDestinations(appModel: app), destinations)
            app.settings.homeVisibility.setHomeRowName("Saved", for: .global(.watchlist))
            try await self.waitUntil(window: window) { self.tabTitles(tabs).contains("Saved") }
            for key in destinations.map(\.navigationKey) {
                app.settings.navigation.renameDestination(key, to: "", homeVisibility: app.settings.homeVisibility)
            }
            try await self.waitUntil(window: window) {
                Set(self.tabTitles(tabs)) == Set(["Home", "Upcoming", "Downloads", "Search", "Watchlist"])
            }
        }
    }

    func testNewProfileImmediatelyShowsTwentyCachedServersWhileRefreshIsBlocked() async throws {
        let fixture = LibraryNavigationFixture(libraryCount: 6)
        let app = try makeApp(fixture: fixture, extraServers: 18)
        XCTAssertEqual(serverGroups(from: app.accounts).count, 20)
        await app.refreshNavigationLibraries()
        XCTAssertEqual(app.settings.discoveredLibraries.state.value?.count, 120)
        app.settings.homeVisibility.setEnabled(false, for: "jellyfin:library-1")

        let profile = app.profiles.add(name: "Cache viewer", isAwaitingSetup: true)
        app.profiles.select(profile.id)
        app.profiles.setActiveAccountIDs(app.accounts.map(\.id), for: profile.id)
        app.refreshActiveProfileSettings()
        app.accountsProviders.reloadAccounts()
        XCTAssertTrue(app.settings.homeVisibility.isEnabled("jellyfin:library-1"),
                      "The cache shares inventories, never another profile's choices.")
        let started = expectation(description: "Background discovery reached a server")
        await fixture.pauseAll(started: started)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.overrideUserInterfaceStyle = .dark
        let host = UIHostingController(rootView:
            PlozziOSProfileSetupView(appModel: app, onDone: {})
                .environment(\.themePalette, .dark)
                .environment(\.colorScheme, .dark)
                .environment(\.locale, Locale(identifier: "en"))
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        func descendants<T: UIView>(_ root: UIView, of type: T.Type) -> [T] {
            (root as? T).map { [$0] } ?? root.subviews.flatMap { descendants($0, of: type) }
        }
        func visibleText(_ name: String) throws -> [String] {
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        }
        do {
            await fulfillment(of: [started], timeout: 5)
            try await waitUntil(window: window) { !descendants(host.view, of: UISwitch.self).isEmpty }
            XCTAssertEqual(app.settings.discoveredLibraries.state.value?.count, 120)
            XCTAssertTrue(app.settings.discoveredLibraries.refreshingAccountIDs.isEmpty)
            let top = try visibleText("Twenty cached servers before any live response")
            XCTAssertTrue(top.contains { $0.contains("Cache viewer") })
            XCTAssertFalse(top.contains { $0.contains("Loading libraries") || $0.contains("Pick the servers") })
            XCTAssertFalse(top.contains { $0.contains("Saved for profile") })
            for enabled in [false, true, false, true] {
                let control = try XCTUnwrap(descendants(host.view, of: UISwitch.self).min {
                    $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY
                })
                control.setOn(enabled, animated: false)
                control.sendActions(for: .valueChanged)
                XCTAssertEqual(app.activeAccountIDs(for: profile.id).count, enabled ? 20 : 19)
                try await waitUntil(window: window) {
                    app.settings.discoveredLibraries.state.value?.count == (enabled ? 120 : 114)
                }
                XCTAssertTrue(app.settings.discoveredLibraries.refreshingAccountIDs.isEmpty)
            }
            let scroll = try XCTUnwrap(descendants(host.view, of: UIScrollView.self).first)
            scroll.setContentOffset(CGPoint(x: 0, y: 650), animated: false)
            try await Task.sleep(for: .milliseconds(150))
            window.layoutIfNeeded()
            let scrolled = try visibleText("Profile context scrolls away with the libraries")
            XCTAssertFalse(scrolled.contains { $0.contains("Saved for") || $0.contains("Pick the servers") })
            XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
        } catch {
            await fixture.resumeAll()
            throw error
        }
        await fixture.resumeAll()
    }

    func testRestoredTunerRevealsLiveTVOnlyForActiveMembershipAndRespectsHide() throws {
        let app = try makeApp()
        let profile = app.profiles.activeProfileID
        let enrollment = LiveTVServerEnrollmentSuppressionStore(profileID: profile, namespace: app.profiles.activeNamespace)
        defer {
            for key in UserDefaults.standard.dictionaryRepresentation().keys where key.contains(profile) {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        let original = app.settings.navigation.libraryLayout
        func hasTab() -> Bool { PlozziOSTabShell.configuredDestinations(appModel: app).contains(.liveTV) }
        app.profiles.setActiveAccountIDs(["plex"], for: profile)
        try enrollment.setSuppressed(false, accountID: "jellyfin", fromSync: true)
        app.accountsProviders.reloadAccounts()
        XCTAssertFalse(hasTab())
        app.profiles.setActiveAccountIDs(["plex", "jellyfin"], for: profile)
        app.accountsProviders.reloadAccounts()
        XCTAssertTrue(hasTab())
        XCTAssertEqual(app.settings.navigation.libraryLayout, original)
        app.settings.navigation.showsLiveTV = false
        app.accountsProviders.reloadAccounts()
        XCTAssertFalse(hasTab())
    }

    func testSuccessfulLiveTVSetupRevealsTabOnlyForCurrentProfile() throws {
        let app = try makeApp()
        let originalProfile = app.profiles.activeProfileID
        let order = app.settings.navigation.libraryLayout.order
        XCTAssertFalse(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.liveTV))

        XCTAssertTrue(app.recordSuccessfulIPTVSetup())

        XCTAssertTrue(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.liveTV))
        XCTAssertEqual(app.settings.navigation.libraryLayout.order, order)
        let other = app.profiles.add(name: "Other", isAwaitingSetup: false)
        app.profiles.select(other.id)
        app.refreshActiveProfileSettings()
        XCTAssertFalse(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.liveTV))
        app.profiles.select(originalProfile)
        app.refreshActiveProfileSettings()
        XCTAssertTrue(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.liveTV))
        app.settings.navigation.showsLiveTV = false
        app.refreshActiveProfileSettings()
        XCTAssertFalse(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.liveTV))
    }

    func testDefaultVideoTabsRemainUnchangedAfterDiscoveryOnPhoneAndTablet() async throws {
        let app = try makeApp()
        let expected: [PlozziOSDestination] = [.home, .upcoming, .downloads, .search]
        XCTAssertEqual(PlozziOSTabShell.configuredDestinations(appModel: app), expected)
        await app.refreshNavigationLibraries()
        app.settings.navigation.hasWatchlistItems = true
        XCTAssertEqual(PlozziOSTabShell.configuredDestinations(appModel: app), expected)
        try await withTabs(app: app) { tabs, window in
            try await waitUntil(window: window) { self.tabTitles(tabs).count == expected.count }
            XCTAssertEqual(self.tabTitles(tabs), ["Home", "Upcoming", "Downloads", "Search"])
            XCTAssertFalse(tabs.tabBar.items?.contains { $0.title == "More" } ?? false)
        }
    }

    func testAllLibrariesUsesBothProvidersAndHonorsContentVisibility() async throws {
        let fixture = LibraryNavigationFixture()
        let app = try makeApp(fixture: fixture)
        await app.refreshNavigationLibraries()
        showLibraryShortcuts(in: app)
        XCTAssertTrue(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.allLibraries))
        let provider = try XCTUnwrap(resolveAllLibrariesBrowse(
            libraries: app.visibleNavigationLibraries,
            in: app.accountsProviders.homeAccounts,
            identitySources: { _ in [] }
        ) as? AggregatedLibraryProvider)
        XCTAssertEqual(Set(provider.sources.map(\.accountID)), ["plex", "jellyfin"])
        XCTAssertEqual(Set(provider.sources.compactMap(\.kind)), [.movie, .series])
        _ = try await provider.items(
            in: AllLibrariesBrowse.containerID, kind: .unknown,
            page: .init(startIndex: 0, limit: 20)
        )
        let requests = await fixture.browseRequests
        XCTAssertTrue(requests.contains("plex:library"))
        XCTAssertTrue(requests.contains("jellyfin:library"))

        app.settings.homeVisibility.setEnabled(false, for: "plex:library")
        XCTAssertFalse(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.allLibraries))
        let filtered = try XCTUnwrap(resolveAllLibrariesBrowse(
            libraries: app.visibleNavigationLibraries,
            in: app.accountsProviders.homeAccounts,
            identitySources: { _ in [] }
        ) as? AggregatedLibraryProvider)
        XCTAssertEqual(filtered.sources.map(\.accountID), ["jellyfin"])
        XCTAssertNil(resolveAllLibrariesBrowse(
            libraries: app.visibleNavigationLibraries, in: [], identitySources: { _ in [] }
        ))
    }

    func testAllLibrariesCanBeHiddenReorderedAndRestoredPerProfile() async throws {
        let app = try makeApp()
        await app.refreshNavigationLibraries()
        let key = NavigationLibraryLayout.allLibrariesKey
        let available = NavigationDestinationDefaults.iOS(visibleLibraries: app.visibleNavigationLibraries)
        app.settings.navigation.applyLibrarySections(
            .init(enabled: [key], disabled: available.filter { $0 != key }), available: available,
            automaticallyHiddenKeys: NavigationDestinationDefaults.iOSAutomaticallyHiddenKeys(available: available)
        )
        XCTAssertEqual(PlozziOSTabShell.configuredDestinations(appModel: app), [.allLibraries])
        let originalProfile = app.profiles.activeProfileID
        let next = app.profiles.add(name: "No libraries", isAwaitingSetup: false)
        app.profiles.select(next.id)
        app.refreshActiveProfileSettings()
        app.profiles.setActiveAccountIDs([], for: next.id)
        app.accountsProviders.reloadAccounts()
        XCTAssertFalse(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.allLibraries))
        app.profiles.select(originalProfile)
        app.refreshActiveProfileSettings()
        app.accountsProviders.reloadAccounts()
        await app.refreshNavigationLibraries()
        XCTAssertEqual(PlozziOSTabShell.configuredDestinations(appModel: app), [.allLibraries])
        app.settings.navigation.applyLibrarySections(
            .init(enabled: [NavigationLibraryLayout.homeKey],
                  disabled: available.filter { $0 != NavigationLibraryLayout.homeKey }), available: available,
            automaticallyHiddenKeys: NavigationDestinationDefaults.iOSAutomaticallyHiddenKeys(available: available)
        )
        XCTAssertFalse(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.allLibraries))
    }

    func testAllLibrariesNativeTabLoadsBothLibraries() async throws {
        let fixture = LibraryNavigationFixture()
        let app = try makeApp(fixture: fixture)
        await app.refreshNavigationLibraries()
        let available = NavigationDestinationDefaults.iOS(visibleLibraries: app.visibleNavigationLibraries)
        app.settings.navigation.applyLibrarySections(
            .init(enabled: [NavigationLibraryLayout.homeKey, NavigationLibraryLayout.allLibrariesKey],
                  disabled: available.filter {
                      ![NavigationLibraryLayout.homeKey, NavigationLibraryLayout.allLibrariesKey].contains($0)
                  }), available: available,
            automaticallyHiddenKeys: NavigationDestinationDefaults.iOSAutomaticallyHiddenKeys(available: available)
        )
        try await withTabs(app: app) { tabs, window in
            try await waitUntil(window: window) { self.tabTitles(tabs).contains("All Libraries") }
            await fixture.clearBrowseRequests()
            if let tab = tabs.tabs.first(where: { $0.title == "All Libraries" }) {
                tabs.selectedTab = tab
            } else {
                tabs.selectedViewController = try XCTUnwrap(
                    tabs.viewControllers?.first { $0.tabBarItem.title == "All Libraries" }
                )
            }
            let deadline = ContinuousClock.now + .seconds(5)
            while await fixture.browseRequests.count < 2, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            let requests = await fixture.browseRequests
            XCTAssertTrue(requests.contains("plex:library"))
            XCTAssertTrue(requests.contains("jellyfin:library"))
        }
    }

    func testLibraryIconsMatchTVNavigationAndServerNamesUseSubtitles() async throws {
        let app = try makeApp()
        await app.refreshNavigationLibraries()
        let shell = makeShell(app: app)
        let libraries = app.visibleNavigationLibraries
        XCTAssertEqual(libraries.count, 2)
        let rows = NavigationLibrariesDetailView.rowsByKey(visible: libraries)
        for library in libraries {
            let symbol = library.library.navigationSymbolName
            XCTAssertEqual(shell.destinationSystemImage(.library(library.key)), symbol)
            XCTAssertNotNil(UIImage(systemName: symbol))
            let row = try XCTUnwrap(rows[library.key])
            XCTAssertEqual(row.title, library.library.displayName)
            XCTAssertEqual(row.symbolName, symbol)
            XCTAssertNil(row.detail, "Server names must not compete with the drag handle.")
            XCTAssertEqual(row.subtitle, Text(verbatim: library.serverName))
            XCTAssertEqual(row.providerKind, library.providerKind)
            XCTAssertTrue(row.providerMarkInSubtitle)
        }
        XCTAssertEqual(shell.destinationSystemImage(.home), "house")
        XCTAssertEqual(shell.destinationSystemImage(.search), "magnifyingglass")
    }

    func testSameNamedLibrariesKeepShortSeparateNativeTabs() async throws {
        let app = try makeApp(usesDuplicateLibraryNames: true)
        await app.refreshNavigationLibraries()
        showLibraryShortcuts(in: app)
        try await withTabs(app: app) { tabs, window in
            try await waitUntil(window: window) {
                self.tabTitles(tabs).filter { $0 == "Videos" }.count == 2
            }
            let titles = tabTitles(tabs)
            XCTAssertEqual(titles.filter { $0 == "Videos" }.count, 2, "\(titles)")
            XCTAssertFalse(titles.contains { $0.contains(" · ") }, "\(titles)")
            let destinations = PlozziOSTabShell.configuredDestinations(appModel: app)
            XCTAssertTrue(destinations.contains(.library("plex:library")))
            XCTAssertTrue(destinations.contains(.library("jellyfin:library")))
        }
    }

    func testArrangementRendersServerBelowLibraryOnPhoneAndTablet() async throws {
        let library = AggregatedLibrary(
            accountID: "plex", accountName: "Viewer", serverName: "Brandoland", providerKind: .plex,
            library: MediaLibrary(id: "movies", title: "Movies", kind: .movie)
        )
        let rows = NavigationLibrariesDetailView.rowsByKey(visible: [library])
        let row = try XCTUnwrap(rows[library.key])
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        window.backgroundColor = .black
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for (width, typeSize) in [
            (CGFloat(390), DynamicTypeSize.large), (390, .accessibility1), (834, .large)
        ] {
            window.frame = CGRect(x: 0, y: 0, width: width, height: 844)
            let host = UIHostingController(rootView:
                ScrollView {
                    LiftableReorderList(
                        sections: .init(enabled: [library.key], disabled: []),
                        disabledSectionTitle: "Hidden", disabledPlaceholder: "Hidden items",
                        isLifting: .constant(false), row: { _ in row }, onChange: { _ in }
                    )
                    .padding(24)
                }
                .background(Color.black)
                .environment(\.themePalette, .dark)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, typeSize)
                .environment(\.locale, Locale(identifier: "en"))
            )
            window.rootViewController = host
            window.makeKeyAndVisible()
            let deadline = ContinuousClock.now + .seconds(5)
            var titleBounds: CGRect?
            var serverBounds: CGRect?
            var image: UIImage?
            repeat {
                window.layoutIfNeeded()
                let capture = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
                }
                image = capture
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["en-US"]
                try VNImageRequestHandler(cgImage: XCTUnwrap(capture.cgImage)).perform([request])
                titleBounds = request.results?.first {
                    $0.topCandidates(1).first?.string.contains("Movies") == true
                }?.boundingBox
                serverBounds = request.results?.first {
                    $0.topCandidates(1).first?.string.contains("Brandoland") == true
                }?.boundingBox
                if titleBounds != nil && serverBounds != nil { break }
                try await Task.sleep(for: .milliseconds(50))
            } while ContinuousClock.now < deadline
            let attachment = XCTAttachment(image: try XCTUnwrap(image))
            attachment.name = "navigation-arrangement-\(Int(width))-\(typeSize)"
            attachment.lifetime = .keepAlways
            add(attachment)
            let title = try XCTUnwrap(titleBounds)
            let server = try XCTUnwrap(serverBounds)
            XCTAssertLessThan(server.maxY, title.minY, "The server belongs on a separate line below the library.")
            XCTAssertLessThan(server.minX - title.minX, 0.12, "The source stays beside its provider, not the drag handle.")
        }
    }

    func testExplicitlyShownLibrariesAppearInNativePhoneAndTabletNavigation() async throws {
        let app = try makeApp()
        await app.refreshNavigationLibraries()
        showLibraryShortcuts(in: app)
        try await withTabs(app: app) { tabs, window in
            try await waitUntil(window: window) {
                app.settings.navigation.contentLibraries.count == 2
            }
            try await waitUntil(window: window) {
                Set(self.tabTitles(tabs)).isSuperset(of: ["Plex Movies", "Jellyfin Shows"])
            }
            XCTAssertTrue(tabTitles(tabs).contains("Plex Movies"), "\(tabTitles(tabs))")
            XCTAssertTrue(tabTitles(tabs).contains("Jellyfin Shows"), "\(tabTitles(tabs))")
        }
    }

    func testLibraryTabBrowsesItsOwningProvider() async throws {
        let fixture = LibraryNavigationFixture()
        let app = try makeApp(fixture: fixture)
        await app.refreshNavigationLibraries()
        let available = NavigationDestinationDefaults.iOS(visibleLibraries: app.visibleNavigationLibraries)
        let enabled = [NavigationLibraryLayout.downloadsKey, "plex:library", "jellyfin:library"]
        app.settings.navigation.applyLibrarySections(
            .init(enabled: enabled, disabled: available.filter { !enabled.contains($0) }),
            available: available,
            automaticallyHiddenKeys: NavigationDestinationDefaults.iOSAutomaticallyHiddenKeys(available: available)
        )
        try await withTabs(app: app, upcomingFeedLoader: { _ in .init() }) { tabs, window in
            try await waitUntil(window: window) { self.tabTitles(tabs).contains("Plex Movies") }
            await fixture.clearBrowseRequests()
            if let libraryTab = tabs.tabs.first(where: { $0.title == "Plex Movies" }) {
                tabs.selectedTab = libraryTab
            } else {
                tabs.selectedViewController = try XCTUnwrap(
                    tabs.viewControllers?.first { $0.tabBarItem.title == "Plex Movies" }
                )
            }
            let deadline = ContinuousClock.now + .seconds(5)
            while await !fixture.browseRequests.contains("plex:library"), ContinuousClock.now < deadline {
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            let requests = await fixture.browseRequests
            XCTAssertTrue(requests.contains("plex:library"), "\(requests)")
            XCTAssertFalse(requests.contains("jellyfin:library"), "\(requests)")
        }
    }

    func testNativeOverflowRetainsEveryLibrary() async throws {
        let fixture = LibraryNavigationFixture(libraryCount: 10)
        let app = try makeApp(fixture: fixture)
        await app.refreshNavigationLibraries()
        showLibraryShortcuts(in: app)
        try await withTabs(app: app) { tabs, window in
            try await waitUntil(window: window) {
                self.tabTitles(tabs).filter { $0.hasPrefix("Plex Movies") || $0.hasPrefix("Jellyfin Shows") }.count == 20
            }
            XCTAssertEqual(Set(tabTitles(tabs)).count, tabTitles(tabs).count)
            XCTAssertTrue(tabTitles(tabs).contains("Plex Movies 10"), "\(tabTitles(tabs))")
            XCTAssertTrue(tabTitles(tabs).contains("Jellyfin Shows 10"), "\(tabTitles(tabs))")
        }
    }

    func testSettingsRecoveryUpdatesNavigationWithoutErasingHides() async throws {
        let fixture = LibraryNavigationFixture()
        await fixture.setFailure(.serverUnreachable)
        let app = try makeApp(fixture: fixture)
        let initial = await app.refreshNavigationLibraries()
        XCTAssertTrue(initial)
        XCTAssertEqual(app.settings.discoveredLibraries.unreachableAccountIDs, ["plex"])
        XCTAssertFalse(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.library("plex:library")))

        await fixture.setFailure(nil)
        let recovered = await app.refreshNavigationLibraries()
        XCTAssertTrue(recovered)
        XCTAssertEqual(app.settings.discoveredLibraries.state.value, app.settings.navigation.contentLibraries)
        XCTAssertEqual(PlozziOSTabShell.configuredDestinations(appModel: app), [.home, .upcoming, .downloads, .search])
        showLibraryShortcuts(in: app)
        XCTAssertTrue(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.library("plex:library")))
        let navigation = app.settings.navigation
        let keys = NavigationDestinationDefaults.iOS(visibleLibraries: app.visibleNavigationLibraries)
        let sections = navigation.librarySections(available: keys)
        navigation.applyLibrarySections(
            .init(enabled: sections.enabled.filter { $0 != "plex:library" }, disabled: sections.disabled + ["plex:library"]),
            available: keys
        )
        let layout = navigation.libraryLayout
        await app.refreshNavigationLibraries()
        XCTAssertEqual(navigation.libraryLayout, layout)
        XCTAssertFalse(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.library("plex:library")))
        XCTAssertTrue(navigation.librarySections(available: keys).disabled.contains("plex:library"))
    }

    func testDisabledAndExcludedLibrariesNeverBecomeDestinations() async throws {
        let app = try makeApp()
        await app.refreshNavigationLibraries()
        showLibraryShortcuts(in: app)
        app.settings.homeVisibility.setEnabled(false, for: "plex:library")
        XCTAssertFalse(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.library("plex:library")))
        app.profiles.setActiveAccountIDs(["plex"], for: app.profiles.activeProfileID)
        app.accountsProviders.reloadAccounts()
        XCTAssertFalse(PlozziOSTabShell.configuredDestinations(appModel: app).contains(.library("jellyfin:library")),
                       "A removed account must disappear before asynchronous discovery completes.")
        let profile = app.profiles.add(name: "Separate", isAwaitingSetup: false)
        app.profiles.select(profile.id)
        app.refreshActiveProfileSettings()
        app.profiles.setActiveAccountIDs([], for: profile.id)
        app.accountsProviders.reloadAccounts()
        XCTAssertTrue(app.visibleNavigationLibraries.isEmpty)
        XCTAssertFalse(app.settings.homeVisibility.visibility.disabledKeys.contains("plex:library"))
    }

    func testProfileChangeRejectsInFlightMobileDiscovery() async throws {
        let fixture = LibraryNavigationFixture()
        let app = try makeApp(fixture: fixture)
        let started = expectation(description: "Plex library request started")
        await fixture.pause(started: started)
        let previousSettings = app.settings
        let task = Task { await app.refreshNavigationLibraries() }
        await fulfillment(of: [started], timeout: 5)
        let next = app.profiles.add(name: "Next", isAwaitingSetup: false)
        app.profiles.select(next.id)
        app.refreshActiveProfileSettings()
        app.profiles.setActiveAccountIDs([], for: next.id)
        app.accountsProviders.reloadAccounts()
        await fixture.resume()
        let published = await task.value
        XCTAssertFalse(published)
        XCTAssertTrue(previousSettings.navigation.contentLibraries.isEmpty)
        XCTAssertTrue(app.settings.navigation.contentLibraries.isEmpty)
        XCTAssertNil(app.settings.discoveredLibraries.state.value)
    }

    func testCancelledSettingsRefreshPreservesPendingMobileDiscovery() async throws {
        let fixture = LibraryNavigationFixture()
        let app = try makeApp(fixture: fixture)
        let started = expectation(description: "Shell library request started")
        await fixture.pause(started: started)
        let shell = Task { await app.refreshNavigationLibraries() }
        await fulfillment(of: [started], timeout: 5)
        let settings = Task { await app.refreshNavigationLibraries() }
        settings.cancel()
        let settingsPublished = await settings.value
        XCTAssertFalse(settingsPublished)
        XCTAssertTrue(app.settings.discoveredLibraries.state.isLoading)
        await fixture.resume()
        let shellPublished = await shell.value
        XCTAssertTrue(shellPublished)
        XCTAssertTrue(app.visibleNavigationLibraries.contains { $0.key == "plex:library" })
        XCTAssertEqual(PlozziOSTabShell.configuredDestinations(appModel: app), [.home, .upcoming, .downloads, .search])
        XCTAssertEqual(app.settings.discoveredLibraries.state.value, app.settings.navigation.contentLibraries)
        XCTAssertTrue(app.settings.discoveredLibraries.refreshingAccountIDs.isEmpty)
    }

    func testLibraryIdentityAndDiagnosticsRemainSeparate() {
        XCTAssertEqual(PlozziOSDestination(rawValue: PlozziOSDestination.allLibraries.rawValue), .allLibraries)
        XCTAssertEqual(PlozziOSDestination.allLibraries.diagnosticCategory, "library")
        let first = PlozziOSDestination.library("plex:library")
        let second = PlozziOSDestination.library("jellyfin:library")
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(PlozziOSDestination(rawValue: first.rawValue), first)
        XCTAssertEqual(first.diagnosticCategory, "library")
        XCTAssertEqual(second.diagnosticCategory, "library")
    }

    private func makeApp(
        fixture: LibraryNavigationFixture = LibraryNavigationFixture(),
        usesDuplicateLibraryNames: Bool = false,
        extraServers: Int = 0,
        homeWidgetStore: HomeWidgetStore? = nil
    ) throws -> PlozziOSAppModel {
        let suite = "LibraryNavigationTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let profiles = ProfileStore(defaults: defaults)
        let app = PlozziOSAppModel(
            appAdmissionStore: AppAdmissionStore(defaults: defaults),
            accountStore: store, profileStore: profiles, homeWidgetStore: homeWidgetStore
        )
        let profile = app.profiles.add(name: "Libraries fixture", isAwaitingSetup: false)
        app.profiles.select(profile.id)
        app.refreshActiveProfileSettings()
        let libraries: [(String, ProviderKind, String, MediaItemKind)] = [
            ("plex", .plex, "Plex Movies", .movie),
            ("jellyfin", .jellyfin, "Jellyfin Shows", .series)
        ] + (0..<extraServers).map { ("extra-\($0)", .jellyfin, "Movies", .movie) }
        for (id, kind, title, mediaKind) in libraries {
            try store.add(Account(
                id: id,
                server: MediaServer(
                    id: id, name: id, baseURL: URL(string: "https://\(id).fixture.invalid")!, provider: kind
                ),
                userID: "viewer", userName: "Viewer", deviceID: "fixture"
            ), token: "fixture")
            app.accountsProviders.registry.register(kind) { context in
                LibraryNavigationProvider(
                    session: context.session,
                    library: MediaLibrary(
                        id: "library", title: usesDuplicateLibraryNames ? "Videos" : title, kind: mediaKind
                    ),
                    fixture: fixture
                )
            }
        }
        app.profiles.setActiveAccountIDs(libraries.map(\.0), for: profile.id)
        app.accountsProviders.tokenResolver = { _ in "fixture" }
        app.accountsProviders.reloadAccounts()
        return app
    }

    private func makeShell(app: PlozziOSAppModel) -> PlozziOSTabShell {
        PlozziOSTabShell(
            appModel: app, homeViewModelBox: LazyViewState<HomeViewModel>(), onAddServer: {},
            showingSettings: .constant(false), showingProfileSwitcher: .constant(false),
            deferredPairingURL: .constant(nil), systemColorScheme: .dark
        )
    }

    private func showLibraryShortcuts(in app: PlozziOSAppModel) {
        let available = NavigationDestinationDefaults.iOS(visibleLibraries: app.visibleNavigationLibraries)
        app.settings.navigation.applyLibrarySections(
            .init(enabled: available, disabled: []), available: available,
            automaticallyHiddenKeys: NavigationDestinationDefaults.iOSAutomaticallyHiddenKeys(available: available)
        )
    }

    private func withTabs(
        app: PlozziOSAppModel,
        upcomingFeedLoader: PlozziOSUpcomingFeedLoader? = nil,
        operation: (UITabBarController, UIWindow) async throws -> Void
    ) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for (width, sizeClass) in [(CGFloat(390), UserInterfaceSizeClass.compact), (834, .regular)] {
            window.frame = CGRect(x: 0, y: 0, width: width, height: 1024)
            let host = UIHostingController(rootView:
                makeShell(app: app)
                .environment(app)
                .environment(\.plozziOSUpcomingFeedLoader, upcomingFeedLoader)
                .environment(app.settings.navigation)
                .environment(app.settings.homeVisibility)
                .environment(HeroTrailerController())
                .environment(PlozziOSSidebarGeometryModel())
                .environment(\.themePalette, .dark)
                .environment(\.horizontalSizeClass, sizeClass)
                .environment(\.locale, Locale(identifier: "en"))
            )
            window.rootViewController = host
            window.makeKeyAndVisible()
            try await waitUntil(window: window) { self.tabController(in: host) != nil }
            let tabs = try XCTUnwrap(tabController(in: host))
            try await operation(tabs, window)
        }
    }

    private func waitUntil(window: UIWindow, timeout: Duration = .seconds(5), condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        repeat {
            window.layoutIfNeeded()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        XCTFail("Expected native library navigation did not appear.")
    }

    private func tabController(in controller: UIViewController) -> UITabBarController? {
        if let tabs = controller as? UITabBarController { return tabs }
        return controller.children.lazy.compactMap { self.tabController(in: $0) }.first
    }

    private func tabTitles(_ tabs: UITabBarController) -> [String] {
        tabs.tabs.isEmpty ? (tabs.viewControllers ?? []).compactMap(\.tabBarItem.title) : tabs.tabs.map(\.title)
    }
}

@MainActor @Observable private final class HostedMediaLink {
    var request: PlozziOSMediaLinkRequest?
}

private struct LibraryNavigationProvider: MediaProvider {
    let session: UserSession
    let library: MediaLibrary
    let fixture: LibraryNavigationFixture
    var kind: ProviderKind { session.server.provider }
    func libraries() async throws -> [MediaLibrary] {
        try await fixture.libraries(accountID: session.server.id, library: library)
    }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem {
        if session.server.id == "jellyfin", fixture.hasLinkedShow, let item = linkedItems.first(where: { $0.id == id }) {
            return item
        }
        guard session.server.id == "plex", id == "4242" else { throw AppError.notFound }
        return MediaItem(id: id, title: "Lighthouse", kind: .movie, productionYear: 2026,
                         allowsTitleBasedMetadataMatching: false, libraryID: library.id)
    }
    private var linkedItems: [MediaItem] {
        [
            MediaItem(id: "show", title: "Night Sky", kind: .series, providerIDs: ["Tmdb": "42"],
                      allowsTitleBasedMetadataMatching: false, libraryID: library.id),
            MediaItem(id: "season", title: "Season 2", kind: .season, seasonNumber: 2, seriesID: "show"),
            MediaItem(id: "episode", title: "Moonrise", kind: .episode, parentTitle: "Night Sky",
                      seasonNumber: 2, episodeNumber: 3, seriesID: "show", seasonID: "season",
                      allowsTitleBasedMetadataMatching: false, libraryID: library.id)
        ]
    }
    func children(of itemID: String) async throws -> [MediaItem] {
        guard session.server.id == "jellyfin", fixture.hasLinkedShow else { return [] }
        return linkedItems.filter { $0.kind == .season ? $0.seriesID == itemID : $0.seasonID == itemID }
    }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        await fixture.recordBrowse(accountID: session.server.id, containerID: containerID)
        if fixture.hasLinkedShow, session.server.id == "jellyfin", containerID == library.id {
            return .init(items: page.startIndex == 0 ? linkedItems.filter { $0.kind == .series } : [],
                         startIndex: page.startIndex, totalCount: 1)
        }
        return .init(items: [], startIndex: 0, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] {
        if query == "Night Sky", fixture.hasLinkedShow, session.server.id == "jellyfin" {
            return linkedItems.filter { $0.kind == .series }
        }
        guard query == "Lighthouse 2026", session.server.id == "plex" else { return [] }
        await fixture.recordSearch()
        return [try await item(id: "4242")]
    }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

private actor LibraryNavigationFixture {
    let libraryCount: Int
    let hasLinkedShow: Bool
    private var failure: AppError?
    private var started: XCTestExpectation?
    private var continuation: CheckedContinuation<Void, Never>?
    private var allPaused = false
    private var allContinuations: [CheckedContinuation<Void, Never>] = []
    private(set) var browseRequests: [String] = []
    private var onSearch: XCTestExpectation?
    func observeSearch(_ expectation: XCTestExpectation) { onSearch = expectation }
    func recordSearch() { onSearch?.fulfill(); onSearch = nil }

    init(libraryCount: Int = 1, hasLinkedShow: Bool = false) {
        self.libraryCount = libraryCount
        self.hasLinkedShow = hasLinkedShow
    }
    func setFailure(_ failure: AppError?) { self.failure = failure }
    func pause(started: XCTestExpectation) { self.started = started }
    func resume() { continuation?.resume(); continuation = nil }
    func pauseAll(started: XCTestExpectation) { allPaused = true; self.started = started }
    func resumeAll() {
        allPaused = false
        for continuation in allContinuations { continuation.resume() }
        allContinuations.removeAll()
    }
    func clearBrowseRequests() { browseRequests.removeAll() }
    func recordBrowse(accountID: String, containerID: String) { browseRequests.append("\(accountID):\(containerID)") }

    func libraries(accountID: String, library: MediaLibrary) async throws -> [MediaLibrary] {
        if allPaused {
            await withCheckedContinuation {
                allContinuations.append($0)
                started?.fulfill()
                started = nil
            }
        }
        if accountID == "plex" {
            if let started {
                self.started = nil
                await withCheckedContinuation {
                    continuation = $0
                    started.fulfill()
                }
            }
            if let failure { throw failure }
        }
        return (1...libraryCount).map { index in
            guard libraryCount > 1 else { return library }
            var next = library
            next.id = "\(library.id)-\(index)"
            next.title = "\(library.title) \(index)"
            return next
        }
    }
}
#endif
