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
        let request = source.notifications.request(for: notice)
        try await registry.acknowledgeNotification(notice.id)
        let info = request.content.userInfo
        XCTAssertFalse(request.content.title.contains("Private title"))
        XCTAssertNil(DownloadNotificationBridge.target(actionIdentifier: UNNotificationDismissActionIdentifier,
                                                       requestIdentifier: request.identifier, userInfo: info))
        return try XCTUnwrap(DownloadNotificationBridge.target(actionIdentifier: UNNotificationDefaultActionIdentifier,
                                                                requestIdentifier: request.identifier, userInfo: info))
    }

    private func deliverySource(_ owner: MacLibrary, client: DownloadNotificationClientStub) throws -> MacDownloads {
        let source = try MacDownloads(library: owner, profileID: owner.profileID,
                                      store: DurableLocalStateStore(secureStore: InMemorySecureStore()),
                                      observer: StaticDownloadNetworkObserver(), notificationClient: client)
        addTeardownBlock { @MainActor in source.retire() }
        return source
    }

    func testFirstPermissionDecisionDrainsAllActiveCatalogsExactlyOnce() async throws {
        let (session, _, _, _) = try fixture()
        let server = MediaServer(id: "second", name: "Second", baseURL: try XCTUnwrap(URL(string: "https://second.invalid")),
                                 provider: .jellyfin)
        session.choosingServer = true
        try session.connect(.init(server: server, userID: "owner", userName: "Owner", deviceID: "test", accessToken: "fixture"))
        let root = try XCTUnwrap(session.library)
        let client = DownloadNotificationClientStub(authorization: .notDetermined)
        let sources = try ([root] + root.additional).map { try deliverySource($0, client: client) }
        XCTAssertEqual(sources.count, 2)
        let settings = root.viewer.downloadSettings
        client.beforeDecision = { [self] in
            for source in sources {
                let item = record(source)
                try await source.registry.beginDownload(item)
                try await source.registry.markCompleted(identityKey: item.identityKey, totalBytes: 10)
                await source.notifications.deliverPending()
                let waiting = await source.registry.pendingNotifications()
                XCTAssertEqual(waiting.count, 1)
            }
        }
        defer { client.beforeDecision = nil }
        await settings.updateNotifications(for: sources, requestPermission: true)
        XCTAssertEqual(client.permissionRequests, 1)
        XCTAssertEqual(client.requests.count, 2)
        let catalogs = client.requests.compactMap { DownloadNotificationTarget(userInfo: $0.content.userInfo)?.catalog }
        XCTAssertEqual(Set(catalogs), Set(sources.map(\.catalog)))
        for source in sources {
            let remaining = await source.registry.pendingNotifications()
            XCTAssertTrue(remaining.isEmpty)
            await source.notifications.deliverPending()
        }
        XCTAssertEqual(client.attemptedIdentifiers.count, 2)
    }

    func testUndecidedDeliveryRechecksOptOutRemovalDenialAndRetirement() async throws {
        enum Change: CaseIterable { case optOut, remove, deny, retire }
        for change in Change.allCases {
            let (session, _, _, _) = try fixture()
            let client = DownloadNotificationClientStub(authorization: .notDetermined)
            let source = try deliverySource(XCTUnwrap(session.library), client: client)
            let item = record(source)
            try await source.registry.beginDownload(item)
            try await source.registry.markCompleted(identityKey: item.identityKey, totalBytes: 10)
            await source.notifications.deliverPending()
            client.grantsPermission = change != .deny
            client.beforeDecision = {
                switch change {
                case .optOut: source.settings.preferences.notifiesOnStandaloneCompletion = false
                case .remove: try await source.registry.remove(identityKey: item.identityKey)
                case .deny: break
                case .retire: source.retire()
                }
            }
            await source.settings.updateNotifications(for: [source], requestPermission: true)
            client.beforeDecision = nil
            XCTAssertEqual(client.permissionRequests, 1)
            XCTAssertTrue(client.requests.isEmpty, "\(change)")
            let pending = await source.registry.pendingNotifications()
            XCTAssertEqual(pending.count, change == .retire ? 1 : 0, "\(change)")
        }
    }

    func testFailedSchedulingAfterGrantRetriesWithTheSameIdentifier() async throws {
        let (session, _, _, _) = try fixture()
        let client = DownloadNotificationClientStub(authorization: .notDetermined)
        let source = try deliverySource(XCTUnwrap(session.library), client: client)
        let item = record(source)
        try await source.registry.beginDownload(item)
        try await source.registry.markCompleted(identityKey: item.identityKey, totalBytes: 10)
        await source.notifications.deliverPending()
        client.failsNextAdd = true
        await source.settings.updateNotifications(for: [source], requestPermission: true)
        let pending = await source.registry.pendingNotifications()
        XCTAssertEqual(pending.count, 1)
        XCTAssertTrue(client.requests.isEmpty)
        await source.notifications.deliverPending()
        XCTAssertEqual(client.requests.count, 1)
        XCTAssertEqual(client.attemptedIdentifiers.count, 2)
        XCTAssertEqual(Set(client.attemptedIdentifiers).count, 1)
        let remaining = await source.registry.pendingNotifications()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testGrantRacingAnUndecidedStatusReadDoesNotStrandTheNotice() async throws {
        let (session, _, _, _) = try fixture()
        let client = DownloadNotificationClientStub(authorization: .notDetermined)
        let source = try deliverySource(XCTUnwrap(session.library), client: client)
        let item = record(source)
        try await source.registry.beginDownload(item)
        try await source.registry.markCompleted(identityKey: item.identityKey, totalBytes: 10)
        let reading = expectation(description: "Maintenance captured undecided status")
        var resume: CheckedContinuation<Void, Never>?
        client.beforeAuthorization = {
            await withCheckedContinuation { continuation in
                resume = continuation
                reading.fulfill()
            }
        }
        let maintenance = Task { await source.notifications.deliverPending() }
        await fulfillment(of: [reading], timeout: 2)
        client.beforeAuthorization = nil
        client.beforeDecision = { resume?.resume(); resume = nil }
        await source.settings.updateNotifications(for: [source], requestPermission: true)
        await maintenance.value
        XCTAssertEqual(client.requests.count, 1)
        let remaining = await source.registry.pendingNotifications()
        XCTAssertTrue(remaining.isEmpty)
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

    private func verifyHiddenDownloads(
        _ session: MacSession, defaults: UserDefaults, root: MacLibrary, target: DownloadNotificationTarget,
        destination: DownloadNotificationDestination, showing text: String, excluding other: String? = nil
    ) async throws {
        root.hero.settings.isEnabled = false
        MacNavigationPlan(library: root).apply(.hide, to: NavigationLibraryLayout.downloadsKey)
        XCTAssertFalse(MacNavigationPlan(library: root).destinations.contains(.downloads))
        let layout = root.viewer.navigation.libraryLayout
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
            try await renderedDownload(text, in: window, session: session, excluding: other)
            let presentation = try XCTUnwrap(session.downloadNotifications.presentation)
            XCTAssertEqual(presentation.target, target)
            XCTAssertEqual(presentation.destination, destination)
            XCTAssertEqual(root.viewer.navigation.libraryLayout, layout)
            XCTAssertNil(session.claimDownloadTab(in: root))
            XCTAssertNil(session.claimDownloadRoute(presentation.id))
            XCTAssertNil(session.player)
            XCTAssertNil(session.failure)
        }
    }

    private func renderedDownload(_ text: String, in window: NSWindow, session: MacSession,
                                  excluding other: String?) async throws {
        let host = try XCTUnwrap(window.contentView)
        let deadline = ContinuousClock.now + .seconds(6)
        var labels = [String]()
        repeat {
            try await Task.sleep(for: .milliseconds(50))
            let image = try renderedShelf(host)
            let request = VNRecognizeTextRequest()
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
            labels = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
            if session.downloadPresentationID != nil, labels.contains(text),
               !session.offlineMode || labels.contains(where: { $0.hasSuffix("Offline Mode") }),
               other.map({ !labels.contains($0) }) ?? true { return }
        } while ContinuousClock.now < deadline
        XCTFail("Expected \(text) in the selected catalog, offline=\(session.offlineMode): \(labels)")
    }

    func testMountedNotificationRevealsDownloadedEpisodesOnlineAndOfflineWithoutPinningDownloads() async throws {
        let wasOffline = OfflineMode.shared.isEnabled
        defer { OfflineMode.shared.setEnabled(wasOffline) }
        let server = try LoopbackHTTPServer { _ in .json(#"{"Items":[],"TotalRecordCount":0}"#) }
        addTeardownBlock { await server.stop() }
        let (session, defaults, _, _) = try fixture(address: await server.start())
        let root = try XCTUnwrap(session.library)
        let source = try XCTUnwrap(root.downloads)
        let target = try await click(source, records: [
            record(source, id: "first", batch: "show"), record(source, id: "last", batch: "show", season: 2)
        ])
        try await verifyHiddenDownloads(session, defaults: defaults, root: root, target: target,
                                        destination: .show(id: "series:show", seasonID: nil), showing: "Season 2")
    }

    func testMountedSecondaryCatalogNeverFallsBackToIdenticalPrimaryDownload() async throws {
        let wasOffline = OfflineMode.shared.isEnabled
        defer { OfflineMode.shared.setEnabled(wasOffline) }
        let first = try LoopbackHTTPServer { _ in .json(#"{"Items":[],"TotalRecordCount":0}"#) }
        let second = try LoopbackHTTPServer { _ in .json(#"{"Items":[],"TotalRecordCount":0}"#) }
        addTeardownBlock { await first.stop(); await second.stop() }
        let (session, defaults, _, _) = try fixture(address: await second.start())
        let secondaryID = try XCTUnwrap(session.library?.account.id)
        let server = MediaServer(id: UUID().uuidString, name: "Summit", baseURL: try await first.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(.init(server: server, userID: "owner", userName: "Owner", deviceID: "test", accessToken: "fixture"))
        let root = try XCTUnwrap(session.library)
        let primary = try XCTUnwrap(root.downloads)
        let secondary = try XCTUnwrap(root.source(secondaryID)?.downloads)
        XCTAssertEqual(root.downloadSources.count, 2)
        XCTAssertTrue(root.downloadSources.first === primary)
        var summit = record(primary)
        summit.snapshot.title = "Summit Edition"
        var harbor = record(secondary)
        harbor.snapshot.title = "Harbor Edition"
        harbor.createdAt = summit.createdAt
        let control = try await click(primary, records: [summit])
        let target = try await click(secondary, records: [harbor])
        XCTAssertEqual(target.identityKey, control.identityKey)
        XCTAssertEqual(target.recordCreatedAt, control.recordCreatedAt)
        XCTAssertNotEqual(target.catalog, control.catalog)
        await primary.reload()
        await secondary.reload()
        let expected = DownloadNotificationDestination.item(identityKey: harbor.identityKey, createdAt: harbor.createdAt)
        XCTAssertEqual(DownloadNotificationDestination.resolve(target, records: primary.records), expected)
        XCTAssertEqual(DownloadNotificationDestination.resolve(target, records: secondary.records), expected)
        try await verifyHiddenDownloads(session, defaults: defaults, root: root, target: target,
                                        destination: expected, showing: harbor.snapshot.title, excluding: summit.snapshot.title)
        let opened = MacDownloadRoute(target: target, generation: secondary.generation, destination: expected)
        XCTAssertTrue(opened.source(in: session) === secondary)
        let profile = try XCTUnwrap(session.activeProfile)
        try MacHousehold(session: session).edit(profile).save(
            in: session, name: profile.name, selected: [primary.account.id], kids: false
        )
        XCTAssertFalse(secondary.available)
        let remaining = try XCTUnwrap(session.library)
        let survivor = try XCTUnwrap(remaining.downloads)
        await survivor.reload()
        XCTAssertEqual(remaining.downloadSources.map(\.catalog), [primary.catalog])
        XCTAssertEqual(DownloadNotificationDestination.resolve(target, records: survivor.records), expected)
        XCTAssertNil(opened.source(in: session))
        for offline in [true, false] {
            session.setOfflineMode(offline)
            XCTAssertEqual(session.offlineMode, offline)
            session.downloadNotifications.receive(target)
            session.advanceDownloadNotification()
            XCTAssertNil(session.downloadNotifications.pending)
            XCTAssertNil(session.downloadPresentationID)
            XCTAssertNil(session.claimDownloadTab(in: remaining))
            XCTAssertNotNil(session.failure)
            session.failure = nil
            session.downloadNotifications.receive(control)
            session.advanceDownloadNotification()
            let id = try XCTUnwrap(session.claimDownloadTab(in: remaining))
            let route = try XCTUnwrap(session.claimDownloadRoute(id))
            XCTAssertTrue(route.source(in: session) === survivor)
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
        let failed = source.notifications.request(for: .init(kind: .failed, record: movie))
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
