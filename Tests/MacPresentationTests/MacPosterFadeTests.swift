import AppKit
@testable import AppShellMac
import CoreModels
import FeatureAuthCore
import MediaDownloads
import SharedRendering
import SwiftUI
import Synchronization
import XCTest

@MainActor
final class MacPosterFadeTests: XCTestCase {
    func testRefreshMetadataReplacesMountedPoster() async throws {
        let phase = Mutex(0)
        let images = try [Color.red, .green, .blue].map {
            try XCTUnwrap(ImageRenderer(content: $0.frame(width: 80, height: 120)).nsImage?.tiffRepresentation)
        }
        let server = try LoopbackHTTPServer { request in
            let index = phase.withLock { $0 }
            guard request.method == "GET" else { return .init(status: 405) }
            if request.target.contains("Ids=film") {
                let tag = index >= 2 ? "second" : "first"
                let tags = index == 3 ? "{}" : #"{"Primary":"\#(tag)"}"#
                return .json(#"{"Items":[{"Id":"film","Name":"Film \#(index)","Type":"Movie","ImageTags":\#(tags)}]}"#)
            }
            if request.target.hasPrefix("/Items/film/Images/Primary") {
                let image = request.target.contains("second") ? 2 : min(index, 1)
                return .init(headers: ["Content-Type": "image/tiff"], body: images[image])
            }
            return .init(status: 404)
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let session = try makeSession(base)
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        let item = try await root.provider.item(id: "film").taggingSource(root.account.id)
        let target = try XCTUnwrap(MacProviderActionTarget(item: item, root: root) { true })
        let poster = MacPoster(item: item).frame(width: 180).environment(session)
        let window = offscreenWindow(size: CGSize(width: 180, height: 320))
        defer { window.close() }
        let host = NSHostingView(rootView: poster)
        window.contentView = host
        window.orderBack(nil)
        let snapshot = ContinuousClock.now
        var alias = item
        alias.watchlistAliasID = MediaAliasID()
        alias.backdropURL = item.posterURL
        var selection = MacEpisodeArtwork(hero: alias, session: session)
        for index in 0...4 {
            phase.withLock { $0 = index }
            if index > 0 { try await target.perform(.refreshMetadata) { true } }
            let latest = MacEpisodeArtwork(hero: alias, session: session)
            if index == 1 { XCTAssertNotEqual(latest, selection) }
            selection = latest
            let refreshed = root.refreshedItem(item, since: snapshot)
            XCTAssertEqual(refreshed.title, "Film \(index)")
            XCTAssertEqual(refreshed.posterURL == nil, index == 3)
            XCTAssertEqual(root.refreshedItem(item.taggingSource("other"), since: snapshot), item.taggingSource("other"))
            var sibling = item
            sibling.id = "other"
            XCTAssertEqual(root.refreshedItem(sibling, since: snapshot), sibling)
            let expected = min(index, 2)
            let deadline = ContinuousClock.now + .seconds(5)
            while true {
                let color = try synchronousPixel(host)
                let channels = [color.redComponent, color.greenComponent, color.blueComponent]
                let matches = channels[expected] > 0.45 && channels[expected] - channels[(expected + 1) % 3] > 0.25
                if matches == (index != 3) { break }
                guard ContinuousClock.now < deadline else { return XCTFail("Poster phase \(index): \(channels)") }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        for phaseIndex in [5, 0] {
            phase.withLock { $0 = phaseIndex }
            let newer = try await root.provider.item(id: "film").taggingSource(root.account.id)
            XCTAssertEqual(root.refreshedItem(newer, since: .now).title, "Film \(phaseIndex)")
        }
        let restored = try await root.provider.item(id: "film").taggingSource(root.account.id)
        XCTAssertEqual(restored, item)
        let reopened = NSHostingView(rootView: MacPoster(item: restored).frame(width: 180).environment(session))
        window.contentView = reopened
        let deadline = ContinuousClock.now + .seconds(5)
        while true {
            let color = try synchronousPixel(reopened)
            if max(color.redComponent, color.greenComponent) > color.blueComponent + 0.25 { break }
            guard ContinuousClock.now < deadline else { return XCTFail("Reopened poster kept the previous refresh") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private final class ArtworkStorage: DownloadStorageLocating {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let calls = Mutex((total: 0, main: 0))

        func pinnedMediaDirectory() throws -> URL {
            calls.withLock {
                $0.total += 1
                if Thread.isMainThread { $0.main += 1 }
            }
            return root
        }
    }

    func testEnqueuePinsMovieAndSpoilerSafeSeriesArtBeforeMediaFinishes() async throws {
        let wasOffline = OfflineMode.shared.isEnabled
        defer { OfflineMode.shared.setEnabled(wasOffline) }
        let gate = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish() }
        let endpoint = MacPlaybackTests.OriginalFixture()
        let show = try XCTUnwrap(ImageRenderer(content: Color.green.frame(width: 90, height: 120)).nsImage?.tiffRepresentation)
        let still = try XCTUnwrap(ImageRenderer(content: Color.red.frame(width: 160, height: 90)).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            switch request.target.prefix(while: { $0 != "?" }) {
            case "/Users/u/Items/fixture":
                return .json(#"{"Id":"fixture","Name":"Coast","Type":"Movie","RunTimeTicks":350000000}"#)
            case "/Users/u/Items/alternate":
                return .json(#"{"Id":"alternate","Name":"Summit","Type":"Episode","RunTimeTicks":350000000}"#)
            case "/Users/u/Items" where request.target.contains("Ids=ridge"):
                return .json(#"{"Items":[{"Id":"ridge","Name":"Ridge","Type":"Series","ImageTags":{"Primary":"one"}}]}"#)
            case "/Items/ridge/Images/Primary", "/movie":
                return .init(headers: ["Content-Type": "image/tiff"], body: show)
            case "/still":
                return .init(headers: ["Content-Type": "image/tiff"], body: still)
            case let path where path.hasPrefix("/Videos/"):
                for await _ in gate.stream { break }
                return .init(status: 503)
            default:
                return await endpoint.response(request, media: Data())
            }
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let session = try makeSession(base)
        let owner = try XCTUnwrap(session.library)
        let storage = ArtworkStorage()
        let downloads = try MacDownloads(library: owner, profileID: session.profileID,
            store: DurableLocalStateStore(secureStore: InMemorySecureStore()), storageOverride: storage,
            observer: StaticDownloadNetworkObserver(), notificationClient: DownloadNotificationClientStub())
        defer {
            downloads.retire()
            owner.deactivate()
            try? FileManager.default.removeItem(at: storage.root)
        }
        let episode = MediaItem(id: "alternate", title: "Summit", kind: .episode, parentTitle: "Ridge",
            seasonNumber: 1, episodeNumber: 2, seriesID: "ridge", posterURL: base.appendingPathComponent("still"),
            seriesPosterURL: base.appendingPathComponent("still").appending(queryItems: [.init(name: "width", value: "500")]))
        let movie = MediaItem(id: "fixture", title: "Coast", kind: .movie, posterURL: base.appendingPathComponent("movie"))
        await downloads.save([(episode, nil), (movie, nil)], quality: .original)
        XCTAssertNil(downloads.failure)
        let deadline = ContinuousClock.now + .seconds(5)
        while downloads.records.count != 2 || !downloads.records.contains(where: { $0.status == .downloading })
            || !downloads.records.allSatisfy({
                downloads.artwork(for: $0) != nil && downloads.artwork(for: $0, role: .poster) != nil
            }) {
            guard ContinuousClock.now < deadline else { return XCTFail("Artwork waited for media completion") }
            try await Task.sleep(for: .milliseconds(20))
            await downloads.reload()
        }
        let records = downloads.records
        XCTAssertEqual(Set(records.map(\.status)), [.queued, .downloading])
        let saved = try XCTUnwrap(records.first { $0.snapshot.kind == .episode })
        func pixel(_ role: PinnedMediaSnapshot.ArtworkRole) throws -> NSColor {
            let url = try XCTUnwrap(downloads.artwork(for: saved, role: role))
            XCTAssertTrue(url.isFileURL)
            XCTAssertEqual(saved.snapshot.artworkFileName(for: role), url.lastPathComponent)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url)))
            return try XCTUnwrap(bitmap.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB))
        }
        XCTAssertGreaterThan(try pixel(.poster).greenComponent, 0.4)
        XCTAssertGreaterThan(try pixel(.landscape).redComponent, 0.7)
        XCTAssertEqual(storage.calls.withLock { $0.main }, 0)
        await downloads.queue.suspendScheduling()
        gate.continuation.finish()
        for record in records { try await downloads.queue.cancelAndRemove(identityKey: record.identityKey) }
    }

    func testActiveDownloadRepairsMissingArtOnceAcrossProgressUpdates() async throws {
        let wasOffline = OfflineMode.shared.isEnabled
        defer { OfflineMode.shared.setEnabled(wasOffline) }
        let image = try XCTUnwrap(ImageRenderer(content: Color.green.frame(width: 90, height: 120)).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("Ids=film") {
                return .json(#"{"Items":[{"Id":"film","Name":"Coast","Type":"Movie","ImageTags":{"Primary":"one"}}]}"#)
            }
            if request.target.hasPrefix("/Items/film/Images/Primary") {
                return .init(headers: ["Content-Type": "image/tiff"], body: image)
            }
            return .init(status: 404)
        }
        addTeardownBlock { await server.stop() }
        let session = try makeSession(try await server.start())
        let owner = try XCTUnwrap(session.library)
        let storage = ArtworkStorage()
        let downloads = try MacDownloads(library: owner, profileID: session.profileID,
            store: DurableLocalStateStore(secureStore: InMemorySecureStore()), storageOverride: storage,
            observer: StaticDownloadNetworkObserver(), notificationClient: DownloadNotificationClientStub())
        defer {
            downloads.retire()
            owner.deactivate()
            try? FileManager.default.removeItem(at: storage.root)
        }
        let record = DownloadedMediaRecord(identity: .sameItemID("film"), sourceKind: .managedHTTP, status: .downloading,
            managedHTTPSource: .init(provider: .jellyfin, accountID: owner.account.id, itemID: "film"),
            localFileName: "saved.mp4", bytesDownloaded: 18, totalBytes: 100,
            snapshot: .init(title: "Coast", kind: .movie, sourceAccountID: owner.account.id,
                            sourceItemID: "film", sourceUserID: owner.account.userID, artworkFileName: "missing.jpg"))
        _ = try await downloads.registry.beginDownload(record)
        await downloads.refreshArtwork()
        let repaired = try XCTUnwrap(downloads.records.first)
        let file = try XCTUnwrap(downloads.artwork(for: repaired))
        XCTAssertTrue(file.isFileURL)
        XCTAssertEqual(repaired.status, .downloading)
        XCTAssertEqual(repaired.bytesDownloaded, 18)
        let calls = storage.calls.withLock { $0.total }
        for amount in 19...30 {
            try await downloads.registry.updateProgress(identityKey: record.identityKey, bytesDownloaded: Int64(amount), totalBytes: 100)
            await downloads.reload()
            XCTAssertEqual(downloads.artwork(for: try XCTUnwrap(downloads.records.first)), file)
        }
        XCTAssertEqual(storage.calls.withLock { $0.total }, calls)
        let requests = await server.requests
        XCTAssertEqual(requests.filter { $0.target.contains("Ids=film") }.count, 1)
        XCTAssertFalse(requests.contains { $0.target.contains("/Videos/") })
    }

    func testReturningToDownloadsRepairsDeletedAndCorruptArtworkWithoutTouchingMedia() async throws {
        let wasOffline = OfflineMode.shared.isEnabled
        defer { OfflineMode.shared.setEnabled(wasOffline) }
        func image(_ color: Color) throws -> Data {
            try XCTUnwrap(ImageRenderer(content: color.frame(width: 160, height: 112)).nsImage?.tiffRepresentation)
        }
        let original = try image(Color(red: 1, green: 0, blue: 0))
        let replacement = try image(Color(red: 0, green: 1, blue: 0))
        let metadata = Mutex(0)
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("Ids=film") {
                let attempt = metadata.withLock { $0 += 1; return $0 }
                if attempt == 1 { return .init(status: 503) }
                return .json(#"{"Items":[{"Id":"film","Name":"Coast","Type":"Movie","ImageTags":{"Primary":"one"},"BackdropImageTags":["wide"]}]}"#)
            }
            if request.target.hasPrefix("/Items/film/Images/") {
                return .init(headers: ["Content-Type": "image/tiff"], body: replacement)
            }
            return .init(status: 404)
        }
        addTeardownBlock { await server.stop() }
        let session = try makeSession(try await server.start())
        let owner = try XCTUnwrap(session.library)
        let storage = ArtworkStorage()
        let downloads = try MacDownloads(library: owner, profileID: session.profileID,
                                         store: DurableLocalStateStore(secureStore: InMemorySecureStore()),
                                         storageOverride: storage, observer: StaticDownloadNetworkObserver(),
                                         notificationClient: DownloadNotificationClientStub())
        defer {
            downloads.retire()
            owner.deactivate()
            try? FileManager.default.removeItem(at: storage.root)
        }
        let media = Data("pinned movie".utf8)
        var record = DownloadedMediaRecord(identity: .sameItemID("film"), sourceKind: .managedHTTP, status: .completed,
            managedHTTPSource: .init(provider: .jellyfin, accountID: owner.account.id, itemID: "film"),
            localFileName: "saved.mp4", bytesDownloaded: Int64(media.count),
            snapshot: .init(title: "Coast", kind: .movie, sourceAccountID: owner.account.id, sourceItemID: "film",
                            sourceUserID: owner.account.userID, artworkFileName: "wide.png"))
        record.snapshot.posterArtworkFileName = "poster.png"
        record.snapshot.logoArtworkFileName = "logo.png"
        let folder = try storage.pinnedFolderURL(forKey: record.identityKey)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = try storage.pinnedFileURL(for: record)
        try media.write(to: file)
        for name in ["wide.png", "poster.png", "logo.png"] { try original.write(to: folder.appendingPathComponent(name)) }
        _ = try await downloads.registry.beginDownload(record)
        storage.calls.withLock { $0 = (0, 0) }
        let window = offscreenWindow(size: .init(width: 640, height: 440))
        defer { window.close() }
        func mount() -> NSView {
            let host = NSHostingView(rootView: NavigationStack { MacDownloadsView(downloads: downloads) }
                .environment(session).environment(\._accessibilityReduceMotion, true))
            host.sizingOptions = []
            window.contentView = host
            window.orderBack(nil)
            return host
        }
        func wait(_ message: String, until ready: () async throws -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while try await !ready() {
                guard ContinuousClock.now < deadline else {
                    XCTFail(message)
                    throw AppError.invalidResponse
                }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        func shows(_ host: NSView, green: Bool) throws -> Bool {
            let bitmap = try capture(host)
            let scale = bitmap.pixelsWide / 640
            for y in stride(from: 90, to: 300, by: 4) {
                let color = try XCTUnwrap(bitmap.colorAt(x: 66 * scale, y: y * scale)?.usingColorSpace(.sRGB))
                let difference = color.greenComponent - color.redComponent
                if green ? difference > 0.35 : difference < -0.35 { return true }
            }
            return false
        }
        let first = mount()
        try await wait("The pinned thumbnail did not render") { try shows(first, green: false) }
        XCTAssertEqual(metadata.withLock { $0 }, 0)
        let lookups = storage.calls.withLock { $0.total }
        for _ in 0..<100 { XCTAssertNotNil(downloads.artwork(for: record)) }
        XCTAssertEqual(storage.calls.withLock { $0.total }, lookups)
        window.contentView = nil
        try FileManager.default.removeItem(at: folder.appendingPathComponent("wide.png"))
        try Data("corrupt".utf8).write(to: folder.appendingPathComponent("poster.png"))
        OfflineMode.shared.setEnabled(true)
        _ = mount()
        try await wait("Offline revisit retained invalid artwork") {
            downloads.artwork(for: record) == nil && downloads.artwork(for: record, role: .poster) == nil
        }
        XCTAssertEqual(metadata.withLock { $0 }, 0)
        window.contentView = nil
        OfflineMode.shared.setEnabled(false)
        _ = mount()
        try await wait("The first online repair was not attempted") { await server.isIdle && metadata.withLock { $0 } == 1 }
        window.contentView = nil
        let returned = mount()
        try await wait("Returning did not repair both images") {
            guard let current = downloads.records.first else { return false }
            return downloads.artwork(for: current, role: .poster) != nil && downloads.artwork(for: current) != nil
        }
        try await wait("The repaired thumbnail did not replace the old image") { try shows(returned, green: true) }
        let repaired = try XCTUnwrap(downloads.records.first)
        XCTAssertEqual(repaired.status, .completed)
        XCTAssertEqual(repaired.bytesDownloaded, Int64(media.count))
        XCTAssertEqual(repaired.createdAt, record.createdAt)
        XCTAssertNil(downloads.artwork(for: record))
        XCTAssertNotNil(try NSImage(contentsOf: XCTUnwrap(downloads.artwork(for: repaired, role: .poster))))
        XCTAssertEqual(try Data(contentsOf: file), media)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("logo.png")), original)
        XCTAssertEqual(repaired.snapshot.logoArtworkFileName, "logo.png")
        XCTAssertEqual(storage.calls.withLock { $0.main }, 0)
        let requests = await server.requests
        XCTAssertEqual(metadata.withLock { $0 }, 2)
        XCTAssertFalse(requests.contains { $0.target.contains("/Videos/") || $0.target.contains("/Images/Logo") })
    }

    func testDownloadArtworkWaitsForAllowedNetworkAndRejectsRetiredViewer() async throws {
        let requested = expectation(description: "Loaded item awaiting its artwork")
        let gate = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish() }
        let bytes = try XCTUnwrap(ImageRenderer(content: Color.red.frame(width: 160, height: 90)).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("Ids=film") {
                return .json(#"{"Items":[{"Id":"film","Name":"Coast","Type":"Movie","ImageTags":{"Primary":"one"}}]}"#)
            }
            if request.target.hasPrefix("/Items/film/Images/Primary") {
                requested.fulfill()
                for await _ in gate.stream { break }
                return .init(headers: ["Content-Type": "image/tiff"], body: bytes)
            }
            return .init(status: 404)
        }
        addTeardownBlock { await server.stop() }
        let session = try makeSession(try await server.start())
        let owner = try XCTUnwrap(session.library)
        let storage = ArtworkStorage()
        let downloads = try MacDownloads(library: owner, profileID: session.profileID,
            store: DurableLocalStateStore(secureStore: InMemorySecureStore()), storageOverride: storage,
            observer: StaticDownloadNetworkObserver(.init(isSatisfied: true, isExpensive: true, isConstrained: false)),
            notificationClient: DownloadNotificationClientStub())
        defer {
            downloads.retire()
            session.library?.deactivate()
            try? FileManager.default.removeItem(at: storage.root)
        }
        let record = DownloadedMediaRecord(identity: .sameItemID("film"), sourceKind: .managedHTTP, status: .completed,
            managedHTTPSource: .init(provider: .jellyfin, accountID: owner.account.id, itemID: "film"),
            localFileName: "saved.mp4", snapshot: .init(title: "Coast", kind: .movie, sourceAccountID: owner.account.id,
                                                       sourceItemID: "film", sourceUserID: owner.account.userID))
        _ = try await downloads.registry.beginDownload(record)
        downloads.settings.policy.allowsExpensiveNetwork = false
        await downloads.refreshArtwork()
        let blocked = await server.requests
        XCTAssertTrue(blocked.isEmpty)
        downloads.settings.policy.allowsExpensiveNetwork = true
        let refresh = Task { await downloads.refreshArtwork() }
        await fulfillment(of: [requested], timeout: 5)
        session.addProfile(named: "Guest")
        XCTAssertFalse(owner.active)
        gate.continuation.finish()
        await refresh.value
        let saved = await downloads.registry.record(forKey: record.identityKey)
        XCTAssertEqual(saved?.snapshot, record.snapshot)
        XCTAssertEqual(storage.calls.withLock { $0.total }, 0)
    }

    func testSearchReservesPosterSlotsThenFadesInOnlyTheRequestedImage() async throws {
        let bytes = try XCTUnwrap(ImageRenderer(content: Color.white.frame(width: 160, height: 240))
            .nsImage?.tiffRepresentation)
        let results = AsyncStream.makeStream(of: Void.self)
        let artwork = AsyncStream.makeStream(of: Void.self)
        defer { results.continuation.finish(); artwork.continuation.finish() }
        let searching = expectation(description: "Search started")
        let fetching = expectation(description: "Poster requested")
        let server = try LoopbackHTTPServer { request in
            switch request.target.prefix(while: { $0 != "?" }) {
            case "/Users/u/Views":
                return .json(#"{"Items":[{"Id":"films","Name":"Films"}]}"#)
            case "/Users/u/Items" where request.target.contains("searchTerm=Midnight"):
                searching.fulfill()
                for await _ in results.stream { break }
                return .json(#"{"Items":[{"Id":"sun","Name":"Midnight Sun","Type":"Movie","ImageTags":{"Primary":"one"}}]}"#)
            case "/Items/sun/Images/Primary":
                fetching.fulfill()
                for await _ in artwork.stream { break }
                return .init(headers: ["Content-Type": "image/tiff"], body: bytes)
            default:
                return .json(#"{"Items":[]}"#)
            }
        }
        addTeardownBlock { await server.stop() }
        let session = try makeSession(try await server.start())
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        session.viewer?.cards.style = .borderless
        let search = MacSearchState()
        search.query = "Midnight"
        let host = NSHostingView(rootView: MacSearchResults(library: library, search: search, request: search.request(in: library))
            .environment(session).environment(\.macCardScale, 1).environment(\.colorScheme, .dark)
            .environment(\._accessibilityReduceMotion, false).background(Color.black))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 800, height: 560))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        func brightness(_ frame: NSBitmapImageRep, x: Int) throws -> CGFloat {
            let scale = frame.pixelsWide / 800
            return try XCTUnwrap(frame.colorAt(x: x * scale, y: 160 * scale)?.usingColorSpace(.sRGB)).brightnessComponent
        }
        await fulfillment(of: [searching], timeout: 5)
        let grid = try capture(host)
        let first = try brightness(grid, x: 96)
        XCTAssertGreaterThan(first, 0.04)
        XCTAssertGreaterThan(try brightness(grid, x: 704), 0.04, "Reserve the entire visible row")
        results.continuation.finish()
        await fulfillment(of: [fetching], timeout: 5)
        let pending = try capture(host)
        XCTAssertEqual(try brightness(pending, x: 96), first, accuracy: 0.05)
        XCTAssertLessThan(try brightness(pending, x: 704), 0.04, "Remove unused slots when results arrive")
        artwork.continuation.finish()
        var intermediate = false
        let deadline = ContinuousClock.now + .seconds(5)
        while true {
            let sample = try brightness(capture(host), x: 96)
            if sample > 0.96 { break }
            if sample > first + 0.08 { intermediate = true }
            guard ContinuousClock.now < deadline else { return XCTFail("Search poster stayed blank") }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(intermediate, "The Search poster skipped its first visible fade")
    }

    func testColdPosterFadesOverPlaceholderAndWarmRevisitPaintsImmediately() async throws {
        try await checkReveal(reduceMotion: false)
    }

    func testReducedMotionSkipsIntermediateFrames() async throws {
        try await checkReveal(reduceMotion: true)
    }

    func testHeroSkipsBlankLogoAndRecolorsBlackLetteringWithoutItsWhitePlate() async throws {
        let session = try makeSession(XCTUnwrap(URL(string: "https://fixture.invalid")))
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let blank = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tiff")
        let mark = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tiff")
        defer {
            try? FileManager.default.removeItem(at: blank)
            try? FileManager.default.removeItem(at: mark)
        }
        let plate = Color.white.frame(width: 200, height: 100)
        let letters = HStack(spacing: 40) {
            Color.black.frame(width: 40)
            Color.black.frame(width: 40)
        }.frame(height: 60)
        try XCTUnwrap(ImageRenderer(content: plate).nsImage?.tiffRepresentation).write(to: blank)
        try XCTUnwrap(ImageRenderer(content: plate.overlay { letters }).nsImage?.tiffRepresentation).write(to: mark)
        let window = offscreenWindow(size: CGSize(width: 320, height: 90))
        defer { window.close() }
        let host = NSHostingView(rootView: MacHeroWordmark(item: MediaItem(id: "mark", title: "", kind: .movie),
            area: .home, title: "", candidates: [.remote(blank), .remote(mark)],
            size: .default, backdrop: nil).foregroundStyle(.white).background(.black).environment(session))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            try await Task.sleep(for: .milliseconds(10))
            let frame = try capture(host)
            func red(_ x: Int) throws -> CGFloat {
                try XCTUnwrap(frame.colorAt(x: x * frame.pixelsWide / 320, y: frame.pixelsHigh / 2)?.usingColorSpace(.sRGB)).redComponent
            }
            if try red(30) > 0.9 && red(150) > 0.9 && red(90) < 0.1 { return }
        } while ContinuousClock.now < deadline
        let shot = try capture(host)
        add(XCTAttachment(image: NSImage(cgImage: try XCTUnwrap(shot.cgImage), size: host.bounds.size)))
        XCTFail("Expected two light strokes with the dark hero visible between them")
    }

    func testDelayedDetailFadesCastInUnlessMotionIsReduced() async throws {
        for reduced in [false, true] {
            let gate = AsyncStream.makeStream(of: Void.self)
            defer { gate.continuation.finish() }
            let server = try LoopbackHTTPServer { request in
                guard request.target.contains("Ids=bay") else { return .json("[]") }
                for await _ in gate.stream { break }
                return .json(#"{"Items":[{"Id":"bay","Name":"Bay","Type":"Movie","Genres":["Drama"],"People":[{"Id":"1","Name":"Alex","Type":"Actor"}]}]}"#)
            }
            addTeardownBlock { await server.stop() }
            let session = try makeSession(try await server.start())
            let library = try XCTUnwrap(session.library)
            defer { library.deactivate() }
            library.viewer.appearance.theme = .dark
            let movie = MediaItem(id: "bay", title: "Bay", kind: .movie).taggingSource(library.account.id)
            let size = CGSize(width: 900, height: 760)
            let window = offscreenWindow(size: size)
            defer { window.close() }
            let host = NSHostingView(rootView: MacDetail(library: library, item: movie)
                .background(.black).environment(session).macAppearance(library.viewer.appearance)
                .environment(\._accessibilityReduceMotion, reduced))
            host.sizingOptions = []
            window.contentView = host
            window.orderBack(nil)
            let requestDeadline = ContinuousClock.now + .seconds(4)
            while await !server.requests.contains(where: { $0.target.contains("Ids=bay") }) {
                guard ContinuousClock.now < requestDeadline else { return XCTFail("No detail request") }
                try await Task.sleep(for: .milliseconds(10))
            }
            let top = MacHero.detailHeight(width: size.width, viewport: size.height) + MacPageLayout.sectionSpacing
            func brightness(at y: CGFloat) throws -> CGFloat {
                let area = CGRect(x: MacPageLayout.inset, y: y, width: 110, height: 30)
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: area))
                host.cacheDisplay(in: area, to: bitmap)
                var peak: CGFloat = 0
                for y in stride(from: 0, to: bitmap.pixelsHigh, by: 3) {
                    for x in stride(from: 0, to: bitmap.pixelsWide, by: 3) {
                        let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
                        peak = max(peak, color?.redComponent ?? 0)
                    }
                }
                return peak
            }
            let genre = top - MacPageLayout.sectionSpacing - 24 - 36 - 12 - 24
            XCTAssertLessThan(try brightness(at: top), 0.1)
            XCTAssertLessThan(try brightness(at: genre), 0.1)
            gate.continuation.finish()
            var samples = [CGFloat]()
            var genres = [CGFloat]()
            let deadline = ContinuousClock.now + .seconds(3)
            repeat {
                try await Task.sleep(for: .milliseconds(10))
                samples.append(try brightness(at: top))
                genres.append(try brightness(at: genre))
            } while (samples.last ?? 0) < 0.85 && ContinuousClock.now < deadline
            XCTAssertGreaterThan(try XCTUnwrap(samples.last), 0.85)
            XCTAssertEqual(samples.contains { (0.1...0.8).contains($0) }, !reduced, "\(samples)")
            XCTAssertGreaterThan(try XCTUnwrap(genres.last), 0.85)
            XCTAssertFalse(genres.contains { (0.1...0.8).contains($0) }, "\(genres)")
        }
    }

    func testLateSeriesRowsFadeIndependentlyOfWindowSize() async throws {
        for size in [CGSize(width: 900, height: 800), CGSize(width: 1650, height: 1200)] {
            for reduced in [false, true] {
                try await checkSeriesRows(size: size, reduced: reduced)
            }
        }
    }

    private func checkSeriesRows(size: CGSize, reduced: Bool) async throws {
        let seasons = AsyncStream.makeStream(of: Void.self)
        let episodes = AsyncStream.makeStream(of: Void.self)
        defer { seasons.continuation.finish(); episodes.continuation.finish() }
        let art = try XCTUnwrap(ImageRenderer(content: LinearGradient(colors: [.teal, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay { Image(systemName: "water.waves").font(.largeTitle).foregroundStyle(.white) }
            .frame(width: 480, height: 270)).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("/Images/") { return .init(headers: ["Content-Type": "image/tiff"], body: art) }
            if request.target.contains("Ids=bay") {
                return .json(#"{"Items":[{"Id":"bay","Name":"Coastlines","Type":"Series","LocalTrailerCount":0,"SpecialFeatureCount":0}]}"#)
            }
            if request.target.contains("ParentId=bay") {
                for await _ in seasons.stream { break }
                return .json(#"{"Items":[{"Id":"one","Name":"Season 1","Type":"Season","IndexNumber":1},{"Id":"two","Name":"Season 2","Type":"Season","IndexNumber":2}]}"#)
            }
            if request.target.contains("/Shows/bay/Episodes") {
                for await _ in episodes.stream { break }
                return .json(#"{"Items":[{"Id":"pilot","SeriesId":"bay","Type":"Episode","Name":"First Light","Overview":"A new day on the shore.","ParentIndexNumber":1,"IndexNumber":1,"ImageTags":{"Primary":"one"}},{"Id":"second","SeriesId":"bay","Type":"Episode","Name":"Open Water","Overview":"Out past the headland.","ParentIndexNumber":1,"IndexNumber":2,"ImageTags":{"Primary":"two"}}]}"#)
            }
            return .json("[]")
        }
        addTeardownBlock { await server.stop() }
        let session = try makeSession(try await server.start())
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        library.viewer.appearance.theme = .dark
        let series = MediaItem(id: "bay", title: "Coastlines", kind: .series).taggingSource(library.account.id)
        let window = offscreenWindow(size: size)
        defer { window.close() }
        let host = NSHostingView(rootView: MacDetail(library: library, item: series)
            .background(.black).environment(session).macAppearance(library.viewer.appearance)
            .environment(\._accessibilityReduceMotion, reduced))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        let top = MacHero.detailHeight(width: size.width, viewport: size.height) + MacPageLayout.sectionSpacing
        for (target, gate, area) in [
            ("ParentId=bay", seasons, CGRect(x: MacPageLayout.inset + 110, y: top, width: 100, height: 40)),
            ("/Shows/bay/Episodes", episodes, CGRect(x: MacPageLayout.inset, y: top + 56, width: 50, height: 48))
        ] {
            let deadline = ContinuousClock.now + .seconds(4)
            while await !server.requests.contains(where: { $0.target.contains(target) }) {
                guard ContinuousClock.now < deadline else { return XCTFail("No request for \(target)") }
                try await Task.sleep(for: .milliseconds(10))
            }
            gate.continuation.finish()
            var samples = [CGFloat]()
            repeat {
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: area))
                host.cacheDisplay(in: area, to: bitmap)
                var peak: CGFloat = 0
                for y in stride(from: 0, to: bitmap.pixelsHigh, by: 3) {
                    for x in stride(from: 0, to: bitmap.pixelsWide, by: 3) {
                        peak = max(peak, bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 0)
                    }
                }
                samples.append(peak)
            } while (samples.last ?? 0) < 0.55 && ContinuousClock.now < deadline
            XCTAssertGreaterThan(try XCTUnwrap(samples.last), 0.55, "\(target) \(size)")
            XCTAssertEqual(samples.contains { (0.25...0.5).contains($0) }, !reduced, "\(target) \(size) \(samples.prefix(24))")
        }
    }

    func testDetailRevealsLateArtworkAndItsReflectionWithoutBlankingHomeOrReplayingWarmArt() async throws {
        for seeded in [false, true] {
            for reduced in [false, true] {
                try await checkDetailReveal(seeded: seeded, reduced: reduced)
            }
        }
    }

    private func checkDetailReveal(seeded: Bool, reduced: Bool) async throws {
        let gate = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish() }
        let requested = expectation(description: "Detail resolves independently of the Home image")
        func landscape(_ color: Color) -> some View {
            color.frame(width: 800, height: 450)
                .overlay(alignment: .topLeading) { Color.white.frame(width: 150, height: 24) }
        }
        let sky = landscape(Color(.sRGB, red: 0, green: 0, blue: 1))
        let blue = try XCTUnwrap(ImageRenderer(content: sky).nsImage?.tiffRepresentation)
        let portrait = try XCTUnwrap(ImageRenderer(content: Color.red.frame(width: 60, height: 90)).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            if request.target == "/portrait" { return .init(headers: ["Content-Type": "image/tiff"], body: portrait) }
            guard request.target == "/detail" else { return .json(#"{"Items":[]}"#) }
            requested.fulfill()
            for await _ in gate.stream { break }
            return .init(headers: ["Content-Type": "image/tiff"], body: blue)
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let session = try makeSession(base)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        var movie = MediaItem(id: "bay", title: "Bay", kind: .movie, backdropURL: base.appendingPathComponent("detail"))
            .taggingSource(library.account.id)
        if seeded {
            let poster = base.appendingPathComponent("portrait")
            _ = try await library.artwork.image(url: poster, maxPixels: 2560, library: library)
            movie.artworkSelections = [.init(placement: .detailBackdrop, references: [.remote(poster)])]
        }
        let home = MacHeroPicture(ImageRenderer(content: landscape(Color(.sRGB, red: 0, green: 1, blue: 0))).cgImage,
                                  .remote(base.appendingPathComponent("home")))
        let opening = MacHeroOpening(home, item: movie, session: session, locale: .current)
        let size = CGSize(width: 960, height: 640)
        let window = offscreenWindow(size: size)
        defer { window.close() }
        let view = ScrollView {
            MacHero(item: movie, detail: true, detailWidth: 800).padding(.leading, 160)
        }.background(.black).environment(session)
            .environment(\.macOpeningHero, seeded ? opening : nil)
            .environment(\.locale, Locale.current)
            .environment(\.macTransparencyPreference, .on)
            .environment(\._accessibilityReduceMotion, reduced)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        func samples(_ host: NSView) throws -> [NSColor] {
            let frame = try capture(host)
            let scale = frame.pixelsWide / Int(size.width)
            let positions: [Int]
            if #available(macOS 26, *) { positions = [80, 240] } else { positions = [240] }
            return try [40, 12].flatMap { y in
                try positions.map { try XCTUnwrap(frame.colorAt(x: $0 * scale, y: y * scale)?.usingColorSpace(.sRGB)) }
            }
        }
        await fulfillment(of: [requested], timeout: 5)
        let initial = try samples(host)
        let locations = initial.count / 2
        XCTAssertTrue(initial.allSatisfy { seeded ? $0.greenComponent > 0.4 : $0.brightnessComponent < 0.05 })
        gate.continuation.finish()
        let deadline = ContinuousClock.now + .seconds(5)
        var frames = [[NSColor]]()
        repeat {
            let colors = try samples(host)
            frames.append(colors)
            if colors.prefix(locations).allSatisfy({ $0.blueComponent - $0.greenComponent > 0.55 }) { break }
            guard ContinuousClock.now < deadline else { return XCTFail("Detail did not replace opening: \(initial) -> \(colors)") }
            try await Task.sleep(for: .milliseconds(12))
        } while true
        let revisit = NSHostingView(rootView: view)
        revisit.sizingOptions = []
        window.contentView = revisit
        let warm = try samples(revisit)
        for i in 0..<locations {
            let final = warm[i].blueComponent
            XCTAssertGreaterThan(final, 0.45, "Warm detail must be ready on the first frame")
            let intermediate = frames.contains {
                $0[i].blueComponent > initial[i].blueComponent + 0.06 && $0[i].blueComponent < final - 0.06
            }
            XCTAssertEqual(intermediate, !reduced, "seeded: \(seeded), reduced: \(reduced), sample: \(i)")
            if seeded {
                let white = locations + i
                let minimum = min(initial[white].brightnessComponent, warm[white].brightnessComponent)
                let darkest = try XCTUnwrap(frames.map { $0[white].brightnessComponent }.min())
                XCTAssertGreaterThan(darkest, minimum - 0.05, "The shared highlight dimmed during the dissolve")
            }
        }
    }

    func testClickingHomeArtworkOpensOneDetailBeforeMetadataWithTheSidebarCollapsed() async throws {
        try await checkHomeArtworkOpening(.movie)
    }

    func testScrolledHomeHeroAlignsOnPushAndBackUnlessMotionIsReduced() async throws {
        for reduced in [false, true] {
            try await checkHomeArtworkOpening(.movie, homeOffset: 64, reduced: reduced)
        }
    }

    func testSeasonHeroSkipsProvisionalArtworkAndRestoresHomeOnBack() async throws {
        try await checkHomeArtworkOpening(.season)
    }

    func testEpisodeHeroKeepsTheDisplayedSeriesBackdropUntilSeriesDetailsLoad() async throws {
        try await checkHomeArtworkOpening(.episode)
    }

    func testEpisodeStillDoesNotExposeACachedAlternateWhileOpeningItsSeries() async throws {
        try await checkHomeArtworkOpening(.episode, episodeStill: true)
    }

    private func checkHomeArtworkOpening(_ kind: MediaItemKind, episodeStill: Bool = false,
                                         homeOffset: CGFloat = 0, reduced: Bool = false) async throws {
        let gate = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish() }
        func landscape(_ color: Color) throws -> Data {
            try XCTUnwrap(ImageRenderer(content: color.frame(width: 800, height: 450)).nsImage?.tiffRepresentation)
        }
        let home = try landscape(Color(.sRGB, red: 0, green: 1, blue: 0))
        let stale = try landscape(Color(.sRGB, red: 1, green: 0, blue: 0))
        let alternate = try landscape(Color(.sRGB, red: 0, green: 0, blue: 1))
        let server = try LoopbackHTTPServer { request in
            if request.target == "/home" { return .init(headers: ["Content-Type": "image/tiff"], body: home) }
            if request.target == "/stale" { return .init(headers: ["Content-Type": "image/tiff"], body: stale) }
            if request.target.hasPrefix("/Items/bay/Images/Backdrop") {
                return .init(headers: ["Content-Type": "image/tiff"], body: alternate)
            }
            if request.target.contains("/LocalTrailers") || request.target.contains("/SpecialFeatures") { return .json("[]") }
            if request.target.contains("Ids=bay") {
                for await _ in gate.stream { break }
                let type = kind == .episode ? "Series" : kind.rawValue.capitalized
                return .json(#"{"Items":[{"Id":"bay","Name":"Bay","Type":"\#(type)","Overview":"The quiet coast.","BackdropImageTags":["new"]}]}"#)
            }
            return .json(#"{"Items":[]}"#)
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let session = try makeSession(base)
        session.choosingServer = false
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        library.viewer.heroBackground.settings.trailerSources = .off
        library.hero.settings.sources = kind == .season ? [.recentlyAdded] : [.continueWatching]
        library.hero.settings.autoAdvance = false
        library.loaded = true
        let url = base.appendingPathComponent("home")
        let provisional = base.appendingPathComponent("stale")
        _ = try await library.artwork.image(url: url, maxPixels: 2560, library: library)
        _ = try await library.artwork.image(url: provisional, maxPixels: 2560, library: library)
        var title = MediaItem(id: kind == .episode ? "pilot" : "bay", title: "Bay", kind: kind,
                              runtime: 5400, resumePosition: 600, backdropURL: url, sourceAccountID: library.account.id)
        if kind == .episode {
            library.cards.artwork.applyPreset(.online)
            title.seriesID = "bay"
            title.parentTitle = "Bay"
            title.backdropURL = nil
            title.fallbackArtworkURL = provisional
            if episodeStill { title.posterURL = url }
            else { title.seriesPosterURL = url }
            title.artworkSelections = [.init(placement: .homeHero, references: [.remote(url)])]
        } else {
            title.artworkSelections = [.init(placement: .detailBackdrop, references: [.remote(provisional)])]
        }
        if kind == .season { library.recent = [title] }
        else { library.continuing = [title] }
        let sidebar = MacSidebarPresentation()
        sidebar.columns = .detailOnly
        let window = keyboardFixtureWindow(size: .init(width: 960, height: 640))
        defer { window.close() }
        window.styleMask.insert(.fullSizeContentView)
        window.toolbarStyle = .unified
        let host = NSHostingView(rootView: MacBrowser(library: library, sidebar: sidebar)
            .environment(session).environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.macTransparencyPreference, .off).environment(\._accessibilityReduceMotion, reduced))
        host.sizingOptions = []
        window.contentView = host
        if homeOffset > 0 { window.alphaValue = 1 }
        window.orderBack(nil)
        func picture() throws -> NSColor {
            let frame = try capture(host)
            return try XCTUnwrap(frame.colorAt(x: frame.pixelsWide / 2, y: frame.pixelsHigh / 5)?.usingColorSpace(.sRGB))
        }
        let heading = kind == .season ? "Bay" : "Continue Watching"
        _ = try await renderedPoint(heading, in: host)
        if homeOffset > 0 {
            let root = try XCTUnwrap(heroScroll(in: host))
            root.documentView?.scroll(.init(x: 0, y: homeOffset))
            XCTAssertEqual(root.contentView.bounds.minY, homeOffset, accuracy: 1)
        }
        XCTAssertGreaterThan(try picture().greenComponent, 0.4)
        try click(window, at: .init(x: 480, y: 480))
        if homeOffset > 0 { try await checkAlignment(in: host, from: homeOffset, to: 0, reduced: reduced) }
        let deadline = ContinuousClock.now + .seconds(4)
        var requested = false
        repeat {
            guard ContinuousClock.now < deadline else { return XCTFail("Artwork did not open Details") }
            try await Task.sleep(for: .milliseconds(16))
            requested = await server.requests.contains { $0.target.contains("Ids=bay") }
            let color = try picture()
            if episodeStill {
                XCTAssertLessThan(color.redComponent - max(color.greenComponent, color.blueComponent), 0.25,
                                  "The parent seed flashed a provisional backdrop")
            } else if color.greenComponent - max(color.redComponent, color.blueComponent) <= 0.25 {
                return XCTFail("Home flashed the cached provisional backdrop or went blank: \(color)")
            }
        } while !requested || window.toolbar?.visibleItems?.contains(where: { $0.label == "Back" }) != true
        gate.continuation.finish()
        _ = try await renderedPoint("The quiet coast", in: host)
        let resolved = ContinuousClock.now + .seconds(4)
        while try picture().blueComponent < 0.55 {
            guard ContinuousClock.now < resolved else { return XCTFail("Details never selected its own backdrop") }
            try await Task.sleep(for: .milliseconds(16))
        }
        let back = try XCTUnwrap(window.toolbar?.visibleItems?.first { $0.label == "Back" }?.view)
        let rect = back.convert(back.bounds, to: nil)
        try queueClick(window, at: .init(x: rect.midX, y: rect.midY))
        if homeOffset > 0 { try await checkAlignment(in: host, from: 0, to: homeOffset, reduced: reduced) }
        let returning = ContinuousClock.now + .seconds(4)
        while window.toolbar?.visibleItems?.contains(where: { $0.label == "Back" }) == true {
            guard ContinuousClock.now < returning else { return XCTFail("Back did not return to Home") }
            try await Task.sleep(for: .milliseconds(16))
        }
        _ = try await renderedPoint(heading, in: host)
        XCTAssertEqual(sidebar.columns, .detailOnly)
        XCTAssertGreaterThan(try picture().greenComponent, 0.4)
        XCTAssertFalse(session.busy)
        guard kind == .movie, homeOffset == 0 else { return }
        defer { session.cancelPreparation() }
        let heroBottom = host.bounds.height - DesktopHomeHero.height(in: host.bounds.height)
        try click(window, at: .init(x: DesktopMediaRailLayout.pageInset + 48, y: heroBottom + 58))
        XCTAssertTrue(session.busy, "The artwork must not intercept Resume")
    }

    private func heroScroll(in host: NSView) -> NSScrollView? {
        var hit = host.hitTest(host.convert(.init(x: 480, y: 350), from: nil))
        while let view = hit, !(view is NSScrollView) { hit = view.superview }
        return hit as? NSScrollView
    }

    private func checkAlignment(in host: NSView, from source: CGFloat, to destination: CGFloat, reduced: Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        var aligned = false
        var moving = false
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(12))
            guard let scroll = heroScroll(in: host), abs(scroll.contentView.bounds.minY - destination) < 1,
                  let layer = scroll.documentView?.layer, let visible = layer.presentation() else { continue }
            let shift = visible.position.y - layer.position.y
            if reduced {
                XCTAssertEqual(shift, 0, accuracy: 1)
                return
            }
            let progress = shift / (destination - source)
            if abs(shift - (destination - source)) < 1 { aligned = true }
            if aligned, (0.05...0.95).contains(progress) { moving = true }
            if moving, abs(shift) < 1 { return }
        }
        XCTFail("Hero never settled from \(source) to \(destination), aligned: \(aligned), moving: \(moving)")
    }

    func testSharedHeroAndReflectionScrollPointForPointWithHomeAndDetail() async throws {
        let base = try XCTUnwrap(URL(string: "https://fixture.invalid"))
        let session = try makeSession(base)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let movie = MediaItem(id: "coast", title: "Coast", kind: .movie).taggingSource(library.account.id)
        let bands = VStack(spacing: 0) {
            Color.green.frame(height: 152)
            Color.blue
        }.frame(width: 800, height: 450)
        let picture = try XCTUnwrap(MacHeroPicture(ImageRenderer(content: bands).cgImage, .remote(base)))
        let opening = MacHeroOpening(picture, item: movie, session: session, locale: .current)
        for detail in [false, true] {
            for reduced in [false, true] {
                let window = offscreenWindow(size: .init(width: 960, height: 640))
                defer { window.close() }
                let host = NSHostingView(rootView: ScrollView {
                    MacHero(item: movie, detail: detail, detailWidth: 800, preparedBackdrop: picture)
                        .padding(.leading, 160)
                    Color.red.frame(height: 700)
                }.environment(session).environment(\.locale, Locale.current)
                    .environment(\.macOpeningHero, detail ? opening : nil)
                    .environment(\.macTransparencyPreference, .on)
                    .environment(\._accessibilityReduceMotion, reduced))
                host.sizingOptions = []
                window.contentView = host
                window.orderBack(nil)
                host.layoutSubtreeIfNeeded()
                let scroll = try XCTUnwrap(heroScroll(in: host))
                let offset: CGFloat = detail ? 64 : 96
                scroll.documentView?.scroll(.init(x: 0, y: offset))
                await Task.yield()
                let frame = try capture(host)
                XCTAssertEqual(scroll.contentView.bounds.minY, offset, accuracy: 1)
                let scale = frame.pixelsWide / 960
                var positions = [240]
                if #available(macOS 26, *), detail { positions.append(80) }
                let boundary = Int(152 * DesktopHomeHero.height(in: 640) / 450 - offset)
                for x in positions {
                    for delta in [-3, 3] {
                        let color = frame.colorAt(x: x * scale, y: (boundary + delta) * scale)
                        let pixel = try XCTUnwrap(color?.usingColorSpace(.sRGB))
                        let green = pixel.greenComponent - pixel.blueComponent
                        XCTAssertGreaterThan(delta < 0 ? green : -green, 0.15, "detail: \(detail), reduced: \(reduced), x: \(x)")
                    }
                }
                let row = try XCTUnwrap(frame.colorAt(x: 240 * scale, y: 500 * scale)?.usingColorSpace(.sRGB))
                let below = try XCTUnwrap(frame.colorAt(x: 240 * scale, y: 600 * scale)?.usingColorSpace(.sRGB))
                XCTAssertGreaterThan(row.redComponent - row.blueComponent, 0.5)
                XCTAssertEqual(row.redComponent, below.redComponent, accuracy: 0.02, "The picture must not cover the next row")
            }
        }
    }

    func testHomeHandoffRejectsPortraitAndMismatchedSubjectPolicyOrSession() throws {
        let base = try XCTUnwrap(URL(string: "https://fixture.invalid"))
        let session = try makeSession(base)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let item = MediaItem(id: "coast", title: "Coast", kind: .movie, backdropURL: base).taggingSource(library.account.id)
        let portrait = MacHeroPicture(ImageRenderer(content: Color.red.frame(width: 60, height: 90)).cgImage, .remote(base))
        XCTAssertNil(MacHeroOpening(portrait, item: item, session: session, locale: .current).seed)
        let image = try XCTUnwrap(ImageRenderer(content: Color.blue.frame(width: 160, height: 90)).cgImage)
        let picture = MacHeroPicture(image, .remote(base))
        let seed = try XCTUnwrap(MacHeroOpening(picture, item: item, session: session, locale: .current).seed)
        XCTAssertTrue(seed.image(for: item, session: session, locale: .current)?.bitmap === image)
        let scoped = try XCTUnwrap(MacHeroOpening(picture, item: item.taggingLibrary("movies"),
                                                 session: session, locale: .current).seed)
        XCTAssertNil(scoped.image(for: item.taggingLibrary("other"), session: session, locale: .current))
        XCTAssertNil(seed.image(for: item.taggingSource("other"), session: session, locale: .current))
        XCTAssertNil(seed.image(for: MediaItem(id: "other", title: "Coast", kind: .movie).taggingSource(library.account.id),
                                session: session, locale: .current))
        library.cards.artwork.setOverride(.library, for: .details)
        XCTAssertNil(seed.image(for: item, session: session, locale: .current))
        library.cards.artwork.applyPreset(.recommended)
        let replacement = try makeSession(base)
        defer { replacement.library?.deactivate() }
        XCTAssertNil(seed.image(for: item, session: replacement, locale: .current))
    }

    func testEpisodeHeroHandsOnlyParentArtworkToItsOwnSeries() throws {
        let base = try XCTUnwrap(URL(string: "https://fixture.invalid"))
        let session = try makeSession(base)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let show = base.appendingPathComponent("show")
        let still = base.appendingPathComponent("still")
        let episode = MediaItem(id: "pilot", title: "Pilot", kind: .episode, seriesID: "coast",
                                posterURL: still, fallbackArtworkURL: show).taggingSource(library.account.id)
        let image = try XCTUnwrap(ImageRenderer(content: Color.blue.frame(width: 160, height: 90)).cgImage)
        let series = MediaItem(id: "coast", title: "Coast", kind: .series).taggingSource(library.account.id)
        let opening = MacHeroOpening(MacHeroPicture(image, .remote(show)), item: episode, session: session, locale: .current)
        XCTAssertTrue(opening.seed?.image(for: series, session: session, locale: .current)?.bitmap === image)
        XCTAssertNil(opening.seed?.image(for: series.taggingSource("other"), session: session, locale: .current))
        XCTAssertNil(MacHeroOpening(MacHeroPicture(image, .remote(still)), item: episode, session: session, locale: .current).seed)
        var unavailable = episode
        unavailable.locallyValidatedPlayableSource = false
        XCTAssertNil(MacHeroOpening(MacHeroPicture(image, .remote(show)), item: unavailable, session: session, locale: .current).seed)
        library.artwork.refreshed.refresh(series, from: series)
        XCTAssertNil(opening.seed?.image(for: series, session: session, locale: .current))
        library.viewer.spoilers.settings = .init(isEnabled: true, mode: .blur)
        XCTAssertNil(MacHeroOpening(MacHeroPicture(image, .remote(show)), item: episode, session: session, locale: .current).seed)
    }

    func testPosterOnlyHeroReopensWithoutWaitingForAFailedBackdrop() async throws {
        let bytes = try XCTUnwrap(ImageRenderer(content: Color.white.frame(width: 60, height: 90)).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            guard request.target == "/poster" else { return .init(status: 404) }
            return .init(headers: ["Content-Type": "image/tiff"], body: bytes)
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let session = try makeSession(base)
        defer { session.library?.deactivate() }
        let candidates = ["missing", "poster"].map { ArtworkReference.remote(base.appendingPathComponent($0)) }
        let hero = MacArtwork(candidates: candidates, maxPixels: 2560, prefersLandscape: true) { image, _, _ in
            if let image { Image(decorative: image, scale: 1).resizable() } else { Color.black }
        }.environment(session)
        let window = makeWindow()
        defer { window.close() }
        let host = NSHostingView(rootView: hero)
        window.contentView = host
        window.orderBack(nil)
        let deadline = ContinuousClock.now + .seconds(5)
        while try synchronousPixel(host).brightnessComponent < 0.95 {
            guard ContinuousClock.now < deadline else { return XCTFail("Hero never fell back to the only poster") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let revisit = NSHostingView(rootView: hero)
        window.contentView = revisit
        XCTAssertGreaterThan(try synchronousPixel(revisit).brightnessComponent, 0.95)
    }

    func testUnavailableBackdropFallsBackToTitledPosterWithoutReplayingOnRevisit() async throws {
        let bytes = try XCTUnwrap(ImageRenderer(content: Color.white.frame(width: 80, height: 120))
            .nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            guard request.target == "/poster" else { return .init(status: 404) }
            return .init(headers: ["Content-Type": "image/tiff"], body: bytes)
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let session = try makeSession(base)
        defer { session.library?.deactivate() }
        let item = MediaItem(id: "movie", title: "Midnight Sun", kind: .movie,
                             posterURL: base.appendingPathComponent("poster"), backdropURL: base.appendingPathComponent("missing"))
        let card = MacResumeCardFace(item: item, style: .logoAndArtwork, details: .detailed, showsCaption: false)
            .frame(width: 240).environment(session)
        let host = NSHostingView(rootView: card)
        let window = makeWindow()
        window.setContentSize(host.fittingSize)
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        func showsUndimmedPoster(_ view: NSView) throws -> Bool {
            let frame = try capture(view)
            let color = try XCTUnwrap(frame.colorAt(x: frame.pixelsWide / 5, y: frame.pixelsHigh / 5)?.usingColorSpace(.sRGB))
            return color.brightnessComponent > 0.96 && color.alphaComponent > 0.96
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while try !showsUndimmedPoster(host) {
            guard ContinuousClock.now < deadline else { return XCTFail("Titled fallback remained blank or dimmed") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let revisit = NSHostingView(rootView: card)
        window.contentView = revisit
        XCTAssertTrue(try showsUndimmedPoster(revisit))
        let requests = await server.requests.map(\.target).filter { $0 == "/missing" || $0 == "/poster" }
        XCTAssertEqual(requests, ["/missing", "/poster"])
    }

    private func checkReveal(reduceMotion: Bool) async throws {
        let bytes = try XCTUnwrap(ImageRenderer(content: Color.white
            .frame(width: 80, height: 120)).nsImage?.tiffRepresentation)
        let gate = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish() }
        let requested = expectation(description: "Cold poster requested")
        let server = try LoopbackHTTPServer { request in
            guard request.target == "/poster" else { return .init(status: 404) }
            requested.fulfill()
            for await _ in gate.stream { break }
            return .init(headers: ["Content-Type": "image/tiff"], body: bytes)
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let session = try makeSession(base)
        defer { session.library?.deactivate() }
        let url = base.appendingPathComponent("poster")
        let poster = MacArtwork(url: url, fadeIn: true) { image in
            if let image { image.resizable() } else { Color.black }
        }
        .frame(width: 80, height: 120)
        .background(.red)
        .environment(session)
        .environment(\._accessibilityReduceMotion, reduceMotion)
        let window = makeWindow()
        defer { window.close() }
        let host = NSHostingView(rootView: poster)
        window.contentView = host
        window.orderFront(nil)
        await fulfillment(of: [requested], timeout: 5)
        let before = try synchronousPixel(host)
        XCTAssertLessThan(before.brightnessComponent, 0.04)
        gate.continuation.finish()

        var intermediate = false
        let deadline = ContinuousClock.now + .seconds(5)
        while true {
            let frame = try capture(host)
            let pixel = try center(frame)
            guard abs(pixel.redComponent - pixel.greenComponent) < 0.05 else {
                return XCTFail("Page flashed through the poster")
            }
            if pixel.brightnessComponent > 0.96 { break }
            if !intermediate, pixel.brightnessComponent > 0.04 {
                intermediate = true
                let shot = XCTAttachment(data: try XCTUnwrap(frame.representation(using: .png, properties: [:])),
                                         uniformTypeIdentifier: "public.png")
                shot.name = "Poster-intermediate"
                shot.lifetime = .keepAlways
                add(shot)
            }
            guard ContinuousClock.now < deadline else { return XCTFail("Poster never reached full opacity") }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(intermediate, !reduceMotion)

        let revisit = NSHostingView(rootView: poster)
        window.contentView = revisit
        let first = try synchronousPixel(revisit)
        XCTAssertGreaterThan(min(first.redComponent, first.greenComponent, first.blueComponent), 0.95,
                             "Warm first frame was blank")
        await Task.yield()
        let warm = try synchronousPixel(revisit)
        XCTAssertGreaterThan(min(warm.redComponent, warm.greenComponent, warm.blueComponent), 0.95,
                             "A decoded poster replayed its fade")
        let count = await server.requests.filter { $0.target == "/poster" }.count
        XCTAssertEqual(count, 1)
    }

    func testChangingProtectionAndProfileClearsOldArtAndOnlyShowsTitleOnFailure() async throws {
        let bytes = try XCTUnwrap(ImageRenderer(content: Color.white.frame(width: 80, height: 120))
            .nsImage?.tiffRepresentation)
        let requests = Mutex(0)
        let gate = AsyncStream.makeStream(of: Void.self)
        let replacement = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish(); replacement.continuation.finish() }
        let requested = expectation(description: "Protected replacement requested")
        let switched = expectation(description: "New profile loads its own copy")
        let server = try LoopbackHTTPServer { request in
            guard request.target == "/logo" else { return .init(status: 404) }
            switch requests.withLock({ $0 += 1; return $0 }) {
            case 1:
                return .init(headers: ["Content-Type": "image/tiff"], body: bytes)
            case 2:
                requested.fulfill()
                for await _ in gate.stream { break }
                return .init(headers: ["Content-Type": "image/tiff"], body: bytes)
            default:
                switched.fulfill()
                for await _ in replacement.stream { break }
                return .init(status: 404)
            }
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let session = try makeSession(base)
        let library = try XCTUnwrap(session.library)
        defer { session.library?.deactivate() }
        let url = base.appendingPathComponent("logo")
        _ = try await library.artwork.image(url: url, maxPixels: 560, library: library)
        let window = makeWindow()
        defer { window.close() }
        func logo(_ url: URL?, blurred: Bool) -> some View {
            MacArtwork(url: url, blurred: blurred, fadeIn: true) { image, unavailable in
                if let image { image.resizable() }
                else if unavailable { Color(red: 0, green: 1, blue: 0) }
                else { Color.black }
            }
            .frame(width: 80, height: 120)
            .environment(session)
        }
        let host = NSHostingView(rootView: logo(nil, blurred: false))
        window.contentView = host
        window.orderFront(nil)
        XCTAssertGreaterThan(try synchronousPixel(host).greenComponent, 0.5)
        host.rootView = logo(url, blurred: false)
        XCTAssertGreaterThan(try synchronousPixel(host).redComponent, 0.95)
        host.rootView = logo(url, blurred: true)
        await fulfillment(of: [requested], timeout: 5)
        XCTAssertLessThan(try synchronousPixel(host).brightnessComponent, 0.04)
        session.addProfile(named: "Second viewer")
        await fulfillment(of: [switched], timeout: 5)
        XCTAssertFalse(library.active)
        gate.continuation.finish()
        let pending = try synchronousPixel(host)
        XCTAssertLessThan(pending.brightnessComponent, 0.04)
        replacement.continuation.finish()
        let deadline = ContinuousClock.now + .seconds(5)
        while true {
            let pixel = try synchronousPixel(host)
            if pixel.greenComponent > 0.5 {
                XCTAssertGreaterThan(pixel.greenComponent - pixel.redComponent, 0.25, "A cancelled load revealed old artwork")
                break
            }
            XCTAssertLessThan(pixel.brightnessComponent, 0.04)
            guard ContinuousClock.now < deadline else { return XCTFail("Failed logo did not yield to the title") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makeSession(_ base: URL) throws -> MacSession {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "fixture", name: "Fixture", baseURL: base, provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        return session
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 80, height: 120),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    private func synchronousPixel(_ host: NSView) throws -> NSColor {
        try center(capture(host))
    }

    private func capture(_ host: NSView) throws -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded()
        host.window?.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    private func center(_ bitmap: NSBitmapImageRep) throws -> NSColor {
        try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    }
}
