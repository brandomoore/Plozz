import AppKit
import CoreModels
import FeatureAuthCore
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacBrowsePolishTests: XCTestCase {
    func testKeyboardSearchKeepsResultsAcrossDetailAndSidebarAndRechecksHiddenLibraries() async throws {
        func artwork(_ color: Color) throws -> Data {
            try XCTUnwrap(ImageRenderer(content: color.frame(width: 480, height: 360)).nsImage?.tiffRepresentation)
        }
        let images = [
            "/Items/sun/Images/Primary": try artwork(.orange),
            "/Items/sun/Images/Backdrop": try artwork(.blue),
            "/Items/coast/Images/Primary": try artwork(.green)
        ]
        let authenticated: @Sendable (LoopbackHTTPServer.Request) -> Bool = { request in
            guard let header = request.headers["authorization"] else { return false }
            return header.hasPrefix("MediaBrowser ") && header.contains(#"Token="fixture""#)
        }
        let server = try LoopbackHTTPServer { request in
            let path = String(request.target.prefix { $0 != "?" })
            if let image = images[path] {
                return .init(headers: ["Content-Type": "image/tiff"], body: image)
            }
            guard authenticated(request) else { return .init(status: 401) }
            if path == "/Users/viewer/Views" {
                return .json(#"{"Items":[{"Id":"films","Name":"Films"},{"Id":"family","Name":"Family"}]}"#)
            }
            guard path == "/Users/viewer/Items" else { return .init(status: 404) }
            if request.target.contains("Ids=sun") {
                return .json(#"{"Items":[{"Id":"sun","Name":"Midnight Sun","Type":"Movie","BackdropImageTags":["wide"],"Overview":"The last summer voyage."}]}"#)
            }
            guard request.target.contains("searchTerm=Midnight") else { return .json(#"{"Items":[]}"#) }
            if request.target.contains("ParentId=family") {
                return .json(#"{"Items":[{"Id":"coast","Name":"Midnight Coast","Type":"Movie","ImageTags":{"Primary":"two"}}]}"#)
            }
            return .json(#"{"Items":[{"Id":"sun","Name":"Midnight Sun","Type":"Movie","ImageTags":{"Primary":"one"}}]}"#)
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let source = MediaServer(id: "cinema", name: "Cinema", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: source, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        session.choosingServer = false
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        library.hero.settings.isEnabled = false
        library.loaded = true
        let host = NSHostingView(rootView: MacBrowser(library: library).environment(session)
            .defaultAppStorage(defaults).macAppearance(session.viewer?.appearance).environment(\.appearsActive, true))
        host.sizingOptions = []
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1100, height: 720), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let frame = try XCTUnwrap(host.superview)
        try await waitFor("Missing sidebar") { self.firstView(NSTableView.self, in: host)?.selectedRow == 0 }
        let sidebar = try XCTUnwrap(firstView(NSTableView.self, in: host))
        func selectSearch(_ search: Bool) async throws {
            XCTAssertTrue(window.makeFirstResponder(sidebar))
            let key = search ? "\u{f701}" : "\u{f700}"
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: search ? 125 : 126))
            NSApp.sendEvent(event)
            try await waitFor("Keyboard sidebar selection failed") { sidebar.selectedRow == (search ? 1 : 0) }
        }
        func field() -> NSSearchField? { firstView(NSSearchField.self, in: frame) }
        let card = CGPoint(x: 265, y: 124)
        let hero = CGPoint(x: host.bounds.width - 50, y: 70)
        let orange: (NSColor) -> Bool = { $0.redComponent > $0.blueComponent + 0.45 }
        let blue: (NSColor) -> Bool = { $0.blueComponent > $0.redComponent + 0.25 }
        let green: (NSColor) -> Bool = { $0.greenComponent > max($0.redComponent, $0.blueComponent) + 0.25 }
        func capture(_ rect: CGRect) -> NSBitmapImageRep? {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
            host.cacheDisplay(in: rect, to: bitmap)
            return bitmap
        }
        func rendered(_ name: String, at point: CGPoint, matches: (NSColor) -> Bool) async throws {
            let y = host.isFlipped ? point.y : host.bounds.height - point.y
            let rect = CGRect(x: point.x - 2, y: y - 2, width: 4, height: 4)
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline {
                if point == hero, #available(macOS 26, *) {
                    let image = try await compositedFixture(window)
                    let scale = window.backingScaleFactor
                    let x = Int(point.x * scale)
                    let y = image.pixelsHigh - Int((host.bounds.height - point.y) * scale)
                    if let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), matches(color) { return }
                    continue
                }
                if let image = capture(rect),
                   let color = image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB),
                   matches(color) { return }
                try await Task.sleep(for: .milliseconds(40))
            }
            if let image = capture(host.bounds)?.representation(using: .png, properties: [:]) {
                let attachment = XCTAttachment(data: image, uniformTypeIdentifier: "public.png")
                attachment.name = name
                add(attachment)
            }
            let requests = await server.requests
            let paths = requests.map { $0.target.prefix { $0 != "?" } }
            let searches = requests.filter { $0.target.contains("searchTerm=") }
            XCTFail("\(name) did not render. Searches: \(searches.count), authenticated: \(searches.filter(authenticated).count), paths: \(paths)")
            throw AppError.invalidResponse
        }

        try await selectSearch(true)
        try await waitFor("Missing search input") { field() != nil }
        let input = try XCTUnwrap(field())
        XCTAssertTrue(window.makeFirstResponder(input))
        let editor = try XCTUnwrap(input.currentEditor() as? NSTextView)
        editor.insertText("Midnight", replacementRange: editor.selectedRange())
        try await rendered("Search result", at: card, matches: orange)
        try click(window, at: .init(x: card.x, y: host.bounds.height - card.y))
        try await rendered("Search detail", at: hero, matches: blue)
        try await selectSearch(false)
        try await rendered("Home after detail", at: hero) { !blue($0) }
        try await selectSearch(true)
        try await rendered("Restored search detail", at: hero, matches: blue)
        let back = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "[", charactersIgnoringModifiers: "[", isARepeat: false, keyCode: 33))
        if !window.performKeyEquivalent(with: back) {
            let items = try XCTUnwrap(window.toolbar?.visibleItems)
            let item = try XCTUnwrap(items.first { $0.label.contains("Back") || $0.toolTip?.contains("Back") == true },
                                     "Visible toolbar: \(items.map(\.label))")
            if let action = item.action {
                XCTAssertTrue(NSApp.sendAction(action, to: item.target, from: item))
            } else {
                let view = try XCTUnwrap(item.view)
                let rect = view.convert(view.bounds, to: nil)
                try click(window, at: .init(x: rect.midX, y: rect.midY))
            }
        }
        try await rendered("Search after Back", at: card, matches: orange)
        try await waitFor("Back did not restore search input") { field()?.stringValue == "Midnight" }
        XCTAssertEqual(field()?.accessibilityValue() as? String, "Midnight")
        try await selectSearch(false)
        try await waitFor("Search did not leave the toolbar") { field() == nil }
        func posterChroma() -> CGFloat? {
            let y = host.isFlipped ? card.y : host.bounds.height - card.y
            guard let image = capture(CGRect(x: card.x - 2, y: y - 2, width: 4, height: 4)),
                  let pixel = image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB)
            else { return nil }
            return pixel.redComponent - pixel.blueComponent
        }
        try await waitFor("Previous search result remained over Home") { (posterChroma() ?? 1) < 0.05 }
        try await selectSearch(true)
        // The orange poster is already decoded. Only the page transition can blend it with Home.
        var blended = false
        try await waitFor("Search after sidebar switch") {
            guard let chroma = posterChroma() else { return false }
            if (0.10...0.38).contains(chroma) { blended = true }
            return chroma > 0.45
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertTrue(blended, "Sidebar navigation snapped directly to the warm search result")
        }
        try await waitFor("Sidebar did not restore search input") { field()?.stringValue == "Midnight" }
        library.home.setEnabled(false, for: "\(library.account.id):films")
        try await rendered("Search after hiding Films", at: card, matches: green)
        let requests = await server.requests
        let searches = requests.filter { $0.target.contains("searchTerm=") }
        XCTAssertEqual(searches.count, 2)
        XCTAssertTrue(searches.allSatisfy { request in
            request.method == "GET" && request.target.hasPrefix("/Users/viewer/Items?")
                && request.target.contains("searchTerm=Midnight") && authenticated(request)
        })
        XCTAssertFalse(searches.first?.target.contains("ParentId=") == true)
        XCTAssertTrue(searches.last?.target.contains("ParentId=family") == true)
        XCTAssertTrue(requests.contains { $0.target.hasPrefix("/Users/viewer/Items?") && $0.target.contains("Ids=sun") && authenticated($0) })
    }

    func testLateAndCancelledSearchCannotReplaceNewResultsOrRestoreRevokedAccess() async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        let (interrupted, resume) = AsyncStream<Void>.makeStream()
        defer { release.finish(); resume.finish() }
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("searchTerm=Old") {
                for await _ in gate { break }
                return .json(#"{"Items":[{"Id":"old","Name":"Old","Type":"Movie"}]}"#)
            }
            for await _ in interrupted { break }
            return .json(#"{"Items":[{"Id":"new","Name":"New","Type":"Movie"}]}"#)
        }
        addTeardownBlock { await server.stop() }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let source = MediaServer(id: "cinema", name: "Cinema", baseURL: try await server.start(), provider: .jellyfin)
        let login = UserSession(server: source, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(login).account
        let library = try MacLibrary(account: account, store: store, profileID: UUID().uuidString)
        let other = try MacLibrary(account: account, store: store, profileID: UUID().uuidString)
        defer { library.deactivate(); other.deactivate() }
        let search = MacSearchState()
        search.query = "Old"
        let old = search.request(in: library)
        let slow = Task { await search.load(old, in: library) }
        defer { slow.cancel() }
        try await waitFor("Search did not reach the provider") {
            await server.requests.contains { $0.target.contains("searchTerm=Old") }
        }
        search.query = " New "
        let current = search.request(in: library)
        let cancelled = Task { await search.load(current, in: library) }
        defer { cancelled.cancel() }
        try await waitFor("Replacement search did not reach the provider") {
            await server.requests.contains { $0.target.contains("searchTerm=New") }
        }
        cancelled.cancel()
        resume.finish()
        await cancelled.value
        XCTAssertTrue(search.results(for: current, in: library).loading)
        XCTAssertTrue(search.results(for: current, in: library).items.isEmpty)
        await search.load(current, in: library)
        release.finish()
        await slow.value
        XCTAssertEqual(search.results(for: current, in: library).items.map(\.id), ["new"])
        XCTAssertTrue(search.results(for: search.request(in: other), in: other).items.isEmpty)
        await search.load(current, in: library)
        let requests = await server.requests
        XCTAssertEqual(requests.filter { $0.target.contains("searchTerm=New") }.count, 2)
        try store.remove(id: account.id)
        XCTAssertTrue(search.results(for: current, in: library).items.isEmpty)
    }

    private func waitFor(_ message: String, until ready: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await ready()) {
            guard ContinuousClock.now < deadline else {
                XCTFail(message)
                throw AppError.invalidResponse
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func firstView<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews {
            if let match = firstView(type, in: child) { return match }
        }
        return nil
    }

    func testEmptySearchRechecksCachedTitlesAgainstVisibilityAndAccountAccess() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "test", defaults: defaults)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        let login = UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(login).account
        let library = try MacLibrary(account: account, store: store, profileID: viewer.profileID, viewer: viewer)
        defer { library.deactivate() }

        func movie(_ id: String, libraryID: String? = "visible", played: Bool = false) -> MediaItem {
            MediaItem(id: id, title: id, kind: .movie, isPlayed: played, sourceAccountID: account.id, libraryID: libraryID)
        }
        var merged = movie("merged")
        merged.sources = [.init(accountID: account.id, itemID: "other", libraryID: "hidden", kind: .movie)]
        library.recent = [movie("new"), movie("hidden", libraryID: "hidden"), merged,
                          movie("unknown", libraryID: nil), movie("finished", played: true)]
        viewer.home.setGlobalRowEnabled(true, for: .recentlyAdded)
        viewer.home.setHideWatchedRecentlyAdded(true)
        XCTAssertEqual(library.searchSuggestions.map(\.id), ["new", "hidden", "merged", "unknown"])

        viewer.home.setEnabled(false, for: "\(account.id):hidden")
        XCTAssertEqual(library.searchSuggestions.map(\.id), ["new"])
        viewer.home.setGlobalRowEnabled(false, for: .recentlyAdded)
        XCTAssertTrue(library.searchSuggestions.isEmpty)
        viewer.home.setGlobalRowEnabled(true, for: .recentlyAdded)
        try store.remove(id: account.id)
        XCTAssertTrue(library.searchSuggestions.isEmpty)
    }
}
