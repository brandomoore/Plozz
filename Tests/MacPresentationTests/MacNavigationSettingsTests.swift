import AppKit
import CoreModels
import FeatureAuthCore
import SwiftUI
import XCTest
@testable import AppShellMac
@testable import PlozzMac

@MainActor
final class MacNavigationSettingsTests: XCTestCase {
    private typealias Key = NavigationLibraryLayout

    private func makeLibrary(defaults: UserDefaults, profileID: String = ProfileStore.defaultProfileID) throws -> MacLibrary {
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .jellyfin)
        let login = UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(login).account
        let viewer = MacViewer(profileID: profileID, defaults: defaults, liveTVStorage: InMemorySecureStore())
        let library = try MacLibrary(account: account, store: store, http: StubHTTPClient(), profileID: profileID, viewer: viewer)
        library.libraries = [.init(id: "films", title: "Films", kind: .movie), .init(id: "tv", title: "TV", kind: .series)]
        return library
    }

    func testShortcutEditsSurviveDiscoveryAndProfileReloadWithoutChangingLibraryAccess() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = try makeLibrary(defaults: defaults, profileID: "guest")
        defer { root.deactivate() }
        let films = try XCTUnwrap(root.accountLibraries.first)
        let route = MacBrowser.Destination.library(root.account.id, films.library.id)
        func plan() -> MacNavigationPlan { MacNavigationPlan(library: root) }
        XCTAssertEqual(plan().destinations, [.home, .search, .watchlist])
        XCTAssertTrue(plan().sections.disabled.contains(Key.allLibrariesKey))
        XCTAssertTrue(MacNavigationPlan(library: root, including: route).destinations.contains(route))
        XCTAssertEqual(root.viewer.navigation.libraryLayout, .default)

        plan().apply(.show, to: films.key)
        let index = try XCTUnwrap(plan().sections.enabled.firstIndex(of: films.key))
        plan().move(from: IndexSet(integer: index), to: 0)
        plan().apply(.hide, to: Key.homeKey)
        plan().apply(.hide, to: Key.watchlistKey)
        root.viewer.navigation.renameDestination(films.key, to: "  Cinema  ", homeVisibility: root.home)
        XCTAssertEqual(plan().destinations, [route, .search])
        XCTAssertEqual(plan().resolvedSelection(.search), .search)
        XCTAssertEqual(plan().resolvedSelection(.home), route)
        XCTAssertEqual(plan().visible.first?.title, Text(verbatim: "Cinema"))
        root.home.setEnabled(false, for: films.key)
        XCTAssertNil(plan().shortcuts[Key.allLibrariesKey])
        XCTAssertNil(MacNavigationPlan(library: root, including: route).shortcuts[films.key])
        XCTAssertEqual(plan().resolvedSelection(route), .search)
        plan().apply(.show, to: Key.watchlistKey)
        root.home.setEnabled(true, for: films.key)
        root.viewer.refreshSyncedSettings()
        XCTAssertEqual(plan().destinations, [route, .search, .watchlist])
        XCTAssertEqual(MacViewer(profileID: ProfileStore.defaultProfileID, defaults: defaults).navigation.libraryLayout, .default)
        plan().apply(.hide, to: films.key)
        XCTAssertTrue(root.home.isEnabled(films.key))
        root.viewer.navigation.resetLibraryLayout()
        XCTAssertEqual(plan().destinations, [.home, .search, .watchlist])
        XCTAssertEqual(plan().shortcuts[films.key]?.title, Text(verbatim: "Cinema"))
    }

    func testSidebarDragMovesBothDirectionsAndRejectsHiddenOrStaleShortcuts() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try connectedSession(defaults: defaults)
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        func plan() -> MacNavigationPlan { MacNavigationPlan(library: root) }
        let home = Key.homeKey
        let original = plan()
        let hidden = plan().sections.disabled
        XCTAssertTrue(plan().move(home, to: Key.watchlistKey, session: session, library: root))
        XCTAssertEqual(plan().destinations, [.search, .watchlist, .home])
        XCTAssertFalse(original.move(home, to: Key.searchKey, session: session, library: root))
        XCTAssertTrue(plan().move(home, to: Key.searchKey, session: session, library: root))
        XCTAssertEqual(plan().destinations, [.home, .search, .watchlist])
        XCTAssertEqual(plan().sections.disabled, hidden)

        XCTAssertFalse(plan().move(home, to: Key.homeKey, session: session, library: root))
        XCTAssertFalse(plan().move(home, to: Key.allLibrariesKey, session: session, library: root))
        plan().apply(.hide, to: Key.homeKey)
        XCTAssertFalse(plan().move(home, to: Key.searchKey, session: session, library: root))
        XCTAssertEqual(plan().destinations, [.search, .watchlist])
    }

    private func connectedSession(defaults: UserDefaults) throws -> MacSession {
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .jellyfin)
        try session.connect(.init(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        return session
    }

    func testMountedNavigationSettingsFollowsSidebarDrop() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try connectedSession(defaults: defaults)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        library.libraries = [.init(id: "films", title: "Films", kind: .movie), .init(id: "tv", title: "TV", kind: .series)]
        let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .navigation)
            .defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.appearsActive, true).environment(\._accessibilityReduceMotion, false))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 760, height: 580))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let before = try await renderedPoint("Watchlist", in: host, capture: "SidebarOrder-Before")
        XCTAssertTrue(MacNavigationPlan(library: library).move(Key.watchlistKey, to: Key.homeKey, session: session, library: library))
        let after = try await renderedPoint("Watchlist", in: host, capture: "SidebarOrder-After")
        XCTAssertGreaterThan(after.y, before.y)
        let grip = try XCTUnwrap(reorderGrip(Key.watchlistKey, in: host))
        let frame = grip.convert(grip.bounds, to: nil)
        try await drag(window, from: CGPoint(x: frame.midX, y: frame.midY), by: before.y - after.y,
                       library: library, target: Key.searchKey)
        XCTAssertEqual(MacNavigationPlan(library: library).destinations, [.home, .search, .watchlist])
    }

    func testTrailerLibraryDragLeavesHiddenLibrariesAlone() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try connectedSession(defaults: defaults)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        library.libraries = ["Films", "Classics", "Family"].map { .init(id: $0, title: $0, kind: .movie) }
        let keys = library.accountLibraries.map(\.key)
        let model = library.viewer.playback
        model.settings.cinemaPreviews.source = .plozz
        model.settings.cinemaPreviews.libraries.apply(.init(enabled: [keys[0], keys[1]], disabled: [keys[2]]), available: keys)
        let support = try XCTUnwrap(session.cinemaSupport)
        let host = NSHostingView(rootView: Form {
            MacCinemaSettings(model: model, support: support)
        }.formStyle(.grouped).environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 540, height: 650))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try click(window, at: await renderedPoint("Plozz trailer libraries", in: host))
        _ = try await renderedPoint("Family", in: host)
        XCTAssertNil(reorderGrip(keys[2], in: host))
        try await dragRow(keys[0], to: keys[1], in: host)
        XCTAssertEqual(model.settings.cinemaPreviews.libraries.sections(available: keys),
                       .init(enabled: [keys[1], keys[0]], disabled: [keys[2]]))
        let films = try await renderedPoint("Films", in: host, capture: "Trailer-library-order")
        try await choose("Move Up", inspect: { menu in
            XCTAssertNil(menu.item(withTitle: "Move Down"))
        }) {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: .rightMouseDown, location: films, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        XCTAssertEqual(model.settings.cinemaPreviews.libraries.sections(available: keys),
                       .init(enabled: [keys[0], keys[1]], disabled: [keys[2]]))
    }

    func testUnavailableOnlySelectionUsesTemporaryFallbackAndNeverHidesLastDestination() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = try makeLibrary(defaults: defaults)
        defer { root.deactivate() }
        let layout = Key(hiddenKeys: [Key.homeKey, Key.searchKey, Key.watchlistKey], shownKeys: [Key.allLibrariesKey])
        NavigationLibraryLayoutStore(defaults: defaults).save(layout)
        root.viewer.refreshSyncedSettings()
        let loaded = MacNavigationPlan(library: root)
        XCTAssertEqual(loaded.destinations, [.allLibraries])
        loaded.apply(.hide, to: Key.allLibrariesKey)
        XCTAssertEqual(root.viewer.navigation.libraryLayout, layout)

        let entries = root.libraries
        root.libraries = []
        XCTAssertEqual(MacNavigationPlan(library: root).resolvedSelection(.allLibraries), .home)
        XCTAssertEqual(root.viewer.navigation.libraryLayout, layout)
        root.libraries = entries
        XCTAssertEqual(MacNavigationPlan(library: root).resolvedSelection(.home), .allLibraries)
    }

    func testNavigationIsPersonalForKidsAndUnavailableWhileLocked() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .jellyfin)
        session.choosingServer = true
        try session.connect(.init(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        defer { session.library?.deactivate() }
        let adult = session.profileID
        XCTAssertTrue(MacNavigationSettings.canEdit(session))
        let settings = MacPlaybackSettings(session: session)
        XCTAssertTrue(settings.sidebarGroups.flatMap(\.pages).contains(.navigation))
        XCTAssertEqual(MacSettingsCatalog(session: session).pages["navigation-order"], .navigation)
        session.addProfile(named: "Child", kids: true)
        XCTAssertTrue(try XCTUnwrap(session.activeProfile).isKids)
        let child = try XCTUnwrap(session.library)
        XCTAssertTrue(MacNavigationSettings.canEdit(session))
        let childPages = Set(settings.sidebarGroups.flatMap(\.pages))
        XCTAssertTrue(childPages.isDisjoint(with: [.downloads, .seerr, .profiles, .sync, .metadata, .support, .about]))
        XCTAssertFalse(session.canShareDiagnostics)
        XCTAssertNil(MacSettingsCatalog(session: session).pages["send-diagnostics"])
        XCTAssertTrue(childPages.isSuperset(of: [.navigation, .playback, .ratingsAndSpoilers, .language]))
        XCTAssertTrue(MacSettingsCatalog(session: session).entries.contains { $0.id == "navigation-order" })
        let plan = MacNavigationPlan(library: child)
        XCTAssertTrue(plan.move(Key.searchKey, to: Key.homeKey, session: session, library: child))
        XCTAssertEqual(MacNavigationPlan(library: child).destinations.first, .search)
        let stale = MacNavigationPlan(library: child)
        session.select(profile: adult)
        XCTAssertFalse(stale.move(Key.homeKey, to: Key.searchKey, session: session, library: child))
        XCTAssertEqual(MacNavigationPlan(library: try XCTUnwrap(session.library)).destinations.first, .home)
        try await session.setProfilePIN("1234")
        session.lockCurrentProfile()
        XCTAssertTrue(session.needsUnlock)
        XCTAssertFalse(session.canShareDiagnostics)
        XCTAssertNil(MacSettingsCatalog(session: session).pages["send-diagnostics"])
        XCTAssertEqual(settings.sidebarGroups.flatMap(\.pages), [.playback, .appearance])
        XCTAssertFalse(MacNavigationSettings.canEdit(session))
        XCTAssertNil(MacSettingsCatalog(session: session).pages["navigation-order"])
    }

    func testOnlyCollapsedSidebarPeeksUntilExitDismissalOrPinning() {
        let sidebar = MacSidebarPresentation()
        let edge = HoverPhase.active(.init(x: 3, y: 160))
        let inside = HoverPhase.active(.init(x: 150, y: 180))
        sidebar.hover(edge)
        XCTAssertFalse(sidebar.isPeeking)
        sidebar.hover(.ended)
        sidebar.toggle()
        sidebar.hover(inside)
        XCTAssertFalse(sidebar.isPeeking)
        sidebar.hover(.active(.init(x: 7, y: 160)))
        XCTAssertTrue(sidebar.isPeeking, "The hover target should extend past the narrow window gutter")
        sidebar.hover(.active(.init(x: sidebar.width + 4, y: 160)))
        XCTAssertFalse(sidebar.isPeeking)
        sidebar.hover(edge)
        sidebar.dismissPeek()
        sidebar.hover(.active(.init(x: 4, y: 200)))
        XCTAssertFalse(sidebar.isPeeking)
        sidebar.hover(inside)
        sidebar.hover(edge)
        sidebar.hover(inside)
        XCTAssertTrue(sidebar.isPeeking)
        XCTAssertEqual(sidebar.columns, .detailOnly)
        sidebar.hover(.ended)
        XCTAssertFalse(sidebar.isPeeking)
        sidebar.hover(edge)
        sidebar.toggle()
        XCTAssertFalse(sidebar.isPeeking)
        XCTAssertEqual(sidebar.columns, .all)
    }

    func testToolbarInsetPassesThroughReentrantHitsWithoutCoveringControls() throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 500, height: 200),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        let button = NSButton(frame: .init(x: 30, y: 110, width: 40, height: 30))
        content.addSubview(button)
        let spacer = MacSidebarToolbarInset.SpacerView(frame: .init(x: 20, y: 100, width: 300, height: 52))
        content.addSubview(spacer)
        let search = NSSearchField(frame: .init(x: 100, y: 10, width: 180, height: 30))
        spacer.addSubview(search)

        let point = NSPoint(x: button.frame.midX, y: button.frame.midY)
        XCTAssertTrue(spacer.hitTest(point) === button)
        let fieldHit = try XCTUnwrap(spacer.hitTest(.init(x: 180, y: 125)))
        XCTAssertTrue(fieldHit === search || fieldHit.isDescendant(of: search))
        XCTAssertNil(spacer.hitTest(.init(x: 350, y: 125)))
        XCTAssertTrue(spacer.hitTest(point) === button)
    }

    func testSidebarHeaderUsesNativeWindowActionsAndRevealsColor() throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 248, height: 52),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var toggled = false
        let host = NSHostingView(rootView: MacSidebarHeader(toggle: { toggled.toggle() }, hovering: true)
            .environment(\._accessibilityDifferentiateWithoutColor, true))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        func controls(_ view: NSView) -> [NSButton] {
            if let button = view as? NSButton, button.target is MacSidebarWindowButton.Coordinator { return [button] }
            return view.subviews.flatMap { controls($0) }
        }
        let buttons = controls(host).sorted { $0.convert($0.bounds, to: nil).midX < $1.convert($1.bounds, to: nil).midX }
        XCTAssertEqual(buttons.count, 3)
        XCTAssertTrue(buttons.allSatisfy { $0.isEnabled })
        func checkButtons(_ host: NSView, hovering: Bool) throws {
            let image = try renderedShelf(host)
            try captureControl(image, name: hovering ? "Sidebar-Controls" : "Sidebar-Controls-Neutral")
            let scale = CGFloat(image.pixelsWide) / host.bounds.width
            for button in controls(host) {
                let rect = button.convert(button.bounds, to: host)
                let pixel = try XCTUnwrap(image.colorAt(x: Int((rect.midX + 5) * scale), y: Int(rect.midY * scale))?.usingColorSpace(.sRGB))
                let channels = [pixel.redComponent, pixel.greenComponent, pixel.blueComponent]
                let spread = try XCTUnwrap(channels.max()) - XCTUnwrap(channels.min())
                if hovering { XCTAssertGreaterThan(spread, 0.25) }
                else { XCTAssertLessThan(spread, 0.05) }
            }
        }
        try checkButtons(host, hovering: true)
        let idle = NSHostingView(rootView: MacSidebarHeader(toggle: {})
            .environment(\._accessibilityDifferentiateWithoutColor, true))
        idle.frame = host.bounds
        idle.layoutSubtreeIfNeeded()
        XCTAssertEqual(controls(idle).count, 3)
        try checkButtons(idle, hovering: false)
        try click(window, at: CGPoint(x: 111, y: host.bounds.midY))
        XCTAssertTrue(toggled)
        let close = try XCTUnwrap(buttons.first)
        let frame = close.convert(close.bounds, to: nil)
        let container = try XCTUnwrap(host.superview)
        XCTAssertTrue(container.hitTest(.init(x: frame.midX, y: frame.midY)) === close)
        close.performClick(nil)
        XCTAssertFalse(window.isVisible)
    }

    func testRailsTrackLiveWindowResize() async throws {
        var fits: [CGFloat] = []
        let host = NSHostingView(rootView: MacCardRail(title: Text("Films"), customTitle: nil) { width in
            Color.clear.frame(width: width, height: 80)
                .onChange(of: width, initial: true) { _, value in fits.append(value) }
        }.environment(\._accessibilityReduceMotion, false))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 800, height: 120))
        defer { window.close() }
        window.contentView = host
        window.orderBack(nil)

        func resize(_ width: CGFloat) async throws {
            window.setContentSize(.init(width: width, height: 120))
            let expected = MacRailLayout(width: width - MacRailLayout.inset, scale: 1).cardWidth
            let deadline = ContinuousClock.now + .seconds(2)
            repeat {
                await Task.yield()
                host.layoutSubtreeIfNeeded()
                if fits.last == expected { return }
            } while ContinuousClock.now < deadline
            XCTFail("Rail did not fit \(width): \(fits)")
        }
        try await resize(800)
        fits.removeAll()
        for width: CGFloat in [850, 920, 880, 800] { try await resize(width) }
        XCTAssertEqual(fits.count, 4, "Missed live rail resize: \(fits)")
    }

    func testRepeatedSidebarClicksWhenDetailLandsShortOfEstimatedWidth() async throws {
        let sidebar = MacSidebarPresentation()
        let navigation = List {
            Label("Home", systemImage: "house")
            Label("Search", systemImage: "magnifyingglass")
        }.listStyle(.sidebar).padding(.top, MacSidebarHeader.height)
        let inset: CGFloat = 12
        var cardWidth: CGFloat?
        let splitView = MacSidebarSplit(presentation: sidebar, navigation: navigation) {
            NavigationStack {
                MacCardRail(title: Text("Movies"), customTitle: nil) { width in
                    ForEach(0..<8, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 10)
                            .fill(index.isMultiple(of: 2) ? Color.indigo : .teal)
                            .frame(width: width, height: 180)
                            .onChange(of: width, initial: true) { _, value in cardWidth = value }
                    }
                }
            }
            .environment(sidebar)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sidebar.layoutDetail($0) }
            .padding(.trailing, inset)
        }
        let host = NSHostingView(rootView: splitView
            .modifier(MacSidebarPeek(presentation: sidebar, sidebar: navigation, showsSearch: false,
                                     search: MacSearchState(), prompt: "Search"))
            .environment(\._accessibilityReduceMotion, false))
        let window = sidebarWindow(host, size: .init(width: 1040, height: 540))
        defer { window.close() }

        func wait(_ message: String, until ready: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            repeat {
                host.layoutSubtreeIfNeeded()
                if ready() { return }
                try await Task.sleep(for: .milliseconds(8))
            } while ContinuousClock.now < deadline
            XCTFail("\(message): measured \(String(describing: sidebar.detailWidth)), estimate \(String(describing: sidebar.fittingWidth))")
            throw AppError.notFound
        }
        try await wait("Missing pinned sidebar") {
            sidebar.windowWidth == host.bounds.width && sidebar.detailWidth != nil && cardWidth != nil
                && self.find(NSTableView.self, in: host) != nil
        }
        let split = try XCTUnwrap(find(NSSplitView.self, in: host))
        let column = try XCTUnwrap(split.arrangedSubviews.first)
        let narrow = try XCTUnwrap(sidebar.detailWidth)
        let wide = host.bounds.width - inset
        XCTAssertLessThan(narrow, wide)
        let toggle = NSPoint(x: 111, y: host.bounds.height - 26)
        for (index, collapsed) in [true, false, true, false].enumerated() {
            try queueClick(window, at: toggle)
            let expected = collapsed ? wide : narrow
            try await wait("Click \(index + 1) did not \(collapsed ? "collapse" : "reopen") the sidebar") {
                split.isSubviewCollapsed(column) == collapsed && sidebar.detailWidth == expected
                    && (column.layer?.animationKeys() ?? []).isEmpty && (split.layer?.animationKeys() ?? []).isEmpty
            }
            if index >= 2 {
                let fitted = MacRailLayout(width: expected - MacRailLayout.inset, scale: 1).cardWidth
                try await wait("Rail did not fit the actual detail width") { sidebar.fittingWidth == nil && cardWidth == fitted }
                try captureControl(try renderedShelf(host), name: collapsed ? "Sidebar-Repeat-Hidden" : "Sidebar-Repeat-Pinned")
            }
        }
    }

    func testLoadedHomeMovesWithSidebarAndFitsCardsOnceInBothDirections() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let images = try [Color.teal, .indigo, .pink, .orange, .purple].map { color in
            let art = LinearGradient(colors: [color, .indigo, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(width: 960, height: 540)
                .overlay { Circle().stroke(.white, lineWidth: 6).frame(width: 160, height: 160) }
            return try XCTUnwrap(ImageRenderer(content: art).nsImage?.tiffRepresentation)
        }
        let server = try LoopbackHTTPServer { request in
            if let index = Int(request.target.dropFirst()), images.indices.contains(index) {
                return .init(headers: ["Content-Type": "image/tiff"], body: images[index])
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let address = try await server.start()
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore())
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let source = MediaServer(id: "cinema", name: "Cinema", baseURL: address, provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: source, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        session.choosingServer = false
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        root.loaded = true
        root.hero.settings.isEnabled = true
        root.hero.settings.autoAdvance = false
        root.libraries = (1...10).map { .init(id: "\($0)", title: "Cinema \($0)", kind: .movie) }
        for entry in root.accountLibraries { MacNavigationPlan(library: root).apply(.show, to: entry.key) }
        func titles(_ offset: Int) -> [MediaItem] {
            (0..<30).map { index in
                let url = address.appendingPathComponent(String(index % images.count))
                return MediaItem(id: "\(index + offset)", title: "Coastline \(index + offset)", kind: .movie,
                                 overview: "A journey from the mountains to the ocean.", productionYear: 2026,
                                 officialRating: "PG", genres: ["Adventure", "Drama"], runtime: 7200,
                                 resumePosition: offset == 0 ? 2400 : nil, posterURL: url, backdropURL: url,
                                 allowsTitleBasedMetadataMatching: false, sourceAccountID: root.account.id)
            }
        }
        root.continuing = titles(0)
        root.recent = titles(30)
        let choices = MacHome.choices(for: root)
        let enabled: [HomeRowID] = [.global(.continueWatching), .global(.recentlyAdded), .libraries]
        root.home.applyRows(.init(enabled: enabled, disabled: choices.map(\.id).filter { !enabled.contains($0) }), choices: choices)
        root.viewer.appearance.theme = .dark
        let sidebar = MacSidebarPresentation()
        let host = NSHostingView(rootView: MacBrowser(library: root, sidebar: sidebar)
            .environment(session).defaultAppStorage(defaults).macAppearance(root.viewer.appearance)
            .environment(\.macTransparencyPreference, .default)
            .environment(\._accessibilityReduceMotion, false))
        let window = sidebarWindow(host, size: .init(width: 1920, height: 1080))
        window.setContentSize(.init(width: 1920, height: 1080))
        defer { window.close() }

        _ = try await renderedPoint("Coastline", in: host)
        let split = try XCTUnwrap(find(NSSplitView.self, in: host))
        let column = try XCTUnwrap(split.arrangedSubviews.first)
        let detail = try XCTUnwrap(split.arrangedSubviews.last)
        let page = try XCTUnwrap(find(NSScrollView.self, in: detail))
        let rail = try XCTUnwrap(find(NSScrollView.self, in: try XCTUnwrap(page.documentView)))
        let document = try XCTUnwrap(rail.documentView)
        let toggle = NSPoint(x: 111, y: host.bounds.height - 26)
        let pinned = try XCTUnwrap(sidebar.detailWidth)
        let full = host.bounds.width
        XCTAssertLessThan(pinned, full)
        for collapsed in [true, false] {
            var positions: Set<CGFloat> = []
            var railWidths: Set<CGFloat> = [document.bounds.width]
            let deadline = ContinuousClock.now + .seconds(3)
            try queueClick(window, at: toggle)
            repeat {
                railWidths.insert(document.bounds.width)
                if let layer = document.layer?.presentation(), let parent = host.layer?.presentation() {
                    let x = layer.convert(layer.bounds, to: parent).minX
                    let first = MacRailLayout.inset
                    let last = first + full - pinned
                    let square = layer.convert(CGRect(x: 0, y: 0, width: 100, height: 100), to: parent)
                    XCTAssertEqual(square.width, 100, accuracy: 0.1)
                    XCTAssertEqual(square.height, 100, accuracy: 0.1)
                    XCTAssertNil(detail.layer?.animation(forKey: kCATransition))
                    if x > first + 4, x < last - 4 { positions.insert(x.rounded()) }
                    if sidebar.fittingWidth == nil, abs(x - (collapsed ? first : last)) < 0.5,
                       split.isSubviewCollapsed(column) == collapsed { break }
                }
                try await Task.sleep(for: .milliseconds(8))
            } while ContinuousClock.now < deadline
            XCTAssertGreaterThan(positions.count, 2, "The page snapped ahead of the sidebar")
            XCTAssertEqual(split.isSubviewCollapsed(column), collapsed)
            XCTAssertEqual(sidebar.detailWidth, collapsed ? full : pinned)
            XCTAssertNil(sidebar.fittingWidth)
            XCTAssertEqual(railWidths.count, 2, "The rail reflowed during motion: \(railWidths)")
            XCTAssertTrue(rail.documentView === document && document.window === window)
        }
        sidebar.toggle()
        let deadline = ContinuousClock.now + .seconds(2)
        while sidebar.detailWidth == pinned, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(8))
        }
        XCTAssertNotEqual(sidebar.detailWidth, pinned)
        sidebar.toggle(reduceMotion: true)
        while sidebar.detailWidth != pinned, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(8))
        }
        XCTAssertEqual(sidebar.detailWidth, pinned)
        XCTAssertNil(sidebar.fittingWidth)
    }

    func testFloatingSidebarMotionKeepsDetailAtFullWidth() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = try makeLibrary(defaults: defaults)
        defer { root.deactivate() }
        root.loaded = true
        root.hero.settings.isEnabled = false
        for library in root.accountLibraries {
            MacNavigationPlan(library: root).apply(.show, to: library.key)
        }
        root.continuing = ["Coastlines", "The Crossing", "Last Light", "Deep Blue"].map {
            MediaItem(id: $0, title: $0, kind: .movie, runtime: 7200, resumePosition: 2400, sourceAccountID: root.account.id)
        }
        let choices = MacHome.choices(for: root)
        let enabled: [HomeRowID] = [.global(.continueWatching), .libraries]
        root.home.applyRows(.init(enabled: enabled, disabled: choices.map(\.id).filter { !enabled.contains($0) }),
                            choices: choices)
        root.viewer.appearance.theme = .dark
        let session = MacSession(defaults: defaults, initialVolume: 0)
        let sidebar = MacSidebarPresentation()
        let host = NSHostingView(rootView: MacBrowser(library: root, sidebar: sidebar)
            .environment(session).defaultAppStorage(defaults).macAppearance(root.viewer.appearance)
            .environment(\.macTransparencyPreference, .default)
            .environment(\._accessibilityReduceMotion, false))
        let window = sidebarWindow(host, size: .init(width: 1040, height: 680))
        defer { window.close() }

        func waitForLayout(_ ready: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            repeat {
                await Task.yield()
                host.layoutSubtreeIfNeeded()
                if ready() { return }
            } while ContinuousClock.now < deadline
            throw AppError.notFound
        }
        try await waitForLayout { find(NSTableView.self, in: host)?.selectedRow == 0 }
        let split = try XCTUnwrap(find(NSSplitView.self, in: host))
        let pinned = try await renderedPoint("The Crossing", in: host, capture: "Sidebar-Pinned")
        let pinnedTable = try XCTUnwrap(find(NSTableView.self, in: split))
        let pinnedWidth = pinnedTable.bounds.width
        let pinnedRow = pinnedTable.convert(pinnedTable.rect(ofRow: 0), to: nil)
        let detail = try XCTUnwrap(split.arrangedSubviews.last)
        let page = try XCTUnwrap(find(NSScrollView.self, in: detail))
        let rail = try XCTUnwrap(find(NSScrollView.self, in: try XCTUnwrap(page.documentView))?.documentView)
        func pageWidth() -> CGFloat {
            guard let layer = rail.layer?.presentation(), let parent = host.layer?.presentation() else { return rail.bounds.width }
            return host.bounds.width - layer.convert(layer.bounds, to: parent).minX
        }
        let narrow = pageWidth()
        let toggle = NSPoint(x: 111, y: host.bounds.height - 26)
        let column = try XCTUnwrap(split.arrangedSubviews.first)
        var frames: [NSBitmapImageRep] = []
        func sample() async throws {
            let start = ContinuousClock.now
            repeat {
                frames.append(try renderedShelf(host))
                try await Task.sleep(for: .milliseconds(24))
            } while ContinuousClock.now - start < .milliseconds(360)
        }
        try queueClick(window, at: toggle)
        try await sample()
        let full = try await renderedPoint("The Crossing", in: host)
        let wide = pageWidth()
        XCTAssertGreaterThan(wide, narrow)
        XCTAssertLessThan(full.x, pinned.x - 50)
        let firstFullFrame = frames.count
        frames.append(try renderedShelf(host))
        sidebar.hover(.active(.init(x: 3, y: 200)))
        try await sample()
        sidebar.hover(.active(.init(x: 120, y: 200)))
        XCTAssertTrue(sidebar.isPeeking)
        let floating = try XCTUnwrap(find(NSTableView.self, in: host, excluding: split))
        XCTAssertEqual(floating.selectedRow, 0)
        XCTAssertEqual(floating.numberOfRows, 5)
        XCTAssertEqual(floating.selectionHighlightStyle, .none)
        XCTAssertEqual(floating.bounds.width, pinnedWidth, accuracy: 1)
        let floatingRow = floating.convert(floating.rect(ofRow: 0), to: nil)
        XCTAssertEqual(floatingRow.minX - pinnedRow.minX, MacSidebarPresentation.inset, accuracy: 1)
        XCTAssertEqual(pinnedRow.maxY - floatingRow.maxY, MacSidebarPresentation.inset, accuracy: 1)
        let peek = try await renderedPoint("The Crossing", in: host, capture: "Sidebar-Floating")
        XCTAssertEqual(peek.x, full.x, accuracy: 2)
        XCTAssertEqual(peek.y, full.y, accuracy: 2)
        sidebar.hover(.active(.init(x: 440, y: 200)))
        let start = ContinuousClock.now
        var positions: [CGFloat] = []
        repeat {
            await Task.yield()
            if let layer = floating.layer?.presentation(), let rootLayer = host.layer?.presentation() {
                let x = layer.convert(layer.bounds, to: rootLayer).maxX
                positions.append(x)
            }
            try await Task.sleep(for: .milliseconds(12))
        } while ContinuousClock.now - start < .milliseconds(320)
        XCTAssertFalse(sidebar.isPeeking)
        try await waitForLayout { find(NSTableView.self, in: host, excluding: split) == nil }
        frames.append(try renderedShelf(host))
        XCTAssertTrue(positions.contains(where: { (12...(pinnedWidth - 12)).contains($0) }), "Missing slide-out frames: \(positions)")
        let center = host.convert(full, from: nil)
        func titlePixels(_ image: NSBitmapImageRep) throws -> IndexSet {
            let scale = CGFloat(image.pixelsWide) / host.bounds.width
            let x = Int(center.x * scale)
            let y = Int((host.isFlipped ? center.y : host.bounds.height - center.y) * scale)
            var pixels = IndexSet()
            for row in stride(from: y - 18, through: y + 18, by: 3) {
                for column in stride(from: x - 80, through: x + 80, by: 3) {
                    let pixel = try XCTUnwrap(image.colorAt(x: column, y: row)?.usingColorSpace(.sRGB))
                    if pixel.redComponent > 0.7 { pixels.insert(row * image.pixelsWide + column) }
                }
            }
            return pixels
        }
        let baseline = try titlePixels(frames[firstFullFrame])
        XCTAssertFalse(baseline.isEmpty)
        for (index, bitmap) in frames.enumerated() {
            try captureControl(bitmap, name: String(format: "Sidebar-Motion-%03d", index))
            if index >= firstFullFrame {
                XCTAssertTrue(try titlePixels(bitmap) == baseline, "Detail moved during frame \(index)")
            }
        }

        sidebar.hover(.active(.init(x: 3, y: 200)))
        try await waitForLayout {
            guard let table = find(NSTableView.self, in: host, excluding: split),
                  let layer = table.layer?.presentation(), let parent = host.layer?.presentation() else { return false }
            return layer.convert(layer.bounds, to: parent).maxX >= pinnedWidth + MacSidebarPresentation.inset - 0.5
        }
        let panel = try XCTUnwrap(find(NSTableView.self, in: host, excluding: split))
        try captureControl(try await compositedFixture(window), name: "Sidebar-BeforeDock")
        try queueClick(window, at: toggle)
        var docking: [CGFloat] = []
        let deadline = ContinuousClock.now + .milliseconds(550)
        repeat {
            XCTAssertNil(column.layer?.animation(forKey: kCATransition))
            if let layer = panel.layer?.presentation(), let parent = host.layer?.presentation(), panel.window != nil {
                docking.append(layer.convert(layer.bounds, to: parent).minX)
            }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        XCTAssertTrue(docking.contains { $0 > 0.5 && $0 < MacSidebarPresentation.inset - 0.5 }, "No docking motion: \(docking)")
        XCTAssertTrue(docking.allSatisfy { $0 >= -1 }, "Sidebar slid offscreen: \(docking)")
        XCTAssertEqual(pageWidth(), narrow, accuracy: 1)
        try await waitForLayout { sidebar.columns == .all && !sidebar.isPinning && !split.isSubviewCollapsed(column) }
        XCTAssertNil(find(NSTableView.self, in: host, excluding: split))
        let layer = try XCTUnwrap(column.layer)
        XCTAssertEqual((layer.presentation() ?? layer).frame.minX, column.frame.minX, accuracy: 1)
        pinnedTable.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        let frame = try XCTUnwrap(host.superview)
        try await waitForLayout { find(NSSearchField.self, in: frame) != nil }
        let field = try XCTUnwrap(find(NSSearchField.self, in: frame))
        XCTAssertTrue(window.makeFirstResponder(field))
        _ = try await renderedPoint("Results come from", in: host)
        let pinnedSearch = field.convert(field.bounds, to: nil)
        XCTAssertEqual(pinnedSearch.midX, host.bounds.midX, accuracy: 1)
        sidebar.toggle(reduceMotion: true)
        try await waitForLayout { split.isSubviewCollapsed(column) }
        try await waitForLayout { find(NSTableView.self, in: host, excluding: split) == nil }
        _ = try await renderedPoint("Results come from", in: host)
        try captureControl(try await compositedFixture(window), name: "Sidebar-Search-Hidden")
        XCTAssertEqual(field.convert(field.bounds, to: nil), pinnedSearch)
        sidebar.hover(.ended)
        sidebar.hover(.active(.init(x: 3, y: 200)))
        try await waitForLayout {
            guard let table = find(NSTableView.self, in: host, excluding: split),
                  let layer = table.layer?.presentation(), let parent = host.layer?.presentation() else { return false }
            return layer.convert(layer.bounds, to: parent).minX >= MacSidebarPresentation.inset - 0.5
        }
        try captureControl(try await compositedFixture(window), name: "Sidebar-Search")
        let searchFrame = field.convert(field.bounds, to: nil)
        XCTAssertEqual(searchFrame, pinnedSearch)
        XCTAssertGreaterThan(searchFrame.minX, pinnedWidth + MacSidebarPresentation.inset)
        XCTAssertEqual(searchFrame.midY, host.bounds.height - 26, accuracy: 2)
        try queueClick(window, at: toggle)
        var searchPositions: [CGRect] = []
        let end = ContinuousClock.now + .milliseconds(650)
        repeat {
            searchPositions.append(field.convert(field.bounds, to: nil))
            try await Task.sleep(for: .milliseconds(12))
        } while ContinuousClock.now < end
        XCTAssertTrue(searchPositions.allSatisfy { $0 == pinnedSearch }, "\(searchPositions)")
        try await waitForLayout { sidebar.columns == .all && !sidebar.isPinning }
        try captureControl(try await compositedFixture(window), name: "Sidebar-Search-Pinned")
        try queueClick(window, at: toggle)
        try await waitForLayout { split.isSubviewCollapsed(column) }
        XCTAssertEqual(field.convert(field.bounds, to: nil), pinnedSearch)
        try queueClick(window, at: toggle)
        try await waitForLayout { sidebar.columns == .all && !split.isSubviewCollapsed(column) }
    }

    private func sidebarWindow<Content>(_ host: NSHostingView<Content>, size: CGSize) -> NSWindow {
        let window = NSWindow(contentRect: .init(origin: .zero, size: size),
                              styleMask: [.titled, .fullSizeContentView, .resizable], backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.setFrameOrigin(.init(x: (NSScreen.screens.map(\.frame.maxX).max() ?? 0) + 100, y: 0))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = true
        }
        return window
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView, excluding excluded: NSView? = nil) -> T? {
        if view === excluded { return nil }
        if let match = view as? T { return match }
        for child in view.subviews {
            if let match = find(type, in: child, excluding: excluded) { return match }
        }
        return nil
    }

    func testMainWindowAcceptsFirstSidebarDragForKidsProfile() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try connectedSession(defaults: defaults)
        session.addProfile(named: "Child", kids: true)
        XCTAssertTrue(try XCTUnwrap(session.activeProfile).isKids)
        let root = try XCTUnwrap(session.library)
        root.loaded = true
        root.hero.settings.isEnabled = false
        root.viewer.step = nil
        session.choosingServer = false
        PlozzMacApp.hostedWindow.session = session
        defer { PlozzMacApp.hostedWindow.session = nil; root.deactivate() }
        let deadline = ContinuousClock.now + .seconds(4)
        while session.playbackWindow == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let window = try XCTUnwrap(session.playbackWindow)
        let host = try XCTUnwrap(window.contentView)
        let originalFrame = window.frame
        defer {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.setFrame(originalFrame, display: false)
        }
        window.setFrameOrigin(.init(x: (NSScreen.screens.map(\.frame.maxX).max() ?? 0) + 100, y: 0))
        window.ignoresMouseEvents = false
        window.alphaValue = 1
        window.makeKeyAndOrderFront(nil)
        while find(NSSplitView.self, in: host)?.arrangedSubviews.count != 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let split = try XCTUnwrap(find(NSSplitView.self, in: host))
        let column = try XCTUnwrap(split.arrangedSubviews.first)
        if split.isSubviewCollapsed(column) {
            try queueClick(window, at: NSPoint(x: 111, y: host.bounds.height - 26))
        }
        func searchRow() -> (NSTableView, CGRect)? {
            host.layoutSubtreeIfNeeded()
            guard !split.isSubviewCollapsed(column),
                  let grip = reorderGrip(Key.searchKey, in: column),
                  let table = grip.enclosingScrollView?.documentView as? NSTableView,
                  let parent = host.superview, table.numberOfRows > 1 else { return nil }
            let row = table.convert(table.rect(ofRow: 1), to: nil)
            let center = parent.convert(CGPoint(x: row.midX, y: row.midY), from: nil)
            return host.hitTest(center) === grip ? (table, row) : nil
        }
        while searchRow() == nil, ContinuousClock.now < deadline { await Task.yield() }
        let (table, row) = try XCTUnwrap(searchRow())
        try await drag(window, from: CGPoint(x: row.midX, y: row.midY), by: row.height,
                       library: root, target: Key.homeKey)
        XCTAssertEqual(MacNavigationPlan(library: root).sections.enabled.first, Key.searchKey)
        XCTAssertEqual(table.selectedRow, 1)
    }

    func testSidebarRowHighlightsUnderPointerWhileReorderable() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try connectedSession(defaults: defaults)
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        root.loaded = true
        root.hero.settings.isEnabled = false
        let host = NSHostingView(rootView: MacBrowser(library: root).environment(session).defaultAppStorage(defaults))
        let window = offscreenWindow(size: .init(width: 1040, height: 680))
        window.alphaValue = 1
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func waitFor(_ message: String, until ready: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            while !ready() {
                guard ContinuousClock.now < deadline else { XCTFail(message); throw AppError.invalidResponse }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await waitFor("Sidebar did not load") { self.reorderGrip(Key.searchKey, in: host) != nil }
        let grip = try XCTUnwrap(reorderGrip(Key.searchKey, in: host))
        let frame = grip.convert(grip.bounds, to: host)
        func fill() throws -> CGFloat {
            let image = try renderedShelf(host)
            let scale = CGFloat(image.pixelsWide) / host.bounds.width
            let y = host.isFlipped ? frame.midY : host.bounds.height - frame.midY
            return try XCTUnwrap(image.colorAt(x: Int((frame.maxX - 12) * scale), y: Int(y * scale))?
                .usingColorSpace(.sRGB)).brightnessComponent
        }
        let row = grip.convert(grip.bounds, to: nil)
        func pointer(_ type: NSEvent.EventType) throws {
            var view: NSView? = grip
            while let current = view {
                for area in current.trackingAreas where area.owner === current {
                    let event = try XCTUnwrap(NSEvent.enterExitEvent(with: type,
                        location: CGPoint(x: row.midX, y: row.midY), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1,
                        trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil))
                    if type == .mouseEntered { current.mouseEntered(with: event) } else { current.mouseExited(with: event) }
                }
                view = current.superview
            }
        }
        let rest = try fill()
        try pointer(.mouseEntered)
        try await waitFor("The row ignored the pointer") { (try? abs(fill() - rest) > 0.02) == true }
        try captureControl(renderedShelf(host), name: "Sidebar-Hover")
        try pointer(.mouseExited)
        try await waitFor("The row stayed highlighted") { (try? abs(fill() - rest) < 0.01) == true }
    }

    func testMountedSidebarKeepsSelectionThroughReorderAndRecoversWhenHidden() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try connectedSession(defaults: defaults)
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        root.loaded = true
        root.hero.settings.isEnabled = false
        let host = NSHostingView(rootView: MacBrowser(library: root).environment(session)
            .defaultAppStorage(defaults).environment(\._accessibilityReduceMotion, false))
        let window = offscreenWindow(size: .init(width: 1040, height: 680))
        window.alphaValue = 1
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func sidebar(_ view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for child in view.subviews {
                if let table = sidebar(child) { return table }
            }
            return nil
        }
        func expectSidebar(rows: Int, selected: Int) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            repeat {
                await Task.yield()
                host.layoutSubtreeIfNeeded()
                if let table = sidebar(host), table.numberOfRows == rows, table.selectedRow == selected { return }
            } while ContinuousClock.now < deadline
            let table = try XCTUnwrap(sidebar(host))
            XCTAssertEqual(table.numberOfRows, rows)
            XCTAssertEqual(table.selectedRow, selected)
        }
        try await expectSidebar(rows: 3, selected: 0)
        let table = try XCTUnwrap(sidebar(host))
        XCTAssertTrue(MacNavigationSettings.canEdit(session))
        let row = table.convert(table.rect(ofRow: 1), to: nil)
        try await drag(window, from: CGPoint(x: row.midX, y: row.midY), by: row.height,
                       library: root, target: Key.homeKey, table: table)
        XCTAssertEqual(MacNavigationPlan(library: root).destinations, [.search, .home, .watchlist])
        try await expectSidebar(rows: 3, selected: 1)
        MacNavigationPlan(library: root).apply(.hide, to: Key.homeKey)
        try await expectSidebar(rows: 2, selected: 0)
        root.libraries = [.init(id: "records", title: "Records", kind: .folder, isMusic: true)]
        MacNavigationPlan(library: root).apply(.show, to: Key.musicKey)
        try await expectSidebar(rows: 3, selected: 0)
        root.viewer.navigation.renameDestination(Key.musicKey, to: "Vinyl", homeVisibility: root.home)
        _ = try await renderedPoint("Vinyl", in: host)
        root.libraries.append(.init(id: "tracks", title: "Tracks", kind: .folder, isMusic: true))
        try await expectSidebar(rows: 4, selected: 0)
        let last = table.convert(table.rect(ofRow: 3), to: nil)
        try await drag(window, from: CGPoint(x: last.midX, y: last.midY), by: row.height,
                       library: root, target: Key.watchlistKey)
        XCTAssertEqual(MacNavigationPlan(library: root).sections.enabled, [Key.searchKey, Key.musicKey, Key.watchlistKey])
        try await expectSidebar(rows: 4, selected: 0)
        try captureControl(renderedShelf(host), name: "Sidebar-Music-Flat")
        try click(window, at: CGPoint(x: last.midX, y: last.midY))
        try await expectSidebar(rows: 4, selected: 3)
    }

    private func drag(_ window: NSWindow, from point: CGPoint, by distance: CGFloat,
                      library: MacLibrary, target: String, table: NSTableView? = nil) async throws {
        let initial = MacNavigationPlan(library: library).sections
        try await dragRow(window, from: point, by: distance, target: target, table: table) {
            XCTAssertEqual(MacNavigationPlan(library: library).sections, initial)
        }
    }
}

