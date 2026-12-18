import AppKit
import CoreModels
@testable import DownloadRuntime
import FeatureAuthCore
@testable import MediaDownloads
import SwiftUI
import UserNotifications
import Vision
import XCTest
@testable import AppShellMac

@MainActor
final class MacDownloadNotificationTests: XCTestCase {
    private func fixture(address: URL? = nil) throws -> (MacSession, UserDefaults, AccountStore, DurableLocalStateStore) {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = AccountStore(secureStore: InMemorySecureStore())
        let state = try DurableLocalStateStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults, initialVolume: 0, localState: state)
        addTeardownBlock { @MainActor in
            session.library?.deactivate()
            defaults.removePersistentDomain(forName: suite)
        }
        session.restore { store }
        session.choosingServer = true
        let server = MediaServer(id: suite, name: "Library", baseURL: try XCTUnwrap(address ?? URL(string: "https://example.invalid")),
                                 provider: .jellyfin)
        try session.connect(.init(server: server, userID: "viewer", userName: "Viewer", deviceID: suite, accessToken: "fixture"))
        let viewer = try XCTUnwrap(session.viewer)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        return (session, defaults, store, state)
    }

    private func record(_ source: MacDownloads, id: String = "movie", batch: String? = nil,
                        season: Int = 1) -> DownloadedMediaRecord {
        let account = source.account
        return DownloadedMediaRecord(
            identity: .external(source: "tmdb", value: id), versionID: "version",
            batchID: batch, batchExpectedCount: batch == nil ? nil : 2,
            sourceKind: .managedHTTP,
            managedHTTPSource: .init(provider: account.server.provider, accountID: account.id, itemID: id),
            localFileName: "saved.mp4",
            snapshot: .init(title: "Private title", kind: batch == nil ? .movie : .episode,
                            sourceAccountID: account.id, sourceItemID: id, sourceUserID: account.userID,
                            seriesTitle: "Series", seriesID: "show", seasonNumber: season)
        )
    }

    private func click(_ source: MacDownloads, records: [DownloadedMediaRecord]) async throws -> DownloadNotificationTarget {
        let registry = source.registry
        _ = try await registry.beginDownloads(records)
        for record in records { try await registry.markCompleted(identityKey: record.identityKey, totalBytes: 100) }
        let notices = await registry.pendingNotifications()
        let notice = try XCTUnwrap(notices.last)
        let request = source.notificationRequest(for: notice)
        try await registry.acknowledgeNotification(notice.id)
        let info = request.content.userInfo
        XCTAssertFalse(request.content.title.contains("Private title"))
        XCTAssertNil(DownloadNotificationBridge.target(actionIdentifier: UNNotificationDismissActionIdentifier,
                                                       requestIdentifier: request.identifier, userInfo: info))
        return try XCTUnwrap(DownloadNotificationBridge.target(actionIdentifier: UNNotificationDefaultActionIdentifier,
                                                                requestIdentifier: request.identifier, userInfo: info))
    }

    func testColdClickWaitsForRestoreAndCatalogThenOpensOnce() async throws {
        let (original, defaults, store, state) = try fixture()
        let source = try XCTUnwrap(original.library?.downloads)
        let movie = record(source)
        let target = try await click(source, records: [movie])
        original.library?.deactivate()
        let navigation = DownloadNotificationNavigation.shared
        defer { navigation.cancelPending() }
        let complete = expectation(description: "Received click on the main actor")
        complete.assertForOverFulfill = true
        DownloadNotificationDelegate.complete(target: target) { complete.fulfill() }
        await fulfillment(of: [complete], timeout: 3)
        let session = MacSession(defaults: defaults, initialVolume: 0, localState: state, downloadNotifications: navigation)
        defer { session.library?.deactivate() }
        session.advanceDownloadNotification()
        XCTAssertEqual(navigation.pending?.target, target)
        session.restore { store }
        let root = try XCTUnwrap(session.library)
        session.advanceDownloadNotification()
        XCTAssertNil(navigation.presentation)
        await root.downloads?.reload()
        session.advanceDownloadNotification()
        XCTAssertEqual(navigation.presentation?.destination, .item(identityKey: movie.identityKey, createdAt: movie.createdAt))
        let id = try XCTUnwrap(session.claimDownloadTab(in: root))
        XCTAssertNotNil(session.claimDownloadRoute(id))
        XCTAssertNil(session.claimDownloadTab(in: root))
        XCTAssertNil(session.claimDownloadRoute(id))
        XCTAssertNil(session.player)
    }

    func testWarmBatchWaitsForPresentationAndUsesOnlyItsOwnCatalog() async throws {
        let (session, _, _, _) = try fixture()
        let root = try XCTUnwrap(session.library)
        let source = try XCTUnwrap(root.downloads)
        let first = record(source, id: "first", batch: "season")
        let last = record(source, id: "last", batch: "season")
        let target = try await click(source, records: [first, last])
        try await source.registry.remove(identityKey: last.identityKey)
        await source.reload()
        let show = try XCTUnwrap(DownloadLibrary.make(from: source.records).shows.first)
        let navigation = session.downloadNotifications
        session.importing = true
        navigation.receive(target)
        session.advanceDownloadNotification()
        XCTAssertNil(navigation.presentation)
        session.importing = false
        session.advanceDownloadNotification()
        let destination = DownloadNotificationDestination.show(id: show.id, seasonID: try XCTUnwrap(show.seasons.first?.id))
        XCTAssertEqual(navigation.presentation?.destination, destination)
        let id = try XCTUnwrap(session.claimDownloadTab(in: root))
        let route = try XCTUnwrap(session.claimDownloadRoute(id))
        XCTAssertTrue(route.source(in: session) === source)
        navigation.receive(target)
        session.advanceDownloadNotification()
        let nextID = try XCTUnwrap(session.claimDownloadTab(in: root))
        XCTAssertNil(session.claimDownloadRoute(id))
        source.invalidateRequests()
        XCTAssertNil(session.claimDownloadRoute(nextID))
        XCTAssertNil(route.source(in: session))

        var payload = try XCTUnwrap(target.userInfo["plozz.download"] as? [String: Any])
        payload["catalog"] = "another-source"
        navigation.receive(try XCTUnwrap(.init(userInfo: ["plozz.download": payload])))
        session.advanceDownloadNotification()
        XCTAssertNil(session.claimDownloadTab(in: root))
        XCTAssertNotNil(session.failure)
    }

    func testMountedNotificationRevealsDownloadedEpisodesOnlineAndOfflineWithoutPinningDownloads() async throws {
        let server = try LoopbackHTTPServer { _ in .json(#"{"Items":[],"TotalRecordCount":0}"#) }
        addTeardownBlock { await server.stop() }
        let (session, defaults, _, _) = try fixture(address: await server.start())
        let root = try XCTUnwrap(session.library)
        let source = try XCTUnwrap(root.downloads)
        let target = try await click(source, records: [
            record(source, id: "first", batch: "show"), record(source, id: "last", batch: "show", season: 2)
        ])
        root.hero.settings.isEnabled = false
        MacNavigationPlan(library: root).apply(.hide, to: NavigationLibraryLayout.downloadsKey)
        let layout = root.viewer.navigation.libraryLayout
        let wasOffline = OfflineMode.shared.isEnabled
        defer { OfflineMode.shared.setEnabled(wasOffline) }
        let window = offscreenWindow(size: .init(width: 1040, height: 680))
        defer { window.close() }
        let host = NSHostingView(rootView: MacRootView(session: session).defaultAppStorage(defaults)
            .transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        session.downloadNotifications.receive(target)
        window.contentView = host
        window.orderBack(nil)
        for offline in [false, true] {
            if offline {
                session.setOfflineMode(true)
                session.downloadNotifications.receive(target)
            }
            XCTAssertEqual(session.offlineMode, offline)
            let deadline = ContinuousClock.now + .seconds(6)
            var labels = [String]()
            repeat {
                try await Task.sleep(for: .milliseconds(50))
                let image = try renderedShelf(host)
                let request = VNRecognizeTextRequest()
                request.usesLanguageCorrection = false
                try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
                labels = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
                if session.downloadPresentationID != nil, labels.contains("Season 2"),
                   !offline || labels.contains(where: { $0.hasSuffix("Offline Mode") }) { break }
            } while ContinuousClock.now < deadline
            XCTAssertNil(session.failure)
            XCTAssertEqual(session.downloadNotifications.presentation?.destination, .show(id: "series:show", seasonID: nil))
            XCTAssertTrue(labels.contains("Season 2"), "offline=\(offline): \(labels)")
            if offline { XCTAssertTrue(labels.contains(where: { $0.hasSuffix("Offline Mode") }), "\(labels)") }
            XCTAssertEqual(root.viewer.navigation.libraryLayout, layout)
            XCTAssertNil(session.claimDownloadTab(in: root))
        }
    }

    func testLockedViewerCancellationAndLaterExplicitClick() async throws {
        let (session, _, _, _) = try fixture()
        let source = try XCTUnwrap(session.library?.downloads)
        let target = try await click(source, records: [record(source)])
        try await session.setProfilePIN("1234")
        session.lockCurrentProfile()
        let navigation = session.downloadNotifications
        navigation.receive(target)
        session.advanceDownloadNotification()
        let prompt = try XCTUnwrap(session.unlockRequest)
        session.advanceDownloadNotification()
        XCTAssertEqual(session.unlockRequest?.id, prompt.id)
        XCTAssertNil(navigation.presentation)
        session.cancelProfileUnlock()
        session.select(profile: target.profileID)
        try await session.unlock(XCTUnwrap(session.unlockRequest), pin: "1234")
        let root = try XCTUnwrap(session.library)
        await root.downloads?.reload()
        session.advanceDownloadNotification()
        XCTAssertNil(session.claimDownloadTab(in: root))
        navigation.receive(target)
        session.advanceDownloadNotification()
        XCTAssertNotNil(session.claimDownloadTab(in: root))
    }

    func testSwitchingFromAnotherViewerRequiresTheTargetPINAndFreshDownloads() async throws {
        let (session, _, _, _) = try fixture()
        let source = try XCTUnwrap(session.library?.downloads)
        let target = try await click(source, records: [record(source)])
        try await session.setProfilePIN("1234")
        session.addProfile(named: "Other")
        let other = try XCTUnwrap(session.viewer)
        try session.moveSetup(other, to: .lockOffer)
        try session.moveSetup(other, to: nil)
        let outgoing = try XCTUnwrap(session.library)
        await outgoing.downloads?.reload()
        session.downloadNotifications.receive(target)
        session.advanceDownloadNotification()
        XCTAssertTrue(session.viewer === other)
        XCTAssertNil(session.claimDownloadTab(in: outgoing))
        let prompt = try XCTUnwrap(session.unlockRequest)
        XCTAssertEqual(prompt.profile.id, target.profileID)
        try await session.unlock(prompt, pin: "1234")
        session.advanceDownloadNotification()
        XCTAssertNil(session.downloadPresentationID)
        let root = try XCTUnwrap(session.library)
        await root.downloads?.reload()
        session.advanceDownloadNotification()
        XCTAssertNil(session.claimDownloadTab(in: outgoing))
        let id = try XCTUnwrap(session.claimDownloadTab(in: root))
        let route = try XCTUnwrap(session.claimDownloadRoute(id))
        XCTAssertTrue(route.source(in: session) === root.downloads)
        session.profiles.setActiveAccountIDs([], forProfile: target.profileID)
        XCTAssertNil(route.source(in: session))
    }

    func testRemovedViewerReplacedRecordAndFailedNotificationDoNotRoute() async throws {
        let (session, _, _, _) = try fixture()
        let root = try XCTUnwrap(session.library)
        let source = try XCTUnwrap(root.downloads)
        var movie = record(source)
        let target = try await click(source, records: [movie])
        let navigation = session.downloadNotifications
        let failed = source.notificationRequest(for: .init(kind: .failed, record: movie))
        XCTAssertTrue(failed.content.userInfo.isEmpty)
        try await source.registry.remove(identityKey: movie.identityKey)
        movie.createdAt.addTimeInterval(1)
        _ = try await click(source, records: [movie])
        await source.reload()
        navigation.receive(target)
        session.advanceDownloadNotification()
        XCTAssertNil(navigation.presentation)
        XCTAssertNotNil(session.failure)
        session.failure = nil
        navigation.receive(.init(profileID: "retired", notice: .init(kind: .completed, record: movie), catalog: source.catalog))
        session.advanceDownloadNotification()
        XCTAssertTrue(navigation.profileUnavailable)
        XCTAssertNil(navigation.pending)
        XCTAssertNil(session.claimDownloadTab(in: root))
        XCTAssertTrue(session.library === root)
    }
}
