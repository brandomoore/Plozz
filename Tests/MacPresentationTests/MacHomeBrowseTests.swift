import CoreModels
import FeatureAuthCore
import HomeBrowseKit
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacHomeBrowseTests: XCTestCase {
    private func session(at address: URL, users: [String]) throws -> MacSession {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        for id in users {
            session.choosingServer = true
            let server = MediaServer(id: id, name: id, baseURL: address, provider: .jellyfin)
            try session.connect(UserSession(server: server, userID: id, userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        }
        session.choosingServer = false
        return session
    }

    func testDesktopEligibilityUsesLoadedCardsNotProviderContinuation() throws {
        let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.recentlyAdded) })
        let items = (0..<11).map { MediaItem(id: "\($0)", title: "Film \($0)", kind: .movie) }
        var row = HomeRow(kind: .recentlyAdded, items: Array(items.prefix(10)))
        row.hasMore = true
        XCTAssertFalse(MacHomeBrowseRoute.supports(.init(choice: choice, source: .home(row))))
        row.items = items
        row.hasMore = false
        XCTAssertTrue(MacHomeBrowseRoute.supports(.init(choice: choice, source: .home(row))))
        row.failure = .accessRestricted
        XCTAssertFalse(MacHomeBrowseRoute.supports(.init(choice: choice, source: .home(row))))
    }

    func testMountedSeeAllOpensTheWholeNamedRowAndPopsBack() async throws {
        let artwork = LinearGradient(colors: [.indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing)
            .frame(width: 210, height: 315).overlay { Image(systemName: "moon.stars.fill").font(.system(size: 56)) }
        let poster = try XCTUnwrap(ImageRenderer(content: artwork).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("/Images/Primary") {
                return .init(headers: ["Content-Type": "image/tiff"], body: poster)
            }
            if request.target.contains("/Latest") {
                let items = (1...28).map { #"{"Id":"\#($0)","Type":"Movie","Name":"Film \#($0)","ImageTags":{"Primary":"art"}}"# }
                return .json("[\(items.joined(separator: ","))]")
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let session = try session(at: await server.start(), users: ["viewer"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        root.hero.settings.isEnabled = false
        root.home.setGlobalRowEnabled(false, for: .watchlist)
        root.home.setHomeRowName("Orbit", for: .global(.recentlyAdded))
        root.libraries = [.init(id: "films", title: "Films", kind: .movie)]
        root.recent = try await root.provider.latest(limit: 20).prefix(20).map {
            $0.taggingSource(root.account.id).taggingLibrary("films")
        }
        let firstPoster = try XCTUnwrap(root.recent.first?.posterURL)
        _ = try await root.artwork.image(url: firstPoster, maxPixels: 560, library: root)
        root.loaded = true
        let choices = MacHome.choices(for: root)
        let row = HomeRowID.global(.recentlyAdded)
        root.home.applyRows(.init(enabled: [row], disabled: choices.map(\.id).filter { $0 != row }), choices: choices)
        let path = NavigationState()
        let binding = Binding(get: { path.value }, set: { path.value = $0 })
        let host = NSHostingView(rootView: NavigationStack(path: binding) {
            MacHome(library: root, openDetails: { _ in }, openLibrary: { _ in })
                .navigationDestination(for: MacHomeBrowseRoute.self) { route in
                    MacRowGrid(library: root, model: route.model, home: route)
                        .onAppear { path.opened = route }
                        .onDisappear { path.opened = nil }
                }
        }.environment(\.macBrowserPath, binding).background { MacPageBackground() }
            .environment(session).macAppearance(session.appearance).environment(\._accessibilityReduceMotion, true))
        host.sizingOptions = []
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func wait(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            while !condition() {
                guard ContinuousClock.now < deadline else { throw AppError.invalidResponse }
                try await Task.sleep(for: .milliseconds(15))
            }
        }
        func capture(_ name: String) throws {
            let image = try renderedShelf(host)
            let attachment = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                          uniformTypeIdentifier: "public.png")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        try await wait { host.subviews.contains { $0 is NSScrollView || !$0.subviews.isEmpty } }
        try capture("Home-Row")
        try click(window, at: .init(x: 87, y: host.bounds.height - 36))
        try await wait { path.opened?.model.items.count == 28 }
        XCTAssertEqual(path.opened?.rowID, row)
        XCTAssertEqual(path.opened?.model.title, "Orbit")
        try capture("Home-Grid")
        binding.wrappedValue.removeLast()
        try await wait { path.opened == nil }
        XCTAssertTrue(path.value.isEmpty)
    }

    @Observable fileprivate final class NavigationState {
        var value = NavigationPath()
        var opened: MacHomeBrowseRoute?
    }

    func testWatchlistSortsAndFiltersBeyondPreviewAndRetiresOnProfileChange() async throws {
        let session = try session(at: XCTUnwrap(URL(string: "https://fixture.invalid")), users: ["viewer"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate(); session.library?.deactivate() }
        root.home.setGlobalRowEnabled(true, for: .watchlist)
        let account = root.account.id
        root.home.setEnabled(false, for: "\(account):hidden")
        var saved = (0..<40).map {
            MediaItem(id: "\($0)", title: "Film \($0)", kind: .movie, sourceAccountID: account)
        }
        saved += [
            MediaItem(id: "z", title: "Zenith", kind: .series, sourceAccountID: account),
            MediaItem(id: "a", title: "Alpine", kind: .series, sourceAccountID: account, libraryID: "hidden")
        ]
        let row = try XCTUnwrap(root.homePresentations(saved: saved).first { $0.id == .global(.watchlist) })
        let route = try XCTUnwrap(MacHomeBrowseRoute(row: row, title: Text("Watchlist"), library: root,
                                                    session: session, saved: saved))
        route.model.query.media = .shows
        route.model.query.sort = .init(field: .name, direction: .ascending)
        await route.model.load()
        XCTAssertEqual(route.visibleItems(route.model.items, in: root).map(\.id), ["a", "z"])
        session.addProfile(named: "Other")
        XCTAssertFalse(route.model.scopeIsCurrent)
        XCTAssertTrue(route.model.items.isEmpty)
    }

    func testLibraryBrowsePagesOnlyClickedOwnerAndRejectsHiddenRows() async throws {
        let server = try LoopbackHTTPServer { request in
            guard request.target.contains("/Items/Latest"), request.target.contains("ParentId=films") else {
                return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
            let user = request.target.contains("/west/") ? "west" : "east"
            let movies = (0..<25).map {
                #"{"Id":"\#($0)","Name":"\#(user) \#($0)","Type":"Movie"}"#
            }
            return .json("[\(movies.joined(separator: ","))]")
        }
        addTeardownBlock { await server.stop() }
        let session = try session(at: await server.start(), users: ["east", "west"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        let owner = try XCTUnwrap(root.additional.first)
        for source in [root, owner] {
            source.libraries = [.init(id: "films", title: "Films", kind: .movie)]
        }
        let library = try XCTUnwrap(owner.accountLibraries.first)
        let id = HomeRowID.library(library.key, kind: .recentlyAdded)
        let choices = MacHome.choices(for: root)
        root.home.applyRows(.init(enabled: [id], disabled: choices.map(\.id).filter { $0 != id }), choices: choices)
        await root.shelves.load(root.shelfRequests(discovering: false), for: root)
        let row = try XCTUnwrap(root.homePresentations(saved: []).first { $0.id == id })
        let route = try XCTUnwrap(MacHomeBrowseRoute(row: row, title: Text("Films"), library: root,
                                                    session: session, saved: []))
        await route.model.load()
        XCTAssertNil(route.model.error)
        let items = route.visibleItems(route.model.items, in: root)
        XCTAssertEqual(items.count, 25)
        XCTAssertTrue(items.allSatisfy { $0.sourceAccountID == owner.account.id && $0.libraryID == "films" })
        XCTAssertEqual(items.last?.title, "\(owner.account.userID) 24")
        root.home.setEnabled(false, for: library.key)
        XCTAssertFalse(route.model.scopeIsCurrent)
        XCTAssertTrue(route.model.items.isEmpty)
        XCTAssertNil(MacHomeBrowseRoute(row: row, title: Text("Films"), library: root, session: session, saved: []))
    }
}
