import AppKit
import Combine
import CoreModels
import FeatureAuthCore
import FeatureShareOnboarding
import MediaTransportCore
import ProviderShare
import SwiftUI
import Synchronization
import XCTest
@testable import AppShellMac
@testable import EnginePlozzigenMac

@MainActor
final class MacShareTests: XCTestCase {
    func testIndexedSharePublishesWhileRemoteSearchIsDebouncing() async throws {
        let fixture = try await posterFixture()
        let library = fixture.owner
        defer { library.deactivate() }
        let remote = try LoopbackHTTPServer { _ in .json(#"{"Items":[],"TotalRecordCount":0}"#) }
        addTeardownBlock { await remote.stop() }
        let server = MediaServer(id: "remote", name: "Cinema", baseURL: try await remote.start(), provider: .jellyfin)
        let store = try XCTUnwrap(fixture.session.store)
        let account = try store.registerAuthenticatedSession(.init(
            server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"
        )).account
        library.include([account][...], store: store, profileID: library.profileID, localState: nil)
        XCTAssertEqual(library.customRowAccounts.count, 2)

        let search = MacSearchState()
        search.query = "Orbit"
        let request = search.request(in: library)
        let pending = Task { await search.load(request, in: library, networkDebounceMilliseconds: 60_000) }
        defer { pending.cancel() }
        try await waitFor { !search.results(for: request, in: library).items.isEmpty }
        let partial = search.results(for: request, in: library)
        XCTAssertTrue(partial.loading)
        XCTAssertEqual(partial.items.map(\.id), [fixture.item.id])
        XCTAssertEqual(partial.items.first?.sourceAccountID, library.account.id)

        search.query = "Orbit Beyond"
        pending.cancel()
        await pending.value
        XCTAssertTrue(search.results(for: request, in: library).items.isEmpty)
        let requests = await remote.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testWebDAVPosterPaintsWithoutAURLAndBeatsACachedRemotePoster() async throws {
        let fixture = try await posterFixture()
        let owner = fixture.owner
        defer { owner.deactivate() }
        let item = fixture.item
        XCTAssertNil(item.posterURL)
        let remote = fixture.address.appendingPathComponent("remote.png")
        _ = try await owner.artwork.image(url: remote, maxPixels: 560, library: owner)
        let window = offscreenWindow(size: .init(width: 160, height: 240))
        defer { window.close() }
        for poster in [nil, remote] {
            var card = item
            card.posterURL = poster
            let host = NSHostingView(rootView: MacCardFace(item: card, style: .poster, titleLogo: .off)
                .environment(fixture.session).environment(\._accessibilityReduceMotion, true))
            window.contentView = host
            window.orderBack(nil)
            try await waitFor { owner.artwork.cachedBitmap(fixture.reference, maxPixels: 560, blurred: false) != nil }
            let frame = try renderedShelf(host)
            let color = try XCTUnwrap(frame.colorAt(x: frame.pixelsWide / 2, y: frame.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(color.blueComponent - color.redComponent, 0.5)
        }
        XCTAssertNil(fixture.session.player)
        let requests = await fixture.server.requests
        XCTAssertTrue(requests.contains { $0.method == "GET" && $0.target.hasSuffix("/poster.png") })
        XCTAssertFalse(requests.contains { $0.method == "GET" && $0.target.hasSuffix(".mkv") })
        fixture.session.addProfile(named: "Other")
        let next = try XCTUnwrap(fixture.session.library)
        XCTAssertFalse(owner.active)
        XCTAssertNotEqual(owner.profileID, next.profileID)
        XCTAssertNil(owner.artwork.cachedBitmap(fixture.reference, maxPixels: 560, blurred: false))
        XCTAssertNil(next.artwork.cachedBitmap(fixture.reference, maxPixels: 560, blurred: false))
        next.deactivate()
    }

    func testShownPosterStaysWhenARescanRestampsItsFile() async throws {
        let fixture = try await posterFixture()
        defer { fixture.owner.deactivate() }
        guard case .networkFile(let shown) = fixture.reference else { return XCTFail("Expected a share poster") }
        let restamped = try NetworkArtworkReference(
            accountID: shown.accountID, credentialRevision: shown.credentialRevision,
            catalogArtworkID: shown.catalogArtworkID, representation: shown.representation,
            sourceRevision: "restamped", contentType: shown.contentType, dimensions: shown.dimensions
        )
        func poster(_ file: NetworkArtworkReference) -> some View {
            MacArtwork(candidates: [.networkFile(file)], fadeIn: true) { image, _, _ in
                if let image { Image(decorative: image, scale: 1).resizable() } else { Color.black }
            }.environment(fixture.session)
        }
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 80, height: 120),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: poster(shown))
        window.contentView = host
        window.orderBack(nil)
        func blue() throws -> CGFloat {
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)
            return try XCTUnwrap(color?.usingColorSpace(.sRGB)).blueComponent
        }
        try await waitFor { (try? blue()) ?? 0 > 0.9 }

        let reading = expectation(description: "Restamped poster read")
        let gate = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish() }
        fixture.gate.hold.withLock { hold in
            hold = {
                reading.fulfill()
                for await _ in gate.stream { break }
            }
        }
        host.rootView = poster(restamped)
        XCTAssertGreaterThan(try blue(), 0.9, "Poster blanked as soon as its file was restamped")
        await fulfillment(of: [reading], timeout: 5)
        XCTAssertGreaterThan(try blue(), 0.9, "Poster blanked while the restamped file loaded")
    }

    func testWebDAVPosterCancellationAndRetirementFenceLateReads() async throws {
        let fixture = try await posterFixture()
        let owner = fixture.owner
        defer { owner.deactivate() }
        let shares = try XCTUnwrap(owner.shares)
        let cache = owner.artwork
        let reference = fixture.reference
        func load(_ pixels: Int) async throws -> CGImage {
            try await cache.image(reference: reference, maxPixels: pixels, library: owner)
        }
        _ = try await load(160)
        enum Stop { case cancel, retire }
        for action in [Stop.cancel, .retire] {
            let pixels = action == .cancel ? 220 : 240
            let started = expectation(description: "Display-time poster read")
            let gate = AsyncStream.makeStream(of: Void.self)
            defer { gate.continuation.finish() }
            fixture.gate.hold.withLock { hold in
                hold = {
                    started.fulfill()
                    for await _ in gate.stream { break }
                }
            }
            let pending = Task { try await load(pixels) }
            await fulfillment(of: [started], timeout: 5)
            switch action {
            case .cancel:
                let scanned = expectation(description: "Rescan finishes while the artwork read is suspended")
                var reporter = ShareScanReporter.noop
                reporter.scanFinished = { _ in scanned.fulfill() }
                await shares.catalog.configure(reporter: reporter)
                await shares.catalog.rescan(accountKey: owner.account.id)
                await fulfillment(of: [scanned], timeout: 8)
                pending.cancel()
            case .retire:
                await shares.artwork.purge(accountID: owner.account.id, credentialRevision: CredentialRevision())
                XCTAssertNotNil(cache.cachedBitmap(reference, maxPixels: 160, blurred: false))
                shares.retire(owner.account, removed: false)
                XCTAssertNil(cache.cachedBitmap(reference, maxPixels: 160, blurred: false))
            }
            gate.continuation.finish()
            do { _ = try await pending.value; XCTFail("Late share artwork escaped retirement") }
            catch is CancellationError {}
            XCTAssertNil(cache.cachedBitmap(reference, maxPixels: pixels, blurred: false))
        }
        do { _ = try await load(160); XCTFail("Retired credentials reopened the poster") }
        catch AppError.accessRestricted {}
    }

    private final class PosterGate: Sendable {
        let hold = Mutex<(@Sendable () async -> Void)?>(nil)
    }

    private struct PosterFixture {
        let gate: PosterGate
        let session: MacSession
        let owner: MacLibrary
        let server: LoopbackHTTPServer
        let address: URL
        let item: MediaItem
        let reference: ArtworkReference
    }

    func testWebDAVTrailerPlaysTheSidecarAndKeepsItsReaderAcrossHandoff() async throws {
        let clip = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-software", withExtension: "mkv"))
        let fixture = try await posterFixture(trailer: Data(contentsOf: clip))
        let session = fixture.session
        let viewer = fixture.owner.viewer
        let ambient = session.ambient
        defer { ambient.trailer.stop(); fixture.owner.deactivate() }
        try session.moveSetup(viewer, to: .theme)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        viewer.heroBackground.settings.trailerSources = .serverOnly
        viewer.heroBackground.settings.homeTrailerEnabled = true
        viewer.heroBackground.settings.homeTrailerMuted = true
        viewer.heroBackground.settings.detailMode = .trailer
        await ambient.play(fixture.item, role: .home, surface: UUID(), in: session)
        try await waitFor { ambient.trailer.isPlaying && ambient.trailer.currentTime > 0.1 }
        let player = try XCTUnwrap(ambient.trailer.player)
        let position = player.currentTime
        let detail = UUID()
        await ambient.play(fixture.item, role: .detail, surface: detail, in: session)
        XCTAssertTrue(ambient.trailer.player === player)
        try await waitFor { player.currentTime > position + 0.1 }
        XCTAssertEqual(player.volume, 0)
        let reads = await fixture.server.requests
        XCTAssertTrue(reads.contains { $0.target.hasSuffix("/Orbit-trailer.mkv") && $0.headers["range"] != nil })
        ambient.release(detail)
        XCTAssertNil(ambient.trailer.player)
    }

    private func posterFixture(trailer: Data? = nil) async throws -> PosterFixture {
        func png(_ color: Color) throws -> Data {
            let image = try XCTUnwrap(ImageRenderer(content: color.frame(width: 160, height: 240)).cgImage)
            return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        }
        var contents = ["Orbit/Orbit.mkv": Data(repeating: 0, count: 1024), "Orbit/poster.png": try png(.blue)]
        contents["Orbit/Orbit-trailer.mkv"] = trailer
        let files = MacShareFixture(files: contents)
        let remote = try png(.red)
        let gate = PosterGate()
        let listener = try LoopbackHTTPServer { request in
            if request.target.hasSuffix("/remote.png") { return .init(headers: ["Content-Type": "image/png"], body: remote) }
            if request.method == "GET", request.target.hasSuffix("/poster.png"),
               let hold = gate.hold.withLock({ $0 }) { await hold() }
            return files.response(to: request)
        }
        addTeardownBlock { await listener.stop() }
        let address = try await listener.start().appendingPathComponent(files.root, isDirectory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: files.root))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: files.root) }
        let secure = InMemorySecureStore()
        let state = try DurableLocalStateStore(secureStore: InMemorySecureStore())
        let store = AccountStore(secureStore: secure, mediaCredentialVault: MediaCredentialVault(secureStore: secure),
                                 credentialJournal: try CredentialMutationJournal(store: state))
        let session = MacSession(defaults: defaults, initialVolume: 0, localState: state)
        session.restore { store }
        session.choosingServer = true
        try session.connectShare {
            try $0.prepareWebDAV(baseURL: address, auth: .anonymous, trustPin: nil, displayName: "Fixture",
                                 libraryConfiguration: .init(name: "Fixture", contentType: .movies))
        }
        let owner = try XCTUnwrap(session.library)
        let catalog = try XCTUnwrap(owner.shares?.catalog)
        let id = owner.account.id
        addTeardownBlock { await catalog.invalidate(accountKey: id) }
        let libraries = try await owner.provider.libraries()
        let library = try XCTUnwrap(libraries.first { $0.kind == .movie })
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            let page = try await owner.provider.items(in: library.id, kind: .movie, page: .init())
            if let item = page.items.first, case let .networkFile(file)? = item.artworkReferences(for: .poster).first {
                return PosterFixture(gate: gate, session: session, owner: owner, server: listener, address: address,
                                     item: item.taggingSource(id), reference: .networkFile(file))
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        owner.deactivate()
        XCTFail("Share scan did not publish a poster sidecar")
        throw AppError.notFound
    }

    func testDetectedWebDAVDoesNotAuthorizeUnrelatedBareAddresses() {
        let setup = UnifiedAddShareModel()
        setup.openConnect(for: .init(host: "127.0.0.1", displayName: "Fixture", doors: [
            .init(transport: .webDAV, port: 8080, scheme: "http"),
            .init(transport: .webDAV, port: 8443, scheme: "https")
        ]))
        XCTAssertNil(setup.addressIssue)
        setup.portText = "8080"
        XCTAssertNil(setup.addressIssue)
        setup.portText = "8081"
        XCTAssertNotNil(setup.addressIssue)
        setup.portText = "8443"
        setup.address = "other.invalid"
        XCTAssertNotNil(setup.addressIssue)
        setup.address = "https://other.invalid/path"
        XCTAssertNil(setup.addressIssue)
        setup.address = "smb://other.invalid/path"
        XCTAssertNotNil(setup.addressIssue)
    }

    func testWebDAVDiscFolderSeeksAcrossClipsAndDecodesMatchingSidecar() async throws {
        let fixture = try MacShareFixture.disc()
        let listener = try LoopbackHTTPServer { fixture.response(to: $0) }
        addTeardownBlock { await listener.stop() }
        let url = try await listener.start().appendingPathComponent(fixture.root, isDirectory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: fixture.root))
        defer { defaults.removePersistentDomain(forName: fixture.root) }
        let secure = InMemorySecureStore()
        let localState = try DurableLocalStateStore(secureStore: InMemorySecureStore())
        let store = AccountStore(secureStore: secure, mediaCredentialVault: MediaCredentialVault(secureStore: secure),
                                 credentialJournal: try CredentialMutationJournal(store: localState))
        let session = MacSession(defaults: defaults, initialVolume: 0, localState: localState)
        session.restore { store }
        defer { session.cancelPreparation(); session.closePlayer(); session.library?.deactivate() }
        session.choosingServer = true
        try session.connectShare {
            try $0.prepareWebDAV(baseURL: url, auth: .anonymous, trustPin: nil, displayName: "Fixture",
                                 libraryConfiguration: .init(name: "Fixture", contentType: .personalVideos))
        }
        let viewer = try XCTUnwrap(session.viewer)
        try session.moveSetup(viewer, to: .theme)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        let owner = try XCTUnwrap(session.library)
        let browser = try XCTUnwrap(owner.provider as? any MediaFileBrowsing)
        let page = try await owner.provider.items(in: browser.fileBrowserLibrary.id, kind: .folder, page: .init())
        let folder = try XCTUnwrap(page.items.first)
        XCTAssertEqual(folder.kind, .folder)
        let nested = try await owner.provider.items(in: folder.id, kind: .folder, page: .init())
        XCTAssertEqual(nested.items.map(\.kind), [.video])
        let item = try await owner.detail(for: XCTUnwrap(nested.items.first))
        let menu = try XCTUnwrap(MacProviderActionTarget(item: item, root: owner) { true })
        XCTAssertFalse(menu.actions.contains(.refreshMetadata))
        session.play(item)
        try await waitFor { !session.busy }
        let player = try XCTUnwrap(session.player)
        guard case .video(let request) = player.request, case .networkDisc(let disc) = request.playbackSource else {
            return XCTFail("A disc folder must not play the index or a single clip")
        }
        XCTAssertEqual(disc.anchor.accountID, owner.account.id)
        XCTAssertEqual(disc.anchor.relativePath, "Movie/BDMV/index.bdmv")
        XCTAssertEqual(request.subtitleTracks.map(\.language), ["fr"])
        var stale = request
        let otherRevision = try NetworkFileLocator(
            accountID: owner.account.id, sourceID: owner.account.id, credentialRevision: CredentialRevision(),
            relativePath: disc.anchor.relativePath, representation: disc.anchor.representation, formatHint: disc.anchor.formatHint
        )
        stale.playbackSource = .networkDisc(try .init(anchor: otherRevision, files: [
            .init(path: "BDMV/index.bdmv", locator: otherRevision)
        ]))
        XCTAssertThrowsError(try session.sharePlayer(for: stale, title: item.title, owner: owner))
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        window.contentViewController = NSHostingController(rootView: MacRootView(session: session))
        window.orderFront(nil)
        defer { window.close() }
        try await waitFor {
            player.engine.hasFirstFrameReadyForDisplay && player.state == .playing && player.engine.currentTime > 0.5
        }
        XCTAssertEqual(player.engine.volume, 0)
        XCTAssertFalse(player.engine.discTitles.isEmpty)
        player.toggle()
        try await waitFor { player.state == .paused }
        if let track = player.sidecars.first {
            player.selectMenuTrack(.init(track: track, title: track.displayTitle), secondary: false)
        }
        try await waitFor { !player.engine.subtitleCues.isEmpty }
        for position in [10.0, 2.0, 9.0] {
            XCTAssertNotNil(player.seek(position))
            try await waitFor {
                player.pendingPosition == nil && !player.engine.isSeeking && player.state == .paused &&
                    abs(player.engine.currentTime - position) < 0.75
            }
        }
        let reads = await listener.requests.filter { $0.method == "GET" && $0.headers["range"] != nil }
        XCTAssertTrue(reads.contains { $0.target.hasSuffix("/00001.m2ts") })
        XCTAssertTrue(reads.contains { $0.target.hasSuffix("/00002.m2ts") })
        XCTAssertFalse(reads.contains { $0.target.hasSuffix("/00003.m2ts") })
        session.closePlayer()
        await player.stop()?.value
        XCTAssertEqual(player.engine.state, .idle)
        let resumed = try await owner.detail(for: item)
        let position = try XCTUnwrap(resumed.resumePosition)
        XCTAssertEqual(position, 9, accuracy: 0.75)
        owner.playback.settings.resumeRewindInterval = .off
        session.play(resumed)
        try await waitFor { !session.busy }
        let replay = try XCTUnwrap(session.player)
        try await waitFor { replay.engine.hasFirstFrameReadyForDisplay && replay.state == .playing }
        XCTAssertEqual(replay.engine.currentTime, position, accuracy: 1)
        try await waitFor { replay.engine.currentTime > position + 0.4 && replay.state == .playing }
        XCTAssertEqual(replay.engine.volume, 0)
        session.closePlayer()
        await replay.stop()?.value

        var pausedRequest = request
        pausedRequest.startPosition = position
        let paused = try session.sharePlayer(for: pausedRequest, title: item.title, owner: owner)
        paused.volume = 0
        defer { paused.stop() }
        let pauseOnResume = paused.engine.$state.first { $0 == .seeking }.sink { _ in
            paused.toggle()
        }
        defer { pauseOnResume.cancel() }
        window.contentView = NSHostingView(rootView: MacPlayerView(player: paused, close: {}))
        try await waitFor {
            !paused.preparingDiscResume && paused.state == .paused && abs(paused.engine.currentTime - position) < 0.75
        }
        paused.toggle()
        try await waitFor { paused.state == .playing && paused.engine.currentTime > position + 0.4 }
        await paused.stop()?.value
        session.addProfile(named: "Other")
        XCTAssertFalse(replay.permitsPlaybackReport())
        XCTAssertThrowsError(try session.sharePlayer(for: request, title: item.title, owner: owner))
    }

    private func waitFor(file: StaticString = #filePath, line: UInt = #line, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Share fixture did not reach the expected state", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

struct MacShareFixture: Sendable {
    let root: String
    let files: [String: Data]
    let directories: Set<String>

    init(files: [String: Data]) {
        let root = UUID().uuidString
        self.root = root
        var directories: Set<String> = ["/\(root)"]
        self.files = Dictionary(uniqueKeysWithValues: files.map { path, data in
            let absolute = "/\(root)/\(path)"
            var parent = (absolute as NSString).deletingLastPathComponent
            while directories.insert(parent).inserted {
                parent = (parent as NSString).deletingLastPathComponent
            }
            return (absolute, data)
        })
        self.directories = directories
    }

    static func disc() throws -> Self {
        let folder = try XCTUnwrap(Bundle(for: MacShareTests.self).resourceURL).appendingPathComponent("bluray-test-pattern")
        var files = ["Movie/Movie.fr.srt": Data("1\n00:00:00,100 --> 00:00:14,000\nFixture\n\n".utf8),
                     "Movie/Other.en.srt": Data("Not this title".utf8)]
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            let url = folder.appendingPathComponent(path)
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                files["Movie/\(path)"] = try Data(contentsOf: url)
            }
        }
        return Self(files: files)
    }

    func response(to request: LoopbackHTTPServer.Request) -> LoopbackHTTPServer.Response {
        let path = request.target.hasSuffix("/") ? String(request.target.dropLast()) : request.target
        guard directories.contains(path) || files[path] != nil else { return .init(status: 404) }
        if request.method == "PROPFIND" {
            var entries = [path]
            if request.headers["depth"] == "1" {
                entries += directories.union(files.keys).filter { ($0 as NSString).deletingLastPathComponent == path }
            }
            let properties = entries.sorted().map { name in
                let content = files[name].map {
                    "<D:resourcetype/><D:getcontentlength>\($0.count)</D:getcontentlength><D:getetag>\"fixture\"</D:getetag>"
                } ?? "<D:resourcetype><D:collection/></D:resourcetype>"
                return """
                <D:response><D:href>\(name)\(directories.contains(name) ? "/" : "")</D:href><D:propstat>
                <D:prop>\(content)</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
                """
            }.joined()
            let xml = "<D:multistatus xmlns:D=\"DAV:\">\(properties)</D:multistatus>"
            return .init(status: 207, headers: ["Content-Type": "application/xml"], body: Data(xml.utf8))
        }
        guard let data = files[path] else { return .init(status: 405) }
        if request.method == "GET", request.headers["range"] == nil, !path.hasSuffix(".srt") {
            return .init(status: 400)
        }
        return MacPlaybackTests.mediaResponse(request, media: data,
                                              type: path.hasSuffix(".mp4") ? "video/mp4" : "application/octet-stream",
                                              etag: "\"fixture\"")
    }
}