@MainActor
extension XCTestCase {
    func reorderGrip<Key: Hashable>(_ key: Key, in view: NSView) -> MacReorderGrip<Key>.Grip? {
        if let grip = view as? MacReorderGrip<Key>.Grip, grip.input?.key == key { return grip }
        for child in view.subviews {
            if let grip = reorderGrip(key, in: child) { return grip }
        }
        return nil
    }

    func dragRow<Key: Hashable>(_ key: Key, to target: Key, in host: NSView,
                                beforeRelease: () throws -> Void = {}) async throws {
        let grip = try XCTUnwrap(reorderGrip(key, in: host))
        let destination = try XCTUnwrap(reorderGrip(target, in: host))
        let frame = grip.convert(grip.bounds, to: nil)
        let distance = destination.convert(destination.bounds, to: nil).midY - frame.midY
        try await dragRow(XCTUnwrap(grip.window), from: CGPoint(x: frame.midX, y: frame.midY),
                          by: distance, target: target, beforeRelease: beforeRelease)
    }

    fileprivate func dragRow<Key: Hashable>(_ window: NSWindow, from point: CGPoint, by distance: CGFloat,
                                           target: Key, table: NSTableView? = nil,
                                           beforeRelease: () throws -> Void) async throws {
        let host = try XCTUnwrap(window.contentView)
        let hit = host.hitTest(try XCTUnwrap(host.superview).convert(point, from: nil))
        let grip = try XCTUnwrap(hit as? MacReorderGrip<Key>.Grip, "\(String(describing: hit))")
        let reorder = try XCTUnwrap(grip.input?.reorder)
        func neighborY() -> CGFloat? {
            guard let neighbor = reorderGrip(target, in: host), let document = neighbor.enclosingScrollView?.documentView else { return nil }
            return neighbor.convert(neighbor.bounds, to: document).midY
        }
        let initialY = neighborY()
        func send(_ type: NSEvent.EventType, _ fraction: CGFloat) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type,
                location: CGPoint(x: point.x, y: point.y + distance * fraction),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            NSApp.postEvent(event, atStart: true)
            let queued = try XCTUnwrap(window.nextEvent(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp],
                                                       until: .distantPast, inMode: .default, dequeue: true))
            NSApp.sendEvent(queued)
        }
        try send(.leftMouseDown, 0)
        try send(.leftMouseDragged, min(0.2, 8 / abs(distance)))
        let lift = try XCTUnwrap(reorder.lift)
        XCTAssertEqual(lift.source, lift.target)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        await Task.yield()
        try send(.leftMouseDragged, 0.9)
        XCTAssertEqual(lift.order[lift.target], target)
        if let table {
            let deadline = ContinuousClock.now + .seconds(1)
            var displaced = false
            repeat {
                try await Task.sleep(for: .milliseconds(10))
                let row = table.rowView(atRow: 1, makeIfNecessary: false)
                if table.selectedRow == 1, let y = row?.layer?.presentation()?.frame.minY,
                   y > 1, y < distance - 1 { displaced = true }
            } while !displaced && ContinuousClock.now < deadline
            XCTAssertTrue(displaced, "The selected row should slide into the gap before release")
        } else if grip.input?.select == nil {
            let deadline = ContinuousClock.now + .seconds(1)
            let initial = try XCTUnwrap(initialY)
            func displacement() -> CGFloat {
                ((neighborY() ?? initial) - initial) * (distance < 0 ? -1 : 1)
            }
            while displacement() <= 0, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertGreaterThan(displacement(), 0, "The neighboring row should move before release")
        }
        try beforeRelease()
        try send(.leftMouseUp, 0.9)
        let deadline = ContinuousClock.now + .seconds(2)
        while reorder.lift != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(reorder.lift)
    }
}
