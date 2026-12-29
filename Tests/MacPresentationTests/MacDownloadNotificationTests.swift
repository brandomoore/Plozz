import AppKit
import CoreModels
@testable import DownloadRuntime
@testable import EnginePlozzigenMac
import FeatureAuthCore
@testable import MediaDownloads
import PlaybackSelectionKit
import SharedRendering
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

    func testDownloadActivityEstimatesOnlyKnownRunningTransfers() throws {
        func transfer(_ id: String, status: DownloadStatus = .downloading) -> DownloadedMediaRecord {
            DownloadedMediaRecord(identity: .sameItemID(id), sourceKind: .managedHTTP, status: status,
                                  localFileName: "\(id).mp4", bytesDownloaded: 0, totalBytes: 1_000,
                                  snapshot: .init(title: id, kind: .movie))
        }
        let start = Date(timeIntervalSince1970: 10)
        var records = [transfer("one"), transfer("two"), transfer("done", status: .completed), transfer("failed", status: .failed)]
        var sampler = DownloadTransferSampler()
        sampler.update(records, now: start)
        XCTAssertNil(DownloadTransferSummary(records: records, metrics: sampler.metrics).remaining)
        records[0].bytesDownloaded = 100
        records[1].bytesDownloaded = 300
        sampler.update(records, now: start.addingTimeInterval(2))
        let activity = DownloadTransferSummary(records: records, metrics: sampler.metrics)
        XCTAssertEqual(activity.transfers.count, 2)
        XCTAssertTrue(activity.isRunning)
        XCTAssertEqual(activity.bytesPerSecond, 200)
        XCTAssertEqual(activity.remaining, 8)
        records[1].totalBytes = nil
        XCTAssertNil(DownloadTransferSummary(records: records, metrics: sampler.metrics).remaining)
        records[1].totalBytes = 1_000
        for status in [DownloadStatus.queued, .preparing, .paused] {
            records[1].status = status
            let partial = DownloadTransferSummary(records: records, metrics: sampler.metrics)
            XCTAssertEqual(partial.transfers.count, 2)
            XCTAssertEqual(partial.bytesPerSecond, 50)
            XCTAssertNil(partial.remaining)
        }
        records[0].status = .paused
        let paused = DownloadTransferSummary(records: records, metrics: sampler.metrics)
        XCTAssertEqual(paused.transfers.count, 2)
        XCTAssertFalse(paused.isRunning)
        XCTAssertEqual(paused.bytesPerSecond, 0)
    }

    @Observable fileprivate final class DownloadNavigation {
        var path = NavigationPath()
    }

    private struct DownloadsFixture: View {
        let source: MacDownloads
        @Binding var path: NavigationPath
        let stack = UUID()

        var body: some View {
            NavigationSplitView(columnVisibility: .constant(.detailOnly)) {
                Color.clear.toolbar(removing: .sidebarToggle)
            } detail: {
                NavigationStack(path: $path) {
                    MacDownloadsView(downloads: source)
                }
                .environment(\.macBrowserPath, $path)
            }
            .background {
                MacPageBackground()
                MacPageTransition(stack: stack, depth: path.count)
            }
        }
    }

    private func back(_ window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "[", charactersIgnoringModifiers: "[", isARepeat: false, keyCode: 33))
        if window.performKeyEquivalent(with: event) { return }
        let button = try XCTUnwrap(window.toolbar?.visibleItems?.first {
            $0.label.contains("Back") || $0.toolTip?.contains("Back") == true
        })
        if let action = button.action {
            XCTAssertTrue(NSApp.sendAction(action, to: button.target, from: button))
        } else {
            let view = try XCTUnwrap(button.view)
            let bounds = view.convert(view.bounds, to: nil)
            try queueClick(window, at: .init(x: bounds.midX, y: bounds.midY))
        }
    }

    func testDownloadSettingsOpensFromEmptyLibraryAndBackReturnsToDownloads() async throws {
        let (session, _, _, _) = try fixture()
        let source = try XCTUnwrap(session.library?.downloads)
        let host = NSHostingView(rootView: NavigationStack { MacDownloadsView(downloads: source) }
            .background { MacPageBackground() }
            .environment(session).environment(\.locale, Locale(identifier: "en_US"))
            .transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = backgroundFixturePanel(size: .init(width: 720, height: 600))
        window.contentView = host
        defer { window.close() }
        window.orderBack(nil)
        _ = try await renderedPoint("No Downloads", in: host, capture: "Downloads-Empty")
        let title = try await renderedPoint("Downloads", in: host)
        try queueClick(window, at: .init(x: host.bounds.maxX - MacPageLayout.inset - 14, y: title.y))
        _ = try await renderedPoint("Ask Each Time", in: host, capture: "Download-Settings")
        try back(window)
        _ = try await renderedPoint("No Downloads", in: host)
    }

    func testDownloadedMoviesAndEpisodesOpenTheirOwnDetailsAndPlayThePinnedVersionOffline() async throws {
        let wasOffline = OfflineMode.shared.isEnabled
        defer { OfflineMode.shared.setEnabled(wasOffline) }
        let art = LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay { Image(systemName: "sailboat.fill").font(.largeTitle).foregroundStyle(.white) }
            .frame(width: 640, height: 360)
        let image = try XCTUnwrap(ImageRenderer(content: art).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("/Images/") {
                return .init(headers: ["Content-Type": "image/tiff"], body: image)
            }
            if request.target.contains("Ids=episode") {
                return .json(#"{"Items":[{"Id":"episode","Name":"First Light","Type":"Episode","SeriesName":"Beyond","SeriesId":"show","ParentIndexNumber":1,"IndexNumber":1,"Overview":"The journey begins.","BackdropImageTags":["sea"],"SpecialFeatureCount":0,"LocalTrailerCount":0,"RunTimeTicks":350000000}]}"#)
            }
            if request.target.contains("Ids=movie") {
                return .json(#"{"Items":[{"Id":"movie","Name":"At Sea","Type":"Movie","Overview":"Sailing the coast.","BackdropImageTags":["sea"],"SpecialFeatureCount":0,"LocalTrailerCount":0,"RunTimeTicks":350000000}]}"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let (session, _, _, state) = try fixture(address: await server.start())
        let owner = try XCTUnwrap(session.library)
        owner.viewer.spoilers.settings = .init(isEnabled: false)
        let storage = PlatformDownloadStorageLocator(subdirectory: "DownloadsFixture-\(UUID().uuidString)")
        let root = try storage.pinnedMediaDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try MacDownloads(library: owner, profileID: session.profileID, store: state, storageOverride: storage,
                                      observer: StaticDownloadNetworkObserver(.unsatisfied),
                                      notificationClient: DownloadNotificationClientStub())
        defer { session.closePlayer(); source.retire() }
        var movie = record(source)
        movie.snapshot.title = "At Sea"
        movie.snapshot.seriesTitle = nil
        movie.snapshot.seriesID = nil
        movie.snapshot.seasonNumber = nil
        movie.status = .completed
        var episode = record(source, id: "episode", batch: "batch")
        episode.snapshot.title = "First Light"
        episode.snapshot.seriesTitle = "Beyond"
        episode.snapshot.artworkFileName = "coast.tiff"
        episode.snapshot.episodeNumber = 1
        episode.versionLabel = "Cinema edition"
        episode.status = .completed
        let alternate = DownloadedMediaRecord(
            identity: episode.identity, versionID: "alternate", versionLabel: "Festival edition",
            sourceKind: .managedHTTP, status: .completed, managedHTTPSource: episode.managedHTTPSource,
            localFileName: "saved.mp4", snapshot: episode.snapshot)
        let folder = try storage.pinnedFolderURL(forKey: episode.identityKey)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try image.write(to: folder.appendingPathComponent("coast.tiff"))
        let file = try storage.pinnedFileURL(for: episode)
        try FileManager.default.copyItem(at: XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4")), to: file)
        try FileManager.default.createDirectory(at: storage.pinnedFolderURL(forKey: alternate.identityKey), withIntermediateDirectories: true)
        try image.write(to: storage.pinnedFolderURL(forKey: alternate.identityKey).appendingPathComponent("coast.tiff"))
        try FileManager.default.copyItem(at: file, to: storage.pinnedFileURL(for: alternate))
        _ = try await source.registry.beginDownloads([movie, alternate, episode])
        await source.reload()
        let window = backgroundFixturePanel(size: .init(width: 860, height: 640))
        defer { window.close() }
        @Bindable var navigation = DownloadNavigation()
        let path = $navigation.path
        let host = NSHostingView(rootView: NavigationStack(path: path) {
            MacDownloadsView(downloads: source)
        }.background { MacPageBackground() }.environment(\.macBrowserPath, path)
            .environment(session).transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        func checkTitle(_ title: String, record: DownloadedMediaRecord) async throws {
            try queueClick(window, at: await renderedPoint(title, in: host))
            let movie = record.snapshot.kind == .movie
            _ = try await renderedPoint(movie ? "Sailing the coast" : "The journey begins", in: host)
            let artDeadline = ContinuousClock.now + .seconds(4)
            while true {
                let frame = try await compositedFixture(window)
                let pixel = try XCTUnwrap(frame.colorAt(x: frame.pixelsWide / 2, y: frame.pixelsHigh / 5)?.usingColorSpace(.sRGB))
                if pixel.blueComponent - pixel.redComponent > 0.4 {
                    try captureControl(frame, name: movie ? "Downloads-Movie" : "Downloads-Episode")
                    break
                }
                guard ContinuousClock.now < artDeadline else { return XCTFail("Detail artwork did not load for \(title)") }
            }
            XCTAssertNil(session.player)
            if !movie {
                let height = MacHero.detailHeight(width: host.bounds.width, viewport: host.bounds.height)
                try queueClick(window, at: .init(x: MacDetail.pageInset + 55, y: host.bounds.height - height + 42))
                let deadline = ContinuousClock.now + .seconds(5)
                while session.player == nil {
                    guard ContinuousClock.now < deadline else { return XCTFail("Play did not use the saved episode online") }
                    try await Task.sleep(for: .milliseconds(20))
                }
                let player = try XCTUnwrap(session.player)
                guard case .video(let request) = player.request else { return XCTFail("Expected local video") }
                XCTAssertEqual(request.item.selectedVersionID, record.versionID)
                XCTAssertEqual(request.streamURL, file)
                session.closePlayer()
                await player.stop()?.value
            }
            try back(window)
        }
        try await checkTitle("At Sea", record: movie)
        try queueClick(window, at: await renderedPoint("Beyond", in: host))
        _ = try await renderedPoint("Season 1", in: host)
        try await checkTitle("Cinema edition", record: episode)
        _ = try await renderedPoint("Season 1", in: host)
        try back(window)
        _ = try await renderedPoint("At Sea", in: host)
        session.setOfflineMode(true)
        XCTAssertTrue(session.offlineMode)
        let offline = NSHostingView(rootView: NavigationStack { MacDownloadsView(downloads: source) }
            .environment(session).transaction { $0.disablesAnimations = true })
        offline.sizingOptions = []
        window.contentView = offline
        try queueClick(window, at: await renderedPoint("Beyond", in: offline))
        try queueClick(window, at: await renderedPoint("Cinema edition", in: offline))
        _ = try await renderedPoint("Cinema edition", in: offline)
        let artDeadline = ContinuousClock.now + .seconds(4)
        while true {
            let frame = try renderedShelf(offline)
            let scale = window.backingScaleFactor
            let pixel = try XCTUnwrap(frame.colorAt(x: Int(100 * scale), y: Int(100 * scale))?.usingColorSpace(.sRGB))
            if pixel.blueComponent - pixel.redComponent > 0.4 { break }
            guard ContinuousClock.now < artDeadline else { return XCTFail("Saved file artwork did not appear offline") }
            try await Task.sleep(for: .milliseconds(25))
        }
        let play = try await renderedPoint("Play", in: offline, capture: "Mac-Downloads-Offline-Episode")
        XCTAssertNil(session.player)
        try queueClick(window, at: play)
        let deadline = ContinuousClock.now + .seconds(5)
        while session.player == nil {
            guard ContinuousClock.now < deadline else { return XCTFail("Local Play did not open the pinned episode") }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard case .video(let request) = try XCTUnwrap(session.player).request else { return XCTFail("Expected local video") }
        XCTAssertEqual(request.item.id, episode.snapshot.sourceItemID)
        XCTAssertEqual(request.item.selectedVersionID, episode.versionID)
        XCTAssertEqual(request.streamURL, file)
    }

    func testDownloadsShowsPinnedSeriesArtAndAggregateProgressInCompactWindow() async throws {
        let (session, _, _, state) = try fixture()
        let owner = try XCTUnwrap(session.library)
        owner.viewer.spoilers.settings = .init(isEnabled: true, mode: .placeholder)
        let storage = PlatformDownloadStorageLocator(subdirectory: "DownloadsFixture-\(UUID().uuidString)")
        let root = try storage.pinnedMediaDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try MacDownloads(library: owner, profileID: session.profileID, store: state,
                                      storageOverride: storage, observer: StaticDownloadNetworkObserver(.unsatisfied),
                                      notificationClient: DownloadNotificationClientStub())
        defer { source.retire() }
        func pin(_ item: DownloadedMediaRecord, title: String, hue: Double,
                 status: DownloadStatus, episode: Int? = nil) async throws {
            var item = item
            item.status = status
            item.pauseReason = status == .paused ? .manual : nil
            item.totalBytes = 2_000_000_000
            item.bytesDownloaded = status == .completed ? 2_000_000_000 : 1_000_000_000
            item.snapshot.episodeNumber = episode
            item.snapshot.seriesTitle = episode == nil ? nil : title
            item.snapshot.seriesID = episode == nil ? nil : title
            if episode == nil { item.snapshot.title = title }
            let folder = try storage.pinnedFolderURL(forKey: item.identityKey)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let cover = HomePreviewArtwork().frame(width: 320, height: 180).hueRotation(.degrees(hue))
            let data = try XCTUnwrap(ImageRenderer(content: cover).nsImage?.tiffRepresentation)
            try data.write(to: folder.appending(path: "cover.tiff"))
            if episode == nil || item.snapshot.isPlayed == true { item.snapshot.artworkFileName = "cover.tiff" }
            else { item.snapshot.posterArtworkFileName = "cover.tiff" }
            try await source.registry.beginDownload(item)
        }
        try await pin(record(source, id: "orchard", batch: "orchard"), title: "The Orchard", hue: -94,
                      status: .completed, episode: 1)
        try await pin(record(source, id: "sky"), title: "Night Sky", hue: 47, status: .paused)
        try await pin(record(source, id: "sea"), title: "Across the Sea", hue: -47, status: .completed)
        var first = record(source, id: "first", batch: "show")
        first.snapshot.isPlayed = true
        first.snapshot.title = "Into the Mist"
        first.versionLabel = "1080p"
        try await pin(first, title: "The Crossing", hue: 0, status: .completed, episode: 1)
        var last = record(source, id: "last", batch: "show", season: 2)
        last.snapshot.artworkFileName = "still.tiff"
        last.versionLabel = "Hidden finale"
        try await pin(last, title: "The Crossing", hue: 180, status: .downloading, episode: 2)
        // The first episode names a missing file. The second has a spoiler still and a safe orange poster.
        let firstCover = try storage.pinnedFolderURL(forKey: first.identityKey).appending(path: "cover.tiff")
        let hiddenStill = try storage.pinnedFolderURL(forKey: last.identityKey).appending(path: "still.tiff")
        try FileManager.default.moveItem(at: firstCover, to: hiddenStill)
        await source.reload()
        let window = backgroundFixturePanel(size: .init(width: 540, height: 580))
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        defer { window.close() }
        owner.viewer.appearance.theme = .dark
        owner.viewer.appearance.gradientEnabled = true
        @Bindable var navigation = DownloadNavigation()
        let host = NSHostingView(rootView: DownloadsFixture(source: source, path: $navigation.path)
            .environment(session).macAppearance(owner.viewer.appearance)
            .environment(\._accessibilityReduceMotion, false))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        let active = try await renderedPoint("Active downloads: 2", in: host)
        _ = try await renderedPoint("No speed limit", in: host)
        _ = try await renderedPoint("75%", in: host)
        let surface = try renderedShelf(host)
        func brightness(_ x: CGFloat) throws -> CGFloat {
            let scale = window.backingScaleFactor
            return try XCTUnwrap(surface.colorAt(x: Int(x * scale), y: Int((host.bounds.height - active.y) * scale))?
                .usingColorSpace(.sRGB)).brightnessComponent
        }
        let lift = try brightness(MacPageLayout.inset + 10) - brightness(MacPageLayout.inset - 8)
        XCTAssertGreaterThan(lift, 0.015, "The summary should lighten the dark page, not cover it with a dark panel")
        XCTAssertLessThan(lift, 0.09)
        let deadline = ContinuousClock.now + .seconds(4)
        var showsCover = false
        repeat {
            let image = try renderedShelf(host)
            let scale = image.pixelsWide / Int(host.bounds.width)
            for y in stride(from: 165, to: 300, by: 4) {
                let color = try XCTUnwrap(image.colorAt(x: 75 * scale, y: y * scale)?.usingColorSpace(.sRGB))
                if color.redComponent - color.blueComponent > 0.12 {
                    showsCover = true
                    try captureControl(await compositedFixture(window), name: "Mac-Downloads-Compact")
                    break
                }
            }
            if showsCover { break }
            try await Task.sleep(for: .milliseconds(30))
        } while ContinuousClock.now < deadline
        XCTAssertTrue(showsCover, "No spoiler-safe pinned sibling artwork appeared in the library")

        window.setContentSize(.init(width: 1220, height: 780))
        source.settings.policy.maximumBytesPerSecond = 3_125_000
        _ = try await renderedPoint("25 Mbps limit", in: host)
        _ = try await renderedPoint("The Orchard", in: host)
        try captureControl(await compositedFixture(window), name: "Mac-Downloads-Wide")
        func recognizedLabels() throws -> [String] {
            let request = VNRecognizeTextRequest()
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: XCTUnwrap(renderedShelf(host).cgImage)).perform([request])
            return request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
        }
        let labels = try recognizedLabels()
        for redundant in ["Downloaded", "Resume All", "Remove", "Play"] {
            XCTAssertFalse(labels.contains { $0.contains(redundant) }, "\(redundant) was visible: \(labels)")
        }
        try FileManager.default.copyItem(at: hiddenStill, to: firstCover)
        await source.reload(refreshingArtwork: true)
        let show = try await renderedPoint("The Crossing", in: host)
        try await choose("Remove Show", inspect: { menu in
            XCTAssertNotNil(menu.item(withTitle: "Pause Show"))
        }) {
            try queueClick(window, at: CGPoint(x: host.bounds.maxX - MacPageLayout.inset - 22, y: show.y - 22))
        }
        try await waitForSheet(window, open: true)
        try XCTUnwrap(window.attachedSheet).cancelOperation(nil)
        try await waitForSheet(window, open: false)
        XCTAssertTrue(navigation.path.isEmpty)
        // The native column dissolves without moving the retained scroll view.
        var hit = host.hitTest(host.convert(show, from: nil))
        while let view = hit, !(view.superview is NSSplitView) { hit = view.superview }
        let column = try XCTUnwrap(hit?.layer)
        func checkTransition() async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            var blended = false
            while ContinuousClock.now < deadline {
                if let fade = column.animation(forKey: kCATransition) as? CATransition,
                   fade.beginTime == 0 || column.convertTime(CACurrentMediaTime(), from: nil) < fade.beginTime + fade.duration {
                    XCTAssertEqual(fade.type, .fade)
                    XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(column.presentation()).sublayerTransform))
                    blended = true
                } else if blended { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("The Downloads page did not finish dissolving")
        }
        try queueClick(window, at: show)
        try await checkTransition()
        _ = try await renderedPoint("Season 1", in: host)
        _ = try await renderedPoint("Season 2", in: host)
        let firstEpisode = try await renderedPoint("Into the Mist", in: host)
        let secondEpisode = try await renderedPoint("Episode 2", in: host)
        XCTAssertEqual(navigation.path.count, 1)
        let page = try recognizedLabels()
        XCTAssertEqual(page.count(where: { $0.contains("The Crossing") }), 1, "\(page)")
        XCTAssertFalse(page.contains { $0.contains("Private title") || $0.contains("Hidden finale") || $0.contains("Across the Sea") })
        _ = try await renderedPoint("1080p", in: host)
        let episodeDeadline = ContinuousClock.now + .seconds(4)
        while true {
            let image = try renderedShelf(host)
            let scale = window.backingScaleFactor
            func cover(at point: CGPoint) throws -> NSColor {
                try XCTUnwrap(image.colorAt(x: Int((MacPageLayout.inset + 30) * scale), y: Int((host.bounds.height - point.y) * scale))?
                    .usingColorSpace(.sRGB))
            }
            let blue = try cover(at: firstEpisode)
            let orange = try cover(at: secondEpisode)
            if blue.blueComponent - blue.redComponent > 0.12, orange.redComponent - orange.blueComponent > 0.12 {
                try captureControl(await compositedFixture(window), name: "Mac-Downloads-Episodes")
                break
            }
            guard ContinuousClock.now < episodeDeadline else { return XCTFail("Missing pinned episode cover") }
            try await Task.sleep(for: .milliseconds(30))
        }
        let season = try await renderedPoint("Season 2", in: host)
        try await choose("Remove Season", inspect: { menu in
            XCTAssertNotNil(menu.item(withTitle: "Pause"))
        }) {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: .rightMouseDown, location: season, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        try await waitForSheet(window, open: true)
        try XCTUnwrap(window.attachedSheet).cancelOperation(nil)
        try await waitForSheet(window, open: false)
        XCTAssertEqual(navigation.path.count, 1)
        try queueClick(window, at: await renderedPoint("Edit", in: host))
        try queueClick(window, at: await renderedPoint("Select All", in: host))
        _ = try await renderedPoint("Selected: 2", in: host)
        try captureControl(await compositedFixture(window), name: "Mac-Downloads-Show-Editing")
        try queueClick(window, at: await renderedPoint("Remove Selected", in: host))
        try await waitForSheet(window, open: true)
        let confirmation = try XCTUnwrap(window.attachedSheet)
        _ = try await renderedPoint("Remove 2 Downloads", in: XCTUnwrap(confirmation.contentView))
        confirmation.cancelOperation(nil)
        try await waitForSheet(window, open: false)
        XCTAssertEqual(source.records.count, 5)
        try queueClick(window, at: await renderedPoint("Done", in: host))
        _ = try await renderedPoint("Edit", in: host)
        try back(window)
        try await checkTransition()
        _ = try await renderedPoint("Across the Sea", in: host)
        XCTAssertTrue(navigation.path.isEmpty)
        try queueClick(window, at: await renderedPoint("Pause All", in: host))
        let pauseDeadline = ContinuousClock.now + .seconds(4)
        while await source.registry.record(forKey: last.identityKey)?.status != .paused {
            guard ContinuousClock.now < pauseDeadline else { return XCTFail("Pause All did not pause the active episode") }
            try await Task.sleep(for: .milliseconds(20))
        }
        await source.reload()
        _ = try await renderedPoint("Resume All", in: host)
        XCTAssertEqual(source.records.count(where: { $0.status == .paused }), 2)
        owner.viewer.appearance.theme = .light
        _ = try await renderedPoint("Resume All", in: host)
        try captureControl(await compositedFixture(window), name: "Mac-Downloads-Light")
        try queueClick(window, at: await renderedPoint("Edit", in: host))
        try queueClick(window, at: await renderedPoint("Select All", in: host))
        _ = try await renderedPoint("Selected: 5", in: host)
        XCTAssertNil(session.player)
    }

    func testDownloadChooserGroupsSeasonsAndUpdatesSelectedFileCount() async throws {
        let art = LinearGradient(colors: [.teal, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay { Image(systemName: "water.waves").font(.largeTitle).foregroundStyle(.white) }
            .frame(width: 320, height: 180)
        let data = try XCTUnwrap(ImageRenderer(content: art).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { _ in .init(headers: ["Content-Type": "image/tiff"], body: data) }
        addTeardownBlock { await server.stop() }
        let address = try await server.start()
        let (session, _, _, _) = try fixture(address: address)
        let owner = try XCTUnwrap(session.library)
        owner.viewer.spoilers.settings = .init(isEnabled: false)
        let titles = ["The Crossing", "The Harbour", "New Shores"]
        let items = titles.enumerated().map { index, title in
            var item = MediaItem(id: "episode-\(index)", title: title, kind: .episode,
                                 seasonNumber: index < 2 ? 1 : 2, episodeNumber: index < 2 ? index + 1 : 1)
            item.sourceAccountID = owner.account.id
            item.seriesID = "show"
            item.posterURL = address.appendingPathComponent("still")
            item.versions = [.init(id: item.id, width: 1920, height: 1080, sizeBytes: 1_500_000_000)]
            if index == 0 {
                item.versions.append(.init(id: "alternate", width: 3840, height: 2160, sizeBytes: 3_000_000_000))
            }
            return item
        }
        let selection = EpisodeDownloadSelection(items: items, preferences: owner.viewer.versionPreferences, capabilities: .detected())
        let window = offscreenWindow(size: .init(width: 540, height: 500))
        defer { window.close() }
        let host = NSHostingView(rootView: MacDownloadPicker(
            selection: selection, qualities: [.original, .hd1080, .hd720], quality: .constant(.original),
            submit: { _ in XCTFail("Changing the selection must not start a transfer") })
            .background(ThemePalette.dark.backgroundBase)
            .environment(session).environment(\.colorScheme, .dark).environment(\.themePalette, .dark))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        _ = try await renderedPoint("Season 2", in: host)
        _ = try await renderedPoint("Selected: 3", in: host)
        let episode = try await renderedPoint("The Crossing", in: host)
        let deadline = ContinuousClock.now + .seconds(4)
        while true {
            let image = try renderedShelf(host)
            let scale = window.backingScaleFactor
            let pixel = try XCTUnwrap(image.colorAt(x: Int(78 * scale), y: Int((host.bounds.height - episode.y) * scale))?
                .usingColorSpace(.sRGB))
            if pixel.blueComponent - pixel.redComponent > 0.3 {
                try captureControl(image, name: "Mac-Download-Chooser")
                break
            }
            guard ContinuousClock.now < deadline else { return XCTFail("Missing chooser thumbnail") }
            try await Task.sleep(for: .milliseconds(30))
        }
        try queueClick(window, at: episode)
        let alternate = selection.episodes[0].recommendedID == selection.episodes[0].options[0].id ? "Version 2" : "Version 1"
        try queueClick(window, at: await renderedPoint(alternate, in: host))
        _ = try await renderedPoint("Selected: 4", in: host, capture: "Mac-Download-Versions")
        try queueClick(window, at: await renderedPoint("Done", in: host))
        _ = try await renderedPoint("2 versions selected", in: host)
        try queueClick(window, at: await renderedPoint("Deselect All", in: host))
        _ = try await renderedPoint("Selected: 0", in: host)
        try queueClick(window, at: await renderedPoint("Select All", in: host))
        _ = try await renderedPoint("Selected: 3", in: host)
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
