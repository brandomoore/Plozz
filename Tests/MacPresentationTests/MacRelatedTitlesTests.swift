import AppKit
import CoreModels
import FeatureAuthCore
import MetadataKit
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacRelatedTitlesTests: XCTestCase {
    private struct Recommendations: RelatedTitlesProviding {
        let id = MetadataSource.tmdb
        let isEnabled = true

        func relatedTitles(for query: MetadataQuery, limit: Int) async -> [RelatedTitle] {
            [RelatedTitle(title: "Harbour", kind: .movie, providerIDs: ["Tmdb": "280"], source: .tmdb)]
        }
    }

    func testRecommendationsRequirePublicIDsAndExcludePrivateMedia() throws {
        let config = MetadataProviderConfig(tmdb: .proxy(baseURL: try XCTUnwrap(URL(string: "https://example.invalid"))))
        var item = MediaItem(id: "local", title: "Harbour", kind: .movie)
        XCTAssertTrue(MacRelatedTitles.providers(for: item, config: config).isEmpty)
        item.providerIDs = ["Tmdb": "280"]
        XCTAssertEqual(MacRelatedTitles.providers(for: item, config: config).map(\.id), [.tmdb])
        XCTAssertTrue(MacRelatedTitles.providers(for: item, config: .init(tmdb: .disabled)).isEmpty)
        item.isPersonalVideo = true
        XCTAssertTrue(MacRelatedTitles.providers(for: item, config: config).isEmpty)
        item.isPersonalVideo = false
        item.providerIDs = ["Tmdb": "not-a-catalog-id"]
        XCTAssertTrue(MacRelatedTitles.providers(for: item, config: config).isEmpty)
    }

    func testSeeAllInvalidatesTheGridAfterLibraryAccessChanges() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "s", name: "Films", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        session.viewer?.related.enabled = true
        let items = (1...11).map {
            MediaItem(id: "\($0)", title: "Coast \($0)", kind: .movie, sourceAccountID: root.account.id, libraryID: "films")
        }
        let host = NSHostingView(rootView: NavigationStack {
            ScrollView {
                MacRail(title: "Related", items: items, captionView: .related,
                        browse: .page(.related(root.discoveryScope, items))).padding(.vertical, 18)
            }
            .navigationDestination(for: MacRailRoute.self) { $0.destination(in: root) }
        }.environment(session).macAppearance(session.appearance))
        host.sizingOptions = []
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func scrollHeight(_ view: NSView) -> CGFloat {
            if let scroll = view as? NSScrollView, let document = scroll.documentView, document.bounds.height > 480 {
                return document.bounds.height
            }
            return view.subviews.map(scrollHeight).max() ?? 0
        }
        func waitForGrid(_ visible: Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            repeat {
                await Task.yield()
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                if (scrollHeight(host) > 480) == visible { return }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < deadline
            XCTFail("Related grid visibility did not become \(visible)")
            throw AppError.invalidResponse
        }
        try await waitForGrid(false)
        try click(window, at: .init(x: MacRailLayout.inset + 76, y: 480 - 30))
        try await waitForGrid(true)
        root.home.setEnabled(false, for: "\(root.account.id):films")
        try await waitForGrid(false)
    }

    func testRelatedOpensVerifiedLibraryCopyAndDropsItWhenHidden() async throws {
        let poster = try XCTUnwrap(ImageRenderer(content:
            LinearGradient(colors: [.orange, .red], startPoint: .top, endPoint: .bottom)
                .frame(width: 220, height: 330).overlay {
                    Image(systemName: "sailboat.fill").font(.system(size: 94)).foregroundStyle(.white)
                }).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("/Images/Primary") {
                return .init(headers: ["Content-Type": "image/tiff"], body: poster)
            }
            if request.target.hasPrefix("/Users/u/Views") {
                return .json(#"{"Items":[{"Id":"hidden","Name":"Private"},{"Id":"films","Name":"Films"}]}"#)
            }
            if request.target.contains("searchTerm=Harbour"), request.target.contains("ParentId=films") {
                return .json(#"{"Items":[{"Id":"wrong","Type":"Movie","Name":"Harbour","ProviderIds":{"Tmdb":"999"}},{"Id":"owned","Type":"Movie","Name":"Port of Call","ProviderIds":{"Tmdb":"280"},"ImageTags":{"Primary":"art"}}]}"#)
            }
            return .json(#"{"Items":[]}"#)
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let media = MediaServer(id: "fixture", name: "Cinema", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: media, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let viewer = try XCTUnwrap(session.viewer)
        library.home.setEnabled(false, for: "\(library.account.id):hidden")
        let seed = MediaItem(id: "seed", title: "The Coast", kind: .movie, providerIDs: ["Tmdb": "200"],
                             sourceAccountID: library.account.id, libraryID: "films")
        var opened: MediaItem?
        let row = MacRelatedTitles(owner: library, item: seed, resolver: .init(providers: [Recommendations()]),
                                   store: RelatedTitlesStore(directory: nil))
        let host = NSHostingView(rootView: NavigationStack {
            ScrollView { row.padding(.vertical, 18) }
                .navigationDestination(for: MacTitleRoute.self) { route in
                    Text(verbatim: route.item.title).onAppear { opened = route.item }
                }
        }.frame(width: 760, height: 390).background { MacPageBackground() }.environment(session).macAppearance(viewer.appearance))
        host.sizingOptions = []
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 390),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        await Task.yield()
        func rendered() throws -> NSBitmapImageRep {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            return image
        }
        func waitForCard(_ visible: Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            repeat {
                let image = try rendered()
                let scale = image.pixelsWide / 760
                let pixel = try XCTUnwrap(image.colorAt(x: 65 * scale, y: 117 * scale)?.usingColorSpace(.sRGB))
                if (pixel.redComponent > pixel.blueComponent + 0.55) == visible { return }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < deadline
            XCTFail("Related card visibility did not become \(visible)")
            throw AppError.invalidResponse
        }
        XCTAssertFalse(viewer.related.enabled)
        try await waitForCard(false)
        viewer.related.enabled = true
        try await waitForCard(true)
        let image = try rendered()
        let shot = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                 uniformTypeIdentifier: "public.png")
        shot.name = "Related-Verified"
        shot.lifetime = .keepAlways
        add(shot)
        library.home.setEnabled(false, for: "\(library.account.id):films")
        try await waitForCard(false)
        library.home.setEnabled(true, for: "\(library.account.id):films")
        try await waitForCard(true)
        try click(window, at: .init(x: 85, y: host.bounds.height - 120))
        let deadline = ContinuousClock.now + .seconds(4)
        while opened == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(opened?.id, "owned")
        XCTAssertEqual(opened?.title, "Port of Call")
        XCTAssertEqual(opened?.sourceAccountID, library.account.id)
        XCTAssertEqual(opened?.libraryID, "films")
        let queries = await server.requests.filter { $0.target.contains("searchTerm=") }
        XCTAssertFalse(queries.isEmpty)
        XCTAssertTrue(queries.allSatisfy { $0.target.contains("ParentId=films") })
        session.addProfile(named: "Other")
        XCTAssertFalse(try XCTUnwrap(session.viewer).related.enabled)
    }
}
