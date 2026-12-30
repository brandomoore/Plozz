import AppKit
import AVFoundation
@testable import CoreModels
import CoreSecureStore
import FeatureAuthCore
import HomeBrowseKit
import Security
import SwiftUI
import Vision
import WidgetKit
import XCTest
@testable import AppShellMac
@testable import EnginePlozzigenMac
@testable import PlozzMac

@MainActor
final class MacMediaLinkPlaybackTests: XCTestCase {
    func testSpokenSearchOpensTheBrowserAndSubmitsTheTerm() async throws {
        let searched = expectation(description: "Search reached the active server")
        searched.assertForOverFulfill = false
        let session = try await makeSession(searched: searched)
        MediaVoice.current = session
        defer { MediaVoice.current = nil }
        let intent = SearchPlozz()
        intent.query = "  coastline  "
        _ = try await intent.perform()
        let window = NSWindow(contentViewController: NSHostingController(rootView: MacRootView(session: session)))
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setContentSize(.init(width: 960, height: 540))
        window.orderBack(nil)
        defer { window.close() }
        await fulfillment(of: [searched], timeout: 8)
        XCTAssertNil(session.voice.search)
        XCTAssertNil(session.player)
    }

    func testSpokenVideoUsesResumeChoicesAndRejectsLockedViewers() async throws {
        let session = try await makeSession()
        MediaVoice.current = session
        defer { MediaVoice.current = nil }
        let play = PlayPlozzVideoIntent()
        play.term = "  resume  "
        _ = try await play.perform()
        let links = session.mediaLinks
        await links.resolve(in: session) { XCTAssertEqual($0.id, "resume") }
        XCTAssertEqual(links.resume?.item.id, "resume")
        XCTAssertNil(session.player)
        links.cancel()
        try await session.setProfilePIN("4567")
        session.lockCurrentProfile()
        do {
            _ = try await play.perform()
            XCTFail("A locked viewer must not receive a Siri request")
        } catch let failure as MediaVoiceFailure {
            XCTAssertEqual(failure.error, .accessRestricted)
        }
        XCTAssertFalse(links.active)
    }

    func testSpokenTrailerUsesAllowedExtraInsteadOfPlayingTheMovie() async throws {
        let session = try await makeSession()
        let viewer = try XCTUnwrap(session.viewer)
        viewer.heroBackground.settings.trailerSources = .off
        try session.openSpokenVideo("direct", action: .trailer)
        await session.mediaLinks.resolve(in: session) { _ in XCTFail("Trailers are off") }
        XCTAssertNil(session.player)
        XCTAssertNotNil(session.failure)
        session.failure = nil
        viewer.heroBackground.settings.trailerSources = .serverOnly
        try session.openSpokenVideo("direct", action: .trailer)
        await session.mediaLinks.resolve(in: session) { XCTAssertEqual($0.id, "direct") }
        try await wait("Trailer preparation didn't finish") { !session.busy }
        guard case .video(let video) = session.player?.request else { return XCTFail("Missing trailer") }
        XCTAssertEqual(video.item.id, "intro")
        XCTAssertEqual(video.startPosition, 0)
        XCTAssertTrue(video.suppressOrdinaryWatchReporting)
        XCTAssertEqual(session.player?.engine.volume, 0)
    }

    func testSpokenLiveChannelRejectsAmbiguousAndHiddenMatches() async throws {
        let session = try await makeSession(live: true)
        let root = try XCTUnwrap(session.library)
        do {
            try await session.tuneSpokenChannel("7")
            XCTFail("Duplicate channel numbers must not select the first match")
        } catch AppError.conflict {}
        XCTAssertNil(session.player)
        let model = root.liveCatalog.model
        let station = try XCTUnwrap(model.unhiddenCatalogChannels.first { $0.name == "Coast" })
        XCTAssertTrue(model.hideChannel(station))
        do {
            try await session.tuneSpokenChannel("Coast")
            XCTFail("A hidden channel must not tune")
        } catch AppError.notFound {}
        XCTAssertNil(session.player)
        try await session.tuneSpokenChannel("7", source: "Cinema")
        try await wait("Station preparation didn't finish") { !session.busy }
        XCTAssertTrue(session.player?.isLive == true)
        XCTAssertEqual(session.player?.title, "Nature")
        XCTAssertEqual(session.player?.engine.volume, 0)
        XCTAssertThrowsError(try session.seekFromVoice(20))
    }

    func testSpokenWatchlistSetsMembershipWithoutOpeningOrPlaying() async throws {
        let session = try await makeSession()
        let library = try XCTUnwrap(session.library)
        for adding in [true, true, false, false] {
            try session.openSpokenVideo("advertised", action: adding ? .addToWatchlist : .removeFromWatchlist)
            await session.mediaLinks.resolve(in: session) { _ in XCTFail("Unexpected navigation") }
            XCTAssertNil(session.failure)
            let saved = try await library.savedItems()
            XCTAssertEqual(saved.map(\.id), adding ? ["advertised"] : [])
        }
        XCTAssertNil(session.player)
    }

