import AppKit
import CoreModels
import FeatureAuthCore
import FeatureShareOnboarding
import MediaTransportCore
import ProviderShare
import SwiftUI
import XCTest
@testable import AppShellMac
@testable import EnginePlozzigenMac

@MainActor
final class MacShareTests: XCTestCase {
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
        session.addProfile(named: "Other")
        XCTAssertFalse(replay.permitsPlaybackReport())
        XCTAssertThrowsError(try session.sharePlayer(for: request, title: item.title, owner: owner))
    }

    private func waitFor(file: StaticString = #filePath, line: UInt = #line, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Share playback did not reach the expected state", file: file, line: line)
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
