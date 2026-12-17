import AppKit
import Combine
import CoreModels
import CoreSecureStore
import FeatureAuthCore
import MediaDownloads
import SharedRendering
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacMediaPolishTests: XCTestCase {
    func testDownloadRowContextMenuUsesAvailableActions() async throws {
        let size = CGSize(width: 440, height: 140)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        defer { window.close() }
        let cases: [(DownloadStatus, [String])] = [
            (.downloading, ["Remove"]), (.failed, ["Restart", "Remove"]), (.completed, ["Play", "Remove"])
        ]
        for (status, actions) in cases {
            let record = DownloadedMediaRecord(
                identity: .sameItemID("episode"), sourceKind: .managedHTTP, status: status,
                localFileName: "episode.mp4", bytesDownloaded: 450_000_000, totalBytes: 900_000_000,
                snapshot: .init(title: "Hidden ending", kind: .episode, seriesTitle: "The Crossing",
                                seasonNumber: 1, episodeNumber: 3)
            )
            let label = MacDownloadLabel(record, spoilers: .init(isEnabled: true))
            var invoked: [String] = []
            let host = NSHostingView(rootView: MacDownloadRow(record: record, label: label) {
                invoked.append("Play")
            } restart: {
                invoked.append("Restart")
            } remove: {
                invoked.append("Remove")
            })
            host.sizingOptions = []
            window.contentView = host
            window.orderFront(nil)
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let inspected = expectation(description: "Opened \(status) menu")
            let observer = NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)
                .first().sink { notice in
                    guard let menu = notice.object as? NSMenu else { return }
                    RunLoop.main.perform(inModes: [.eventTracking, .default]) {
                        MainActor.assumeIsolated {
                            defer { menu.cancelTrackingWithoutAnimation(); inspected.fulfill() }
                            XCTAssertEqual(menu.items.filter { $0.isEnabled && !$0.title.isEmpty }.map(\.title), actions)
                            if let item = menu.item(withTitle: actions[0]), item.isEnabled {
                                menu.performActionForItem(at: menu.index(of: item))
                            }
                        }
                    }
                }
            defer { observer.cancel() }
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: .rightMouseDown, location: CGPoint(x: 40, y: size.height / 2), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
            await fulfillment(of: [inspected], timeout: 3)
            XCTAssertEqual(invoked, [actions[0]])
        }
    }

    func testMusicBrowserOpensPlaylistAndTargetsRepeatedSong() async throws {
        func cover(_ color: Color, _ symbol: String) throws -> Data {
            let artwork = Rectangle().fill(color.gradient)
                .overlay { Image(systemName: symbol).font(.largeTitle).foregroundStyle(.white) }
                .frame(width: 240, height: 240)
            return try XCTUnwrap(ImageRenderer(content: artwork).nsImage?.tiffRepresentation)
        }
        let covers = [
            "coast": try cover(.orange, "sun.max.fill"),
            "echo": try cover(.green, "wind"),
            "road": try cover(.blue, "mountain.2.fill"),
            "song": try cover(.red, "water.waves")
        ]
        let song = #"{"Id":"song","Type":"Audio","Name":"Driftwood","Artists":["Echo Grove"],"Album":"Western Coast","RunTimeTicks":1840000000}"#
        let playlist = #"{"Id":"road","Type":"Playlist","Name":"The long way home","ChildCount":2,"RunTimeTicks":3680000000}"#
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.contains("/Images/") {
                for (id, data) in covers where path.contains("/\(id)/") {
                    return .init(headers: ["Content-Type": "image/tiff"], body: data)
                }
            }
            if path.hasSuffix("/Items/road") { return .json(playlist) }
            if path.hasSuffix("/Items/song") { return .json(song) }
            if path.contains("/Playlists/road/Items") {
                return .json(#"{"Items":[\#(song),\#(song)],"TotalRecordCount":2}"#)
            }
            if path.hasSuffix("/Artists") {
                return .json(#"{"Items":[{"Id":"echo","Type":"MusicArtist","Name":"Echo Grove","ChildCount":1}]}"#)
            }
            if request.target.contains("MusicAlbum") {
                return .json(#"{"Items":[{"Id":"coast","Type":"MusicAlbum","Name":"Western Coast","AlbumArtist":"Echo Grove","ProductionYear":2025}]}"#)
            }
            if request.target.contains("Playlist") { return .json(#"{"Items":[\#(playlist)]}"#) }
            if request.target.contains("Audio") { return .json(#"{"Items":[\#(song)]}"#) }
            return .init(status: 404)
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let source = MediaServer(id: "records", name: "Records", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: source, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); session.closePlayer(); library.deactivate() }
        let provider = try XCTUnwrap(library.provider as? any MusicProvider)
        let section = MediaLibrary(id: "shelf", title: "Music", kind: .folder, isMusic: true)
        let size = CGSize(width: 540, height: 520)
        let palette = ThemePalette.palette(for: .system, systemColorScheme: .dark)
        let host = NSHostingView(rootView: NavigationStack {
            MacMusic(provider: provider, accountID: library.account.id, section: section)
        }
        .environment(session)
        .background { MacPageBackground() }
        .environment(\.themePalette, palette).environment(\.colorScheme, .dark).tint(palette.accent)
        .transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }

        func picker(in view: NSView) -> NSSegmentedControl? {
            if let control = view as? NSSegmentedControl, !control.isHiddenOrHasHiddenAncestor { return control }
            for child in view.subviews {
                if let control = picker(in: child) { return control }
            }
            return nil
        }

        // Gate each capture on the visible cover, not the provider completing a request.
        func rendered(_ name: String, rows: Range<Int>, count: Int = 1,
                      matches: (NSColor) -> Bool) async throws -> CGPoint {
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let scale = bitmap.pixelsWide / Int(size.width)
                var starts: [Int] = []
                var previous = -100
                for y in rows {
                    let pixel = try XCTUnwrap(bitmap.colorAt(x: 84 * scale, y: y * scale)?.usingColorSpace(.sRGB))
                    guard matches(pixel) else { continue }
                    if y - previous > 10 { starts.append(y) }
                    previous = y
                }
                if starts.count == count, let y = starts.last {
                    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
                    attachment.name = "\(name)-dark-540"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                    return CGPoint(x: 84, y: size.height - CGFloat(y + 12))
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTFail("Missing \(name) cover artwork")
            throw AppError.invalidResponse
        }

        let red: (NSColor) -> Bool = { $0.redComponent > $0.greenComponent + 0.42 && $0.redComponent > $0.blueComponent + 0.42 }
        _ = try await rendered("Albums", rows: 95..<210) { $0.redComponent > $0.blueComponent + 0.45 }
        for index in 1...3 {
            let control = try XCTUnwrap(picker(in: host))
            control.selectedSegment = index
            XCTAssertTrue(control.sendAction(control.action, to: control.target))
            switch index {
            case 1:
                _ = try await rendered("Artists", rows: 95..<210) { $0.greenComponent > $0.redComponent + 0.25 }
            case 2:
                _ = try await rendered("Songs", rows: 80..<190, matches: red)
            default:
                let point = try await rendered("Playlists", rows: 95..<210) { $0.blueComponent > $0.redComponent + 0.45 }
                try click(window, at: point)
            }
        }
        let repeated = try await rendered("Playlist", rows: 205..<480, count: 2, matches: red)
        XCTAssertNil(session.player)
        XCTAssertTrue(session.queue.isEmpty)
        try click(window, at: repeated)
        let deadline = ContinuousClock.now + .seconds(3)
        while session.queue.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(session.queueIndex, 1)
        XCTAssertEqual(session.queue.map(\.id), ["song", "song"])
        XCTAssertEqual(session.queue.compactMap(\.sourceAccountID), [library.account.id, library.account.id])
        XCTAssertEqual(Set(session.queue.compactMap(\.playlistEntryID)).count, 2)
    }
}