    func testVideoMovesBrowserTooltipRegionsOutOfWindowAndRestoresThem() async throws {
        let session = try await makeSession()
        let host = NSHostingController(rootView: MacRootView(session: session))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.setContentSize(.init(width: 960, height: 540))
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        defer { session.closePlayer(); window.close() }

        func browserScrollViews(_ view: NSView) -> [NSScrollView] {
            let children = view.subviews.flatMap(browserScrollViews)
            guard let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor,
                  !scroll.visibleRect.isEmpty else { return children }
            return [scroll] + children
        }
        try await wait("Browser never appeared") { !browserScrollViews(host.view).isEmpty }
        let browser = browserScrollViews(host.view)
        session.open(try movieURL())
        let player = try XCTUnwrap(session.player)
        try await wait("Video never rendered") { player.engine.hasFirstFrameReadyForDisplay }
        XCTAssertEqual(player.engine.volume, 0)
        XCTAssertTrue(browser.allSatisfy { $0.window == nil || $0.isHiddenOrHasHiddenAncestor || $0.visibleRect.isEmpty },
                      "Disabled browser views can still show AppKit tooltips inside their visible rects")
        session.closePlayer()
        try await wait("The original browser did not return") {
            browser.contains { $0.window === window && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        }
    }

    func testMountedVideoReplacedByLatestLinkAndSameTitleCanPlayAgain() async throws {
        let session = try await makeSession()
        let window = NSWindow(contentViewController: NSHostingController(rootView: MacRootView(session: session)))
        window.isReleasedWhenClosed = false
        window.setContentSize(.init(width: 960, height: 540))
        window.orderFront(nil)
        defer { session.cancelPreparation(); session.closePlayer(); window.close() }
        session.open(try movieURL())
        let first = try XCTUnwrap(session.player)
        try await wait("Local video never rendered") { first.engine.hasFirstFrameReadyForDisplay && first.state == .playing }
        XCTAssertEqual(first.engine.volume, 0)
        let links = session.mediaLinks
        let direct = try link("direct", in: session, file: "hd")
        links.receive(try link("resume", in: session), in: session)
        links.receive(direct, in: session)
        var previous = first
        for attempt in 1...2 {
            if attempt == 2 { links.receive(direct, in: session) }
            try await wait("Linked video \(attempt) never rendered") {
                guard let player = session.player, player !== previous, case .video(let video) = player.request else {
                    return false
                }
                return video.item.id == "direct" && player.engine.hasFirstFrameReadyForDisplay && player.state == .playing
            }
            XCTAssertEqual(previous.engine.state, .idle)
            previous = try XCTUnwrap(session.player)
            XCTAssertEqual(previous.engine.volume, 0)
            XCTAssertFalse(links.active)
        }
        links.receive(try link("resume", in: session, play: false), in: session)
        try await wait("A details link stayed behind video") { !links.active && session.player == nil }
        XCTAssertEqual(previous.engine.state, .idle)
        XCTAssertNil(session.failure)
    }

    func testMainSceneReceivesAppKitOpenURLsAndRechecksTheViewer() async throws {
        let session = try await makeSession()
        let url = try link("direct", in: session, file: "hd")
        PlozzMacApp.hostedWindow.session = session
        defer {
            session.cancelPreparation()
            session.closePlayer()
            PlozzMacApp.hostedWindow.session = nil
        }
        try await wait("The SwiftUI main scene did not mount") { session.playbackWindow?.toolbar?.isVisible == true }
        let delegate = try XCTUnwrap(NSApp.delegate)
        XCTAssertNotNil(delegate.application?(NSApp, open: [url]))
        try await wait("The AppKit URL did not reach the main scene") {
            session.player?.engine.hasFirstFrameReadyForDisplay == true && session.player?.state == .playing
        }
        let player = try XCTUnwrap(session.player)
        guard case .authenticatedHTTP(let initial) = player.request?.playbackSource else {
            return XCTFail("Expected linked video")
        }
        XCTAssertEqual(initial.itemID, "direct")
        XCTAssertEqual(initial.mediaSourceID, "hd")
        XCTAssertEqual(player.engine.volume, 0)
        session.closePlayer()
        await player.stop()?.value
        try await session.setProfilePIN("4567")
        session.lockCurrentProfile()
        session.select(profile: session.profileID)
        let unlock = try XCTUnwrap(session.unlockRequest)
        XCTAssertNotNil(delegate.application?(NSApp, open: [url]))
        try await wait("The locked viewer did not receive the request") { session.mediaLinks.active }
        XCTAssertNil(session.mediaLinks.request)
        XCTAssertNil(session.player)
        XCTAssertFalse(session.busy)
        try await session.unlock(unlock, pin: "4567")
        try await wait("Unlock did not resume the pending AppKit request") {
            session.player?.engine.hasFirstFrameReadyForDisplay == true && session.player?.state == .playing
        }
        let resumed = try XCTUnwrap(session.player)
        XCTAssertFalse(player === resumed)
        guard case .authenticatedHTTP(let request) = resumed.request?.playbackSource else {
            return XCTFail("Expected queued playback")
        }
        XCTAssertEqual(request.accountID, initial.accountID)
        XCTAssertEqual(request.itemID, initial.itemID)
        XCTAssertEqual(request.mediaSourceID, initial.mediaSourceID)
        XCTAssertEqual(resumed.engine.volume, 0)
        XCTAssertFalse(session.mediaLinks.active)
    }

    func testMainSceneResumesPublishedWidgetViaAppKit() async throws {
        try await checkWidgetHandoff(withStartupNotes: false)
    }

    func testWidgetPreemptsUnreadStartupNotesAndRejectsRetiredViewerLinks() async throws {
        try await checkWidgetHandoff(withStartupNotes: true)
    }

    private func checkWidgetHandoff(withStartupNotes: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HomeWidgetStore(directory: directory)
        let session = try await makeSession(widgets: store)
        let defaults = session.cloud.defaults
        let notesStore = ReleaseNotesStore(defaults: defaults)
        if withStartupNotes { notesStore.saveLastSeenReleaseID("release/001") }
        session.releaseNotes = try startupNotes(defaults)
        let root = try XCTUnwrap(session.library)
        root.home.setGlobalRowEnabled(true, for: .continueWatching)
        root.home.setContinueWatchingAction(.play)
        root.playback.settings.askBeforeResuming = false
        PlozzMacApp.hostedWindow.session = session
        defer {
            session.cancelPreparation()
            session.closePlayer()
            PlozzMacApp.hostedWindow.session = nil
        }
        try await wait("The main scene did not publish Continue Watching") {
            store.loadCurrent()?.watching.first?.title == "Orbit"
        }
        let snapshot = try XCTUnwrap(store.loadCurrent())
        let url = try XCTUnwrap(ShelfProvider(shelf: .watching).entry(
            snapshot: snapshot, now: .now, family: .systemMedium
        ).items.first?.link)
        let window = try XCTUnwrap(session.playbackWindow)
        func verifyUnreadSheet() async throws {
            try await waitForSheet(window, open: true)
            let sheet = try XCTUnwrap(window.attachedSheet)
            _ = try await renderedPoint("Desktop controls", in: XCTUnwrap(sheet.contentView))
            XCTAssertTrue(session.releaseNotes.hasPendingStartupNotes)
            XCTAssertEqual(notesStore.loadLastSeenReleaseID(), "release/001")
        }
        if withStartupNotes { try await verifyUnreadSheet() }
        let delegate = try XCTUnwrap(NSApp.delegate)
        XCTAssertNotNil(delegate.application?(NSApp, open: [url]))
        let player = try await resumedWidgetPlayer(in: session, account: root.account)
        guard withStartupNotes else { return }
        try await waitForSheet(window, open: false)
        XCTAssertTrue(session.player === player)
        XCTAssertTrue(session.releaseNotes.hasPendingStartupNotes)
        XCTAssertEqual(notesStore.loadLastSeenReleaseID(), "release/001")
        session.closePlayer()
        await player.stop()?.value
        try await verifyUnreadSheet()

        func rejectStaleTap() async throws {
            // Observe receipt synchronously so the check cannot pass before AppKit delivers a URL.
            session.receiveURL(url)
            XCTAssertNotNil(session.mediaLinks.widgetRequest(in: session))
            try await wait("The stale widget link stayed pending") { !session.mediaLinks.active }
            XCTAssertNil(session.player)
            XCTAssertFalse(session.busy)
            XCTAssertNil(session.resumeChoice.prompt)
            XCTAssertNil(session.versionChoice.prompt)
            XCTAssertNil(session.failure)
            try await verifyUnreadSheet()
        }

        root.playback.settings.askBeforeResuming = true
        let notes = try XCTUnwrap(window.attachedSheet)
        XCTAssertNotNil(delegate.application?(NSApp, open: [url]))
        try await wait("The widget did not reach the resume decision") {
            session.mediaLinks.resume != nil && window.attachedSheet !== notes && window.attachedSheet?.contentView != nil
        }
        let decision = try XCTUnwrap(window.attachedSheet)
        let resume = try await renderedPoint("Resume", in: XCTUnwrap(decision.contentView))
        XCTAssertEqual(notesStore.loadLastSeenReleaseID(), "release/001")
        try await session.setProfilePIN("4567")
        XCTAssertNil(store.loadCurrent())
        try click(decision, at: resume)
        try await wait("The revoked resume decision did not close") {
            session.mediaLinks.resume == nil && window.attachedSheet !== decision
        }
        XCTAssertFalse(session.busy)
        XCTAssertNil(session.player)
        try await verifyUnreadSheet()
        try await rejectStaleTap()

        session.addProfile(named: "Other", sourceIDs: [root.account.id])
        let other = try XCTUnwrap(session.viewer)
        XCTAssertNotEqual(other.profileID, root.viewer.profileID)
        try session.moveSetup(other, to: .lockOffer)
        try session.moveSetup(other, to: nil)
        let next = try XCTUnwrap(session.library)
        next.home.setGlobalRowEnabled(true, for: .continueWatching)
        next.home.setContinueWatchingAction(.play)
        next.playback.settings.askBeforeResuming = false
        let scope = try XCTUnwrap(session.homeWidgetScope)
        XCTAssertNotEqual(scope, snapshot.scope)
        try await wait("The second viewer did not publish the same title") {
            guard let current = store.loadCurrent(), current.scope == scope else { return false }
            return current.watching.first?.title == "Orbit"
        }
        XCTAssertEqual(store.loadCurrent()?.watching.first?.id, snapshot.watching.first?.id)
        try await verifyUnreadSheet()
        try await rejectStaleTap()
        let sheet = try XCTUnwrap(window.attachedSheet)
        let done = try await renderedPoint("Done", in: XCTUnwrap(sheet.contentView))
        try click(sheet, at: done)
        try await waitForSheet(window, open: false)
        XCTAssertEqual(notesStore.loadLastSeenReleaseID(), "release/003")
    }

    private func resumedWidgetPlayer(in session: MacSession, account: Account) async throws -> MacPlayer {
        try await wait("The widget URL did not start the scoped video") {
            session.player?.engine.hasFirstFrameReadyForDisplay == true && session.player?.state == .playing
        }
        let player = try XCTUnwrap(session.player)
        guard case .video(let video) = player.request, case .authenticatedHTTP(let locator) = video.playbackSource else {
            XCTFail("Expected widget playback")
            throw AppError.invalidResponse
        }
        XCTAssertEqual(locator.itemID, "resume")
        XCTAssertEqual(locator.accountID, account.id)
        XCTAssertEqual(locator.credentialRevision, account.credentialRevision)
        XCTAssertEqual(video.startPosition, 10, accuracy: 0.5)
        XCTAssertEqual(player.engine.volume, 0)
        XCTAssertFalse(session.mediaLinks.active)
        return player
    }

    private nonisolated static func signedWidgetContainers() throws -> (URL, URL) {
        let app = Bundle.main
        let plugins = try XCTUnwrap(app.builtInPlugInsURL)
        let widget = try XCTUnwrap(Bundle(url: plugins.appendingPathComponent("PlozzMacWidgets.appex")))
        func signedContainer(_ bundle: Bundle) throws -> URL {
            var code: SecStaticCode?
            XCTAssertEqual(SecStaticCodeCreateWithPath(bundle.bundleURL as CFURL, [], &code), errSecSuccess)
            var info: CFDictionary?
            let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
            XCTAssertEqual(SecCodeCopySigningInformation(try XCTUnwrap(code), flags, &info), errSecSuccess)
            let entitlements = try XCTUnwrap((info as? [String: Any])?[kSecCodeInfoEntitlementsDict as String] as? [String: Any])
            let groups = try XCTUnwrap(entitlements["com.apple.security.application-groups"] as? [String])
            let id = try XCTUnwrap(HomeWidgetStore.macGroup(bundleID: bundle.bundleIdentifier, groups: groups))
            return try XCTUnwrap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id))
        }
        return try (signedContainer(app), signedContainer(widget))
    }

    func testSignedWidgetSnapshotQueuesBeforeRestoreAndRevokesOnPIN() async throws {
        let (container, widgetContainer) = try await Task.detached { try Self.signedWidgetContainers() }.value
        XCTAssertEqual(container, widgetContainer)
        XCTAssertNotNil(HomeWidgetStore.shared)
        // Never read, replace or revoke the installed viewer's grant.
        let name = "WidgetFixture-\(UUID().uuidString)"
        let directory = container.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { XCTAssertNoThrow(try FileManager.default.removeItem(at: directory)) }
        let writer = HomeWidgetStore(directory: directory)
        let reader = HomeWidgetStore(directory: widgetContainer.appendingPathComponent(name, isDirectory: true))
        let storage = InMemorySecureStore()
        let source = try await makeSession(widgets: writer, storage: storage)
        let library = try XCTUnwrap(source.library)
        library.home.setGlobalRowEnabled(true, for: .continueWatching)
        library.home.setContinueWatchingAction(.play)
        library.playback.settings.askBeforeResuming = false
        let scope = try XCTUnwrap(source.homeWidgetScope)
        source.homeWidgets.authorize(scope)
        await library.refresh()
        await source.publishWidgets(source.widgetInput(in: library, scope: scope), in: library)
        let snapshot = try XCTUnwrap(reader.loadCurrent())
        let provider = ShelfProvider(shelf: .watching)
        let entry = provider.entry(snapshot: snapshot, now: .now, family: .systemMedium)
        XCTAssertEqual(entry.items.map(\.title), ["Orbit"])
        let url = try XCTUnwrap(entry.items.first?.link)
        let staged = try writer.stage(snapshot)
        defer { XCTAssertNoThrow(try FileManager.default.removeItem(at: staged)) }
        library.deactivate()

        func coldSession() -> MacSession {
            let session = MacSession(defaults: source.cloud.defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore(),
                                     homeWidgetStore: HomeWidgetStore(directory: directory))
            session.receiveURL(url)
            XCTAssertTrue(session.mediaLinks.active)
            XCTAssertNil(session.mediaLinks.widgetRequest(in: session))
            session.restore { AccountStore(secureStore: storage) }
            return session
        }
        let restored = coldSession()
        defer {
            PlozzMacApp.hostedWindow.session = nil
            restored.cancelPreparation()
            restored.closePlayer()
            restored.library?.deactivate()
        }
        XCTAssertEqual(restored.homeWidgetScope, scope)
        XCTAssertEqual(reader.loadCurrent(), snapshot)
        PlozzMacApp.hostedWindow.session = restored
        let player = try await resumedWidgetPlayer(in: restored, account: library.account)
        restored.closePlayer()
        await player.stop()?.value
        try await restored.setProfilePIN("4567")
        XCTAssertNil(reader.loadCurrent())
        XCTAssertFalse(try writer.install(staged, scope: scope))
        XCTAssertTrue(provider.entry(snapshot: reader.loadCurrent(), now: .now, family: .systemMedium).items.isEmpty)
        PlozzMacApp.hostedWindow.session = nil
        restored.lockCurrentProfile()

        let locked = coldSession()
        defer { locked.cancelPreparation(); locked.closePlayer(); locked.library?.deactivate() }
        XCTAssertNil(locked.player)
        try await locked.unlock(XCTUnwrap(locked.unlockRequest), pin: "4567")
        let tap = try XCTUnwrap(locked.mediaLinks.widgetRequest(in: locked))
        await locked.mediaLinks.resolveWidget(tap, in: locked) { _ in XCTFail("Revoked card opened details") }
        XCTAssertFalse(locked.mediaLinks.active)
        XCTAssertNil(locked.player)
        XCTAssertNil(reader.loadCurrent())
    }

    func testResumeRechecksItsSessionAndLibraryScopeThroughNegotiation() async throws {
        let session = try await makeSession()
        let other = try await makeSession()
        let root = try XCTUnwrap(session.library)
        let links = session.mediaLinks
        links.receive(try link("resume", in: session, file: "hd"), in: session)
        await links.resolve(in: session) { _ in }
        let prompt = try XCTUnwrap(links.resume)
        links.choose(prompt, restart: false, in: other)
        XCTAssertEqual(links.resume?.id, prompt.id)
        XCTAssertFalse(other.busy)
        links.choose(prompt, restart: false, in: session)
        XCTAssertTrue(session.busy)
        root.home.setEnabled(false, for: "\(root.account.id):private")
        try await wait("Revoked link retained preparation") { !session.busy }
        XCTAssertNil(session.player)
        XCTAssertFalse(links.active)
    }

    func testResumeAndStartOverKeepTheExactFileAndDoNotReplayStaleChoices() async throws {
        let session = try await makeSession()
        let links = session.mediaLinks
        let url = try link("resume", in: session, file: "hd")
        var opened: [String] = []
        for restart in [false, true] {
            links.receive(url, in: session)
            await links.resolve(in: session) { opened.append($0.id) }
            let prompt = try XCTUnwrap(links.resume)
            XCTAssertEqual(prompt.item.resumePosition, 15)
            XCTAssertEqual(prompt.item.selectedVersionID, "hd")
            XCTAssertTrue(prompt.item.explicitSourceSelection && prompt.item.explicitVersionSelection)
            XCTAssertNil(session.player)
            XCTAssertFalse(session.busy)
            links.choose(prompt, restart: restart, in: session)
            try await wait("Resume choice did not finish preparation") { !session.busy }
            guard case .video(let video) = session.player?.request else { return XCTFail("Expected linked video") }
            XCTAssertEqual(video.startPosition, restart ? 0 : 10)
            guard case .authenticatedHTTP(let source) = video.playbackSource else { return XCTFail("Expected managed video") }
            XCTAssertEqual(source.mediaSourceID, "hd")
            links.choose(prompt, restart: !restart, in: session)
            XCTAssertFalse(links.active)
        }
        XCTAssertEqual(opened, ["resume", "resume"])
    }

    func testNewLinkSupersedesResumeAndOutstandingVersionChoice() async throws {
        let session = try await makeSession()
        session.viewer?.playback.settings.versionSelectionMode = .askEveryTime
        let links = session.mediaLinks
        links.receive(try link("resume", in: session), in: session)
        await links.resolve(in: session) { _ in }
        let stale = try XCTUnwrap(links.resume)
        links.receive(try link("direct", in: session), in: session)
        links.choose(stale, restart: true, in: session)
        XCTAssertFalse(session.busy)
        await links.resolve(in: session) { XCTAssertEqual($0.id, "direct") }
        try await wait("Version choice was not presented") { session.versionChoice.prompt != nil }
        links.receive(try link("resume", in: session, file: "hd"), in: session)
        XCTAssertFalse(session.busy)
        XCTAssertNil(session.versionChoice.prompt)
        await links.resolve(in: session) { XCTAssertEqual($0.id, "resume") }
        let latest = try XCTUnwrap(links.resume)
        links.choose(stale, restart: false, in: session)
        XCTAssertEqual(links.resume?.id, latest.id)
        links.cancel()
        links.choose(latest, restart: false, in: session)
        XCTAssertNil(session.player)
        XCTAssertFalse(session.busy)
    }

    func testPINAdmissionAndChangesOfViewerOrVisibleLibrariesInvalidateResume() async throws {
        let session = try await makeSession()
        let links = session.mediaLinks
        let url = try link("resume", in: session)
        try await session.setProfilePIN("4567")
        session.lockCurrentProfile()
        session.select(profile: session.profileID)
        let unlock = try XCTUnwrap(session.unlockRequest)
        links.receive(url, in: session)
        do {
            try await session.unlock(unlock, pin: "1111")
            XCTFail("Wrong PIN admitted the viewer")
        } catch AppError.accessRestricted {}
        links.update(in: session)
        XCTAssertNil(links.request)
        XCTAssertNil(links.resume)
        try await session.unlock(unlock, pin: "4567")
        links.update(in: session)
        await links.resolve(in: session) { XCTAssertEqual($0.id, "resume") }
        let first = try XCTUnwrap(links.resume)
        let root = try XCTUnwrap(session.library)
        root.home.setEnabled(false, for: "\(root.account.id):private")
        links.choose(first, restart: true, in: session)
        XCTAssertFalse(session.busy)
        root.home.setEnabled(true, for: "\(root.account.id):private")
        links.receive(url, in: session)
        await links.resolve(in: session) { _ in }
        let second = try XCTUnwrap(links.resume)
        session.lockCurrentProfile()
        links.choose(second, restart: false, in: session)
        XCTAssertFalse(links.active)
        XCTAssertNil(session.player)
        XCTAssertFalse(session.busy)
    }

    func testUnresolvableAndStaleRequestsCannotCloseAnotherPlayer() async throws {
        let session = try await makeSession()
        let links = session.mediaLinks
        session.open(try movieURL())
        let player = try XCTUnwrap(session.player)
        links.receive(try link("direct", in: session, file: "absent"), in: session)
        await links.resolve(in: session) { _ in XCTFail("Unmatched version fell back to a different file") }
        XCTAssertNotNil(session.failure)
        XCTAssertTrue(session.player === player)
        session.failure = nil
        links.receive(try link("direct", in: session), in: session)
        session.closePlayer()
        session.open(try movieURL())
        let replacement = try XCTUnwrap(session.player)
        await links.resolve(in: session) { _ in XCTFail("Old link replaced a new player") }
        XCTAssertTrue(session.player === replacement)
        XCTAssertNil(session.failure)
        XCTAssertFalse(links.active)
        links.receive(try link("resume", in: session), in: session)
        await links.resolve(in: session) { _ in }
        let prompt = try XCTUnwrap(links.resume)
        XCTAssertNil(session.player)
        links.cancel()
        links.choose(prompt, restart: false, in: session)
        XCTAssertNil(session.player)
        XCTAssertFalse(session.busy)
    }

    private func movieURL() throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
    }

    private func link(_ id: String, in session: MacSession, file: String? = nil, play: Bool = true) throws -> URL {
        let owner = try XCTUnwrap(session.library).account.mediaLinkSourceID
        let url = try XCTUnwrap(MediaDeepLink.itemURL(accountID: owner, itemID: id, versionID: file))
        return try XCTUnwrap(URL(string: url.absoluteString + (play ? "?play" : "")))
    }

    func testEmbyServerIntroPlaysBeforeFeatureWithSparseInventory() async throws {
        let session = try await makeSession(previews: true, provider: .emby)
        let root = try XCTUnwrap(session.library)
        let movie = try await root.provider.item(id: "direct").taggingSource(root.account.id)
        root.playback.settings.cinemaPreviews = .init(source: .server)
        let host = NSHostingView(rootView: MacRootView(session: session))
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        window.contentView = host
        window.orderBack(nil)
        defer { session.cancelPreparation(); session.closePlayer(); window.close() }
        session.play(movie)
        try await wait("No Emby playback") { session.cinema.player != nil || !session.busy }
        let intro = try XCTUnwrap(session.cinema.player)
        XCTAssertNil(session.player)
        XCTAssertNil(intro.request?.reportingIdentity)
        XCTAssertEqual(intro.volume, 0)
        try await wait("Emby bumper did not decode") {
            intro.engine.hasFirstFrameReadyForDisplay && intro.engine.currentTime > 0
        }
        session.cinema.finished(intro)
        try await wait("Emby feature did not start") { session.player != nil }
        XCTAssertEqual(session.player?.request?.reportingIdentity?.0, movie.id)
    }

    func testEmbyAutomaticVerifiesSparseFeatureBeforePlayingPreRoll() async throws {
        let session = try await makeSession(previews: true, provider: .emby)
        let root = try XCTUnwrap(session.library)
        root.home.setEnabled(false, for: "\(root.account.id):private")
        let movie = try await root.provider.item(id: "direct").taggingSource(root.account.id)
        XCTAssertNil(movie.libraryID)
        root.playback.settings.cinemaPreviews = .init(source: .automatic)
        session.play(movie)
        try await wait("No playback decision") { session.cinema.player != nil || !session.busy }
        XCTAssertNotNil(session.cinema.player)
        XCTAssertNil(session.player)
        session.cancelPreparation()
        try await wait("Preview did not stop") { session.cinema.player == nil && !session.busy }
        root.home.setEnabled(false, for: "\(root.account.id):movies")
        session.play(movie)
        try await wait("Hidden library decision did not finish") { session.cinema.player != nil || !session.busy }
        XCTAssertNil(session.cinema.player)
    }

    func testPreviewSkipsToFeatureWithoutHistoryAndCancelNeverStartsFeature() async throws {
        let session = try await makeSession(previews: true)
        let root = try XCTUnwrap(session.library)
        let movie = try await root.provider.item(id: "direct").taggingSource(root.account.id)
        root.playback.settings.cinemaPreviews = .init(isEnabled: true, source: .server)
        session.play(movie)
        try await wait("Missing server intro") { session.cinema.player != nil }
        let intro = try XCTUnwrap(session.cinema.player)
        XCTAssertEqual(intro.volume, 0)
        XCTAssertNil(intro.request?.reportingIdentity)
        XCTAssertNil(session.player)
        session.cancelPreparation()
        try await wait("Cancelled intro was not retired") { session.cinema.player == nil }
        XCTAssertNil(session.player)
        session.play(movie)
        try await wait("Missing second intro") { session.cinema.player != nil }
        let next = try XCTUnwrap(session.cinema.player)
        session.cinema.finished(intro)
        XCTAssertTrue(session.cinema.player === next)
        session.cinema.playFeature(next)
        try await wait("Skip did not start the feature") { session.player != nil }
        XCTAssertEqual(session.player?.request?.reportingIdentity?.0, movie.id)
        XCTAssertNil(session.cinema.player)
    }

    func testFailedPreviewAdvancesOneClipAndOnlyTheLastFailureStartsTheFeature() async throws {
        let session = try await makeSession(previews: true)
        let root = try XCTUnwrap(session.library)
        let movie = try await root.provider.item(id: "direct").taggingSource(root.account.id)
        root.playback.settings.cinemaPreviews = .init(isEnabled: true, source: .server)
        session.play(movie)
        try await wait("Missing first intro") { session.cinema.player != nil }
        let first = try XCTUnwrap(session.cinema.player)
        XCTAssertEqual(session.cinema.remaining, 2)
        session.cinema.failed(first)
        session.cinema.finished(first)
        try await wait("Failure did not advance the queue") {
            !session.busy || (session.cinema.player != nil && session.cinema.player !== first)
        }
        let second = try XCTUnwrap(session.cinema.player)
        XCTAssertEqual(session.cinema.remaining, 1)
        XCTAssertNil(session.player)
        session.cinema.playFeature(first)
        session.cinema.failed(second)
        try await wait("Last failure did not start the feature") { !session.busy }
        XCTAssertEqual(session.player?.request?.reportingIdentity?.0, movie.id)
        XCTAssertNil(session.cinema.player)
        XCTAssertNil(session.failure)
    }

    func testRevokedPreviewScopeCannotHandOffToTheFeature() async throws {
        let session = try await makeSession(previews: true)
        let root = try XCTUnwrap(session.library)
        let movie = try await root.provider.item(id: "direct").taggingSource(root.account.id)
        root.playback.settings.cinemaPreviews = .init(isEnabled: true, source: .server)
        session.play(movie)
        try await wait("Missing first intro") { session.cinema.player != nil }
        let first = try XCTUnwrap(session.cinema.player)
        session.cinema.playFeature(first)
        root.home.setEnabled(false, for: "\(root.account.id):private")
        try await wait("Revoked preparation did not end") { !session.busy }
        XCTAssertNil(session.player)
        XCTAssertNil(session.cinema.player)
        XCTAssertNil(session.failure)
    }

    func testMountedPreviewUsesOnlyTheAdvertisedMovieAndSeeksAcrossClipsWhilePaused() async throws {
        let session = try await makeSession(previews: true, advertised: true)
        let root = try XCTUnwrap(session.library)
        let movie = try await root.provider.item(id: "direct").taggingSource(root.account.id)
        root.playback.settings.cinemaPreviews = .init(isEnabled: true, source: .server)
        let host = NSHostingView(rootView: MacRootView(session: session)
            .environment(\._accessibilityReduceTransparency, true)
            .environment(\.locale, Locale(identifier: "en_US")))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 960, height: 540),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.orderFront(nil)
        defer { session.cancelPreparation(); session.closePlayer(); window.close() }
        session.play(movie)
        try await wait("Trailer did not start") { session.cinema.player?.state == .playing }
        let trailer = try XCTUnwrap(session.cinema.player)
        XCTAssertEqual(trailer.engine.volume, 0)
        let actions = try XCTUnwrap(session.cinema.actions)
        let advertised = try XCTUnwrap(session.cinema.advertised)
        XCTAssertEqual(advertised.id, "advertised")
        let bookmark = actions.bookmark
        try await wait("Bookmark did not resolve") { bookmark.watchlistAction(for: advertised, context: .none) == .addToWatchlist }
        XCTAssertNil(bookmark.watchlistAction(for: movie, context: .none))
        try await wait("Trailer has no presented frame") {
            trailer.engine.hasFirstFrameReadyForDisplay && trailer.engine.currentTime > 0.5
        }
        trailer.reveal()
        let deadline = ContinuousClock.now + .seconds(5)
        var button: CGRect?
        var frame: NSBitmapImageRep
        repeat {
            await Task.yield()
            frame = try renderedShelf(host)
            let scan = VNRecognizeTextRequest()
            scan.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: XCTUnwrap(frame.cgImage)).perform([scan])
            for observation in scan.results ?? [] {
                guard let text = observation.topCandidates(1).first, let range = text.string.range(of: "Watchlist") else { continue }
                // Vision can group Watchlist and Skip into one line.
                button = try text.boundingBox(for: range)?.boundingBox
                break
            }
        } while button == nil && ContinuousClock.now < deadline
        let image = XCTAttachment(data: try XCTUnwrap(frame.representation(using: .png, properties: [:])),
                                  uniformTypeIdentifier: "public.png")
        image.name = "Cinema-Watchlist"
        image.lifetime = .keepAlways
        add(image)
        let target = try XCTUnwrap(button)
        let point = CGPoint(x: target.midX * host.bounds.width, y: (host.isFlipped ? 1 - target.midY : target.midY) * host.bounds.height)
        try click(window, at: host.convert(point, to: nil))
        XCTAssertTrue(session.cinema.player === trailer)
        try await wait("Advertised movie was not saved") { bookmark.watchlistAction(for: advertised, context: .none) == .removeFromWatchlist }
        bookmark.perform(.removeFromWatchlist, on: advertised, context: .none)
        XCTAssertNotNil(bookmark.pending)
        root.revision = UUID()
        XCTAssertNil(bookmark.watchlistAction(for: advertised, context: .none))
        try await wait("Library refresh did not discard the stale removal") {
            bookmark.pending == nil && bookmark.watchlistAction(for: advertised, context: .none) == .removeFromWatchlist
        }
        trailer.setPreviewInteraction(true)
        try await wait("Request interaction did not pause playback") { trailer.state == .paused }
        trailer.setPreviewInteraction(false)
        try await wait("Dismissal did not resume a playing clip") { trailer.state == .playing }
        trailer.toggle()
        try await wait("Pause did not settle") { trailer.state == .paused && trailer.engine.duration > 1 }
        trailer.setPreviewInteraction(true)
        trailer.setPreviewInteraction(false)
        XCTAssertEqual(trailer.engine.state, .paused)
        trailer.seek(trailer.engine.duration + 3)
        try await wait("Seek did not open the next clip paused") {
            session.cinema.player !== trailer && session.cinema.player?.state == .paused
        }
        let bumper = try XCTUnwrap(session.cinema.player)
        try await assertPausedFrame(bumper, itemID: "studio", at: 3)
        XCTAssertNil(session.cinema.actions)
        XCTAssertNil(bookmark.watchlistAction(for: advertised, context: .none))
        XCTAssertNil(bumper.request?.reportingIdentity)
        bumper.seek(2)
        try await wait("Previous trailer was not restored") {
            session.cinema.player !== bumper && session.cinema.player?.state == .paused
        }
        let restored = try XCTUnwrap(session.cinema.player)
        try await assertPausedFrame(restored, itemID: "intro", at: 2)
        restored.seek(1000)
        try await wait("Seeking past all previews did not start the movie") { session.player != nil }
        XCTAssertEqual(session.player?.request?.reportingIdentity?.0, movie.id)
    }

    private func assertPausedFrame(_ clip: MacPlayer, itemID: String, at seconds: TimeInterval) async throws {
        guard case .video(let video) = clip.request else { return XCTFail("Missing preview video") }
        XCTAssertEqual(video.item.id, itemID)
        XCTAssertEqual(video.startPosition, seconds, accuracy: 0.05)
        let engine = clip.engine
        try await wait("No paused video surface at \(seconds)s") {
            engine.hasFirstFrameReadyForDisplay && engine.nativePlayerLayer?.isReadyForDisplay == true &&
                engine.state == .paused && !engine.isSeeking
        }
        let player = try XCTUnwrap(engine.nativePlayerLayer?.player)
        let item = try XCTUnwrap(player.currentItem)
        let output = AVPlayerItemVideoOutput(outputSettings: nil)
        item.add(output)
        defer { item.remove(output) }
        // Sample the decoder at the player's actual position, not at the requested seek time.
        var displayed = CMTime.invalid
        try await wait("No decoded frame for the paused clip at \(seconds)s") {
            output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &displayed) != nil
        }
        let source = try XCTUnwrap(engine.presentationAxisMap.sourceSeconds(forItemSeconds: displayed.seconds))
        XCTAssertEqual(source, seconds, accuracy: 0.15)
        XCTAssertEqual(engine.currentTime, seconds, accuracy: 0.15)
        XCTAssertTrue(player.currentItem === item)
        XCTAssertEqual(player.timeControlStatus, .paused)
        XCTAssertEqual(clip.state, .paused)
        XCTAssertEqual(engine.volume, 0)
    }

    private func makeSession(previews: Bool = false, advertised: Bool = false, live: Bool = false,
                             provider: ProviderKind = .jellyfin,
                             searched: XCTestExpectation? = nil, widgets: HomeWidgetStore? = nil,
                             storage: InMemorySecureStore = InMemorySecureStore()) async throws -> MacSession {
        actor Watchlist {
            private(set) var saved = false
            func change(to value: Bool) -> Bool {
                guard saved != value else { return false }
                saved = value
                return true
            }
        }
        let watchlist = Watchlist()
        let movie = try Data(contentsOf: movieURL())
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if provider == .emby, previews {
                switch path {
                case "/Users/viewer/Views":
                    return .json(#"{"Items":[{"Id":"movies","Type":"CollectionFolder"},{"Id":"private","Type":"CollectionFolder"}]}"#)
                case "/Items/direct/Ancestors":
                    return .json(#"[{"Id":"movies"}]"#)
                case "/Users/viewer/Items/direct/Intros":
                    return .json(#"{"Items":[{"Id":"intro","Type":"Video","MediaType":"Video","LocationType":"FileSystem","Path":"/intros/opening.mp4","MediaSources":[]}]}"#)
                case "/Users/viewer/Items/intro":
                    return .json(#"{"Id":"intro","Name":"Opening","Type":"Video","MediaType":"Video","LocationType":"FileSystem","MediaSources":[]}"#)
                case "/Items/intro/PlaybackInfo":
                    return .json(#"{"MediaSources":[{"Id":"local","Protocol":"File","Container":"mp4","SupportsDirectPlay":true}]}"#)
                default: break
                }
            }
            if request.target.contains("searchTerm=coastline") { searched?.fulfill() }
            if live {
                switch path {
                case "/LiveTv/Info": return .json(#"{"IsEnabled":true}"#)
                case "/LiveTv/Channels":
                    return .json(#"{"Items":[{"Id":"1","Name":"Coast","ChannelNumber":"7"},{"Id":"2","Name":"Nature","ChannelNumber":"7"}]}"#)
                case "/Items/2/PlaybackInfo":
                    return .json(#"{"PlaySessionId":"watch","MediaSources":[{"Id":"station","LiveStreamId":"live","Container":"ts","SupportsDirectStream":true}]}"#)
                case "/LiveStreams/Close", "/Videos/ActiveEncodings": return .init(status: 204)
                default: break
                }
            }
            if path == "/Users/viewer/Items/direct/LocalTrailers" {
                return .json(#"[{"Id":"intro","Type":"Trailer","Name":"Preview"}]"#)
            }
            if path == "/Users/viewer/Items/direct/SpecialFeatures" { return .json("[]") }
            if widgets != nil, path.hasSuffix("/Items/Resume") {
                return .json("""
                {"Items":[{"Id":"resume","Name":"Orbit","Type":"Movie","RunTimeTicks":350000000,
                 "UserData":{"PlaybackPositionTicks":150000000}}],"TotalRecordCount":1}
                """)
            }
            if previews, path == "/Items/direct/Intros" {
                if advertised {
                    return .json("""
                    {"Items":[{"Id":"intro","Type":"Trailer","Name":"Preview","ParentId":"advertised","RunTimeTicks":350000000},
                              {"Id":"studio","Type":"Video","Name":"Studio","RunTimeTicks":350000000}]}
                    """)
                }
                return .json(#"{"Items":[{"Id":"intro","Type":"Video","Name":"Opening"},{"Id":"studio","Type":"Video","Name":"Studio"}]}"#)
            }
            if path.hasPrefix("/Users/viewer/FavoriteItems/") {
                guard path == "/Users/viewer/FavoriteItems/advertised", ["POST", "DELETE"].contains(request.method),
                      await watchlist.change(to: request.method == "POST") else { return .init(status: 403) }
                return .init(status: 204)
            }
            if path == "/Users/viewer/Items", request.target.contains("IsFavorite"), await watchlist.saved {
                return .json(#"{"Items":[{"Id":"advertised","Type":"Movie","Name":"advertised","UserData":{"IsFavorite":true}}],"TotalRecordCount":1}"#)
            }
            for id in ["direct", "resume", "intro", "studio", "advertised"] {
                let item = """
                {"Id":"\(id)","Type":"\(id == "intro" || id == "studio" ? "Video" : "Movie")","Name":"\(id)","RunTimeTicks":350000000,
                 "UserData":{"PlaybackPositionTicks":\(id == "resume" ? 150000000 : 0)}}
                """
                if path == "/Users/viewer/Items",
                   request.target.contains("Ids=\(id)") || request.target.contains("searchTerm=\(id)") {
                    return .json(#"{"Items":[\#(item)],"TotalRecordCount":1}"#)
                }
                if path == "/Users/viewer/Items/\(id)" { return .json(item) }
                if path == "/Items/\(id)/PlaybackInfo" {
                    return .json("""
                    {"MediaSources":[
                     {"Id":"sd","Name":"SD","Container":"mp4","SupportsDirectPlay":true,
                      "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":720,"Height":480}]},
                     {"Id":"hd","Name":"HD","Container":"mp4","SupportsDirectPlay":true,
                      "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1920,"Height":1080}]}]}
                    """)
                }
                if path == "/Videos/\(id)/stream.mp4" {
                    return MacPlaybackTests.mediaResponse(request, media: movie, type: "video/mp4", etag: id)
                }
            }
            if path.hasPrefix("/Sessions/Playing") { return .init(status: 204) }
            return .json(path.hasSuffix("/Latest") ? "[]" : #"{"Items":[],"TotalRecordCount":0}"#)
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore(),
                                 homeWidgetStore: widgets)
        addTeardownBlock {
            await MainActor.run {
                session.mediaLinks.cancel()
                session.cancelPreparation()
                session.closePlayer()
                session.library?.deactivate()
                UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            }
            await listener.stop()
        }
        session.restore { AccountStore(secureStore: storage) }
        session.choosingServer = true
        let server = MediaServer(id: suite, name: "Cinema", baseURL: try await listener.start(), provider: provider)
        try session.connect(UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let viewer = try XCTUnwrap(session.viewer)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        viewer.playback.settings.askBeforeResuming = true
        viewer.playback.settings.resumeRewindInterval = .five
        viewer.playback.settings.versionSelectionMode = .serverOrder
        return session
    }

    func testWidgetPublicationAndTapsUseOnlyConfirmedRowsAndCurrentViewer() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HomeWidgetStore(directory: directory)
        let session = try await makeSession(widgets: store)
        let root = try XCTUnwrap(session.library)
        root.home.setGlobalRowEnabled(true, for: .continueWatching)
        root.home.setGlobalRowEnabled(true, for: .upcoming)
        root.home.setContinueWatchingAction(.openDetails)
        let scope = try XCTUnwrap(session.homeWidgetScope)
        let links = session.mediaLinks
        root.continuing = [.init(id: "local", title: "Prediction", kind: .movie)]
        XCTAssertNil(session.widgetInput(in: root, scope: scope).watching)
        await root.refresh()
        let item = MediaItem(id: "direct", title: "First Light", kind: .movie).taggingSource(root.account.id)
        let release = UpcomingRelease(id: "premiere", titleKey: "first", item: item, date: .now.addingTimeInterval(86_400),
                                      datePrecision: .dateOnly, kind: .digital, interests: [.watchlist])
        await root.upcoming.refresh(scope: root.releaseScope, namespace: nil, isCurrent: { true }) {
            UpcomingFeedSnapshot(releases: [release])
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: MacWidgetPublication(session: session)))
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        defer { window.close() }
        try await wait("No mounted Home widget snapshot") { store.loadCurrent() != nil }
        let snapshot = try XCTUnwrap(store.loadCurrent())
        XCTAssertEqual(snapshot.watching.map(\.title), ["Orbit"])
        XCTAssertEqual(snapshot.upcoming.map(\.title), ["First Light"])
        let resume = try XCTUnwrap(snapshot.watching.first)
        let watching = try XCTUnwrap(HomeWidgetStore.link(scope: scope, cardID: resume.id))
        XCTAssertFalse(watching.absoluteString.contains("resume"))
        links.receive(watching, in: session)
        await links.resolveWidget(try XCTUnwrap(links.widgetRequest(in: session)), in: session) { _ in XCTFail() }
        var opened: [String] = []
        await links.resolve(in: session) { opened.append($0.id) }
        XCTAssertEqual(opened, ["resume"])
        XCTAssertNil(session.player)
        let upcoming = try XCTUnwrap(HomeWidgetStore.link(scope: scope, cardID: XCTUnwrap(snapshot.upcoming.first).id))
        links.receive(upcoming, in: session)
        await links.resolveWidget(try XCTUnwrap(links.widgetRequest(in: session)), in: session) { opened.append($0.id) }
        XCTAssertEqual(opened, ["resume", "direct"])
        root.upcoming.hide(release)
        try await wait("Hidden release was retained") { store.loadCurrent()?.upcoming.isEmpty == true }
        links.receive(upcoming, in: session)
        await links.resolveWidget(try XCTUnwrap(links.widgetRequest(in: session)), in: session) { _ in XCTFail() }
        let currentScope = try XCTUnwrap(store.loadCurrent()?.scope)
        XCTAssertNotEqual(currentScope, scope)
        links.receive(try XCTUnwrap(HomeWidgetStore.link(scope: currentScope, cardID: resume.id)), in: session)
        let pending = try XCTUnwrap(links.widgetRequest(in: session))
        root.viewer.spoilers.settings = .init(isEnabled: true, mode: .placeholder)
        await links.resolveWidget(pending, in: session) { _ in XCTFail() }
        XCTAssertNil(links.request)
        let spoilerScope = try XCTUnwrap(session.homeWidgetScope)
        XCTAssertNotEqual(spoilerScope, currentScope)
        try await wait("Spoiler change did not publish the newly authorized snapshot") {
            session.homeWidgets.scope == spoilerScope && store.loadCurrent()?.scope == spoilerScope
        }
        try await session.setProfilePIN("4567")
        try await wait("PIN did not revoke display access") { session.homeWidgets.scope == nil && store.loadCurrent() == nil }
        XCTAssertNil(session.homeWidgetScope)
    }

    func testWidgetRejectsOfflineViewerAndDoesNotReuseRetiredHistoryOrUnconfirmedReleases() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HomeWidgetStore(directory: directory)
        let session = try await makeSession(widgets: store)
        let root = try XCTUnwrap(session.library)
        let scope = try XCTUnwrap(session.homeWidgetScope)
        session.homeWidgets.authorize(scope)
        await root.refresh()
        let oldItem = MediaItem(id: "old", title: "Old", kind: .movie).taggingSource(root.account.id)
        let newItem = MediaItem(id: "new", title: "New", kind: .movie).taggingSource(root.account.id)
        let old = UpcomingRelease(id: "old", titleKey: "old", item: oldItem, date: .now.addingTimeInterval(86_400),
                                  datePrecision: .dateOnly, kind: .digital, interests: [.requested])
        let new = UpcomingRelease(id: "new", titleKey: "new", item: newItem, date: .now.addingTimeInterval(172_800),
                                  datePrecision: .dateOnly, kind: .digital, interests: [.watchlist])
        await root.upcoming.refresh(scope: root.releaseScope, namespace: nil, isCurrent: { true }) {
            UpcomingFeedSnapshot(releases: [old])
        }
        await root.upcoming.refresh(scope: root.releaseScope, namespace: nil, force: true, isCurrent: { true }) {
            UpcomingFeedSnapshot(releases: [new], failedSourceCount: 1, requestsFailed: true)
        }
        XCTAssertTrue(root.upcoming.releases.contains { $0.id == old.id })
        let input = session.widgetInput(in: root, scope: scope)
        XCTAssertEqual(input.upcoming?.map(\.id), [new.id])
        await session.publishWidgets(input, in: root)
        let snapshot = try XCTUnwrap(store.loadCurrent())
        let card = try XCTUnwrap(snapshot.watching.first)
        let tap = try XCTUnwrap(HomeWidgetStore.link(scope: scope, cardID: card.id))
        let links = session.mediaLinks
        links.receive(tap, in: session)
        let pending = try XCTUnwrap(links.widgetRequest(in: session))
        let wasOffline = OfflineMode.shared.isEnabled
        defer { OfflineMode.shared.setEnabled(wasOffline) }
        OfflineMode.shared.setEnabled(true)
        XCTAssertNil(session.homeWidgetScope)
        await links.resolveWidget(pending, in: session) { _ in XCTFail() }
        XCTAssertNil(links.request)
        OfflineMode.shared.setEnabled(false)
        links.receive(tap, in: session)
        let oldRequest = try XCTUnwrap(links.widgetRequest(in: session))
        session.addProfile(named: "Other", sourceIDs: [root.account.id])
        XCTAssertFalse(root.active)
        XCTAssertNil(store.loadCurrent())
        let viewer = try XCTUnwrap(session.viewer)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        let otherScope = try XCTUnwrap(session.homeWidgetScope)
        XCTAssertNotEqual(otherScope, scope)
        session.homeWidgets.authorize(otherScope)
        await session.publishWidgets(input, in: root)
        XCTAssertNil(store.loadCurrent())
        await links.resolveWidget(oldRequest, in: session) { _ in XCTFail() }
        XCTAssertNil(links.request)
    }

    private func wait(_ message: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail(message)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
