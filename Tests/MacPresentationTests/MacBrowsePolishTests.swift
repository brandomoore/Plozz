import AppKit
import CoreModels
import FeatureAuthCore
import HomeBrowseKit
import SharedRendering
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacBrowsePolishTests: XCTestCase {
    func testStudioSearchShowsFastMoviesMergesOwnersAndRejectsLateAndDeniedResults() async throws {
        let slow = AsyncStream.makeStream(of: Void.self)
        let hidden = AsyncStream.makeStream(of: Void.self)
        let switched = AsyncStream.makeStream(of: Void.self)
        defer {
            slow.continuation.finish()
            hidden.continuation.finish()
            switched.continuation.finish()
        }
        func art(_ colors: [Color], _ symbol: String) throws -> Data {
            try XCTUnwrap(ImageRenderer(content:
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    .frame(width: 220, height: 330).overlay {
                        Image(systemName: symbol).font(.system(size: 72)).foregroundStyle(.white)
                    }).nsImage?.tiffRepresentation)
        }
        let posters = try ["bay": art([.orange, .red], "sailboat.fill"), "moon": art([.teal, .indigo], "moon.stars.fill"),
                           "peak": art([.mint, .green], "mountain.2.fill")]
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            let parameters = URLComponents(string: request.target)?.queryItems ?? []
            func parameter(_ key: String) -> String? { parameters.first { $0.name == key }?.value }
            let west = path.contains("/west/") || parameter("UserId") == "west"
            if path.contains("/Images/Primary"), let id = path.split(separator: "/").dropFirst().first,
               let image = posters[String(id)] {
                return .init(headers: ["Content-Type": "image/tiff"], body: image)
            }
            if path.hasSuffix("/Views") {
                return .json(#"{"Items":[{"Id":"films","Name":"Movies","CollectionType":"movies"},{"Id":"hidden","Name":"Hidden","CollectionType":"movies"}]}"#)
            }
            if path.hasSuffix("/SpecialFeatures") || path.hasSuffix("/LocalTrailers") { return .json("[]") }
            if parameter("Ids") == "bay" {
                return .json(#"{"Items":[{"Id":"bay","Name":"Across the Bay","Type":"Movie","ProviderIds":{"Tmdb":"100"}}]}"#)
            }
            if path == "/Studios", let term = parameter("SearchTerm") {
                if west && term == "Northlight" { for await _ in slow.stream { break } }
                if west && term == "Sundial" { return .init(status: 403) }
                if term == "North" { for await _ in hidden.stream { break } }
                if term == "Northl" { for await _ in switched.stream { break } }
                let id = west ? "west-studio" : "east-studio"
                return .json(#"{"Items":[{"Id":"\#(id)","Name":"Northlight Pictures","Type":"Studio"}],"TotalRecordCount":1}"#)
            }
            if let studio = parameter("StudioIds") {
                guard studio == (west ? "west-studio" : "east-studio"), parameter("ParentId") == "films" else {
                    return .init(status: 400)
                }
                let index = parameter("StartIndex") == "1" ? 1 : 0
                let id = index == 0 ? "bay" : west ? "peak" : "moon"
                let title = index == 0 ? "Across the Bay" : west ? "High Country" : "Moonrise"
                let external = index == 0 ? 100 : west ? 101 : 102
                return .json(#"{"Items":[{"Id":"\#(id)","Name":"\#(title)","Type":"Movie","ImageTags":{"Primary":"art"},"ParentId":"films","ProviderIds":{"Tmdb":"\#(external)"},"Studios":[{"Id":"\#(studio)","Name":"Northlight Pictures"}]}],"StartIndex":\#(index),"TotalRecordCount":2}"#)
            }
            if parameter("searchTerm") == "Northlight Pictures" {
                return .json(#"{"Items":[{"Id":"title","Name":"Northlight Pictures","Type":"Movie"}]}"#)
            }
            if west && parameter("searchTerm") == "Sundial" {
                return .json(#"{"Items":[{"Id":"denied","Name":"Sundial","Type":"Movie"}]}"#)
            }
            if !west && parameter("searchTerm") == "Sundial" {
                return .json(#"{"Items":[{"Id":"healthy","Name":"Sundial Coast","Type":"Movie"}]}"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let address = try await server.start()
        for id in ["east", "west"] {
            let media = MediaServer(id: id, name: id.capitalized, baseURL: address, provider: .jellyfin)
            session.choosingServer = true
            try session.connect(UserSession(server: media, userID: id, userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        }
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let owners = [library] + library.additional
        for owner in owners { library.home.setEnabled(false, for: "\(owner.account.id):hidden") }
        let search = MacSearchState()
        search.query = "Northlight"
        let request = search.request(in: library)
        let host = NSHostingView(rootView: StudioHost(library: library, search: search, request: request)
            .environment(session).background { MacPageBackground() }.macAppearance(session.appearance))
        host.sizingOptions = []
        let window = backgroundFixturePanel(size: .init(width: 760, height: 440))
        window.contentView = host
        let start = ContinuousClock.now
        window.orderBack(nil)
        defer { window.close() }
        func color(_ x: Int) -> NSColor? {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let area = CGRect(x: CGFloat(x), y: host.isFlipped ? 109 : 327, width: 4, height: 4)
            guard let image = host.bitmapImageRepForCachingDisplay(in: area) else { return nil }
            host.cacheDisplay(in: area, to: image)
            return image.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB)
        }
        try await waitFor("Fast studio results were blocked by the west server") {
            guard let pixel = color(60) else { return false }
            return pixel.redComponent > pixel.blueComponent + 0.55
        }
        let first = start.duration(to: .now)
        let pending = search.results(for: request, in: library)
        XCTAssertTrue(pending.loading)
        XCTAssertEqual(pending.items.map(\.id), ["bay", "moon"])
        let reached = await server.requests.contains { $0.target.hasPrefix("/Studios?") && $0.target.contains("UserId=west") }
        XCTAssertTrue(reached)
        slow.continuation.finish()
        try await waitFor("Merged studio search didn't render all three posters") {
            guard !search.results(for: request, in: library).loading,
                  let first = color(60), let second = color(232), let third = color(415) else { return false }
            return first.redComponent > first.blueComponent + 0.55
                && [second, third].allSatisfy { $0.saturationComponent > 0.45 && $0.brightnessComponent > 0.58 }
        }
        print("MAC_STUDIO firstRendered=\(first) allRendered=\(start.duration(to: .now))")
        let results = search.results(for: request, in: library)
        XCTAssertNil(results.failure)
        XCTAssertEqual(Set(results.items.map(\.id)), ["bay", "moon", "peak"])
        XCTAssertEqual(results.items.count, 3)
        XCTAssertEqual(Set(results.items.first { $0.id == "bay" }?.sources.map(\.accountID) ?? []), Set(owners.map(\.account.id)))
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let shot = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        shot.name = "Studio-Merged"
        shot.lifetime = .keepAlways
        add(shot)
        let owner = try XCTUnwrap(results.items.first?.sourceAccountID.flatMap { library.source($0) })
        try click(window, at: .init(x: 67, y: host.bounds.height - 111))
        try await waitFor("Studio movie did not open on its owning server") {
            await server.requests.contains {
                $0.target.hasPrefix("/Users/\(owner.account.userID)/Items?") && $0.target.contains("Ids=bay")
            }
        }
        window.contentView = nil
        for term in ["Northlight Pictures", "Sundial"] {
            search.query = term
            let next = search.request(in: library)
            await search.load(next, in: library)
            let final = search.results(for: next, in: library)
            if term == "Sundial" {
                XCTAssertEqual(final.items.map(\.id), ["healthy"])
                XCTAssertNotNil(final.failure)
            } else {
                XCTAssertEqual(final.items.first?.id, "title")
                XCTAssertEqual(Set(final.items.map(\.id)), ["title", "moon", "bay", "peak"])
            }
        }
        for term in ["North", "Northl"] {
            search.query = term
            let next = search.request(in: library)
            let task = Task { await search.load(next, in: library) }
            defer { task.cancel() }
            try await waitFor("No pending studio query") {
                await server.requests.contains { $0.target.contains("NameStartsWith=\(term)&") }
            }
            if term == "North" {
                library.home.setEnabled(false, for: "\(library.account.id):films")
                hidden.continuation.finish()
            } else {
                session.addProfile(named: "Other")
                switched.continuation.finish()
            }
            await task.value
            XCTAssertTrue(search.results(for: next, in: library).items.isEmpty)
        }
        let requests = await server.requests
        XCTAssertFalse(requests.contains { $0.target.contains("ParentId=hidden") })
    }

    private struct StudioHost: View {
        let library: MacLibrary
        let search: MacSearchState
        let request: MacSearchState.Request
        @State private var path = NavigationPath()

        var body: some View {
            NavigationStack(path: $path) {
                MacSearchResults(library: library, search: search, request: request)
                    .navigationDestination(for: MacTitleRoute.self) { route in
                        if let owner = library.source(route.item.sourceAccountID) {
                            MacDetail(library: owner, item: route.item)
                        }
                    }
            }
            .environment(\.macBrowserPath, $path)
        }
    }

    func testTagGridMatchesSparseLibrariesSortsFiltersAndRetiresWithViewer() async throws {
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.hasSuffix("/Views") {
                return .json(#"{"Items":[{"Id":"films","Name":"Movies","CollectionType":"movies"},{"Id":"private","Name":"Hidden","CollectionType":"movies"}]}"#)
            }
            guard request.target.contains("Tags=Night"), request.target.contains("ParentId=films") else {
                return .init(status: 400)
            }
            if path.contains("/east/") {
                if request.target.contains("StartIndex=0") {
                    return .json(#"{"Items":[{"Id":"seed","Name":"Origin","Type":"Movie","Tags":["Night"]},{"Id":"wrong","Name":"Partial","Type":"Movie","Tags":["Night sky"]}],"TotalRecordCount":4}"#)
                }
                return .json(#"{"Items":[{"Id":"late","Name":"Aurora","Type":"Movie","Tags":[" NIGHT "]},{"Id":"copy","Name":"Shore","Type":"Movie","ProviderIds":{"Tmdb":"9"},"Tags":["Night"]}],"TotalRecordCount":4}"#)
            }
            return .json(#"{"Items":[{"Id":"alternate","Name":"Origin","Type":"Movie","ProviderIds":{"Tmdb":"1"},"Tags":["Night"]},{"Id":"seaside","Name":"Shore","Type":"Movie","ProviderIds":{"Tmdb":"9"},"Tags":["Night"]},{"Id":"seed","Name":"Journey","Type":"Series","Tags":["Night"]}],"TotalRecordCount":3}"#)
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let address = try await server.start()
        for id in ["east", "west"] {
            let media = MediaServer(id: id, name: id, baseURL: address, provider: .jellyfin)
            session.choosingServer = true
            try session.connect(UserSession(server: media, userID: id, userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        }
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        let owners = [root] + root.additional
        let east = try XCTUnwrap(owners.first { $0.account.userID == "east" })
        for owner in owners { root.home.setEnabled(false, for: "\(owner.account.id):private") }
        let origin = MediaItem(id: "seed", title: "Origin", kind: .movie, tags: ["Night"], providerIDs: ["Tmdb": "1"],
                               sourceAccountID: east.account.id, libraryID: "films")
        let model = try XCTUnwrap(root.tagBrowser("Night", excluding: origin, seed: nil, session: session))
        await model.load()
        XCTAssertNil(model.error)
        model.query.sort = .init(field: .name, direction: .ascending)
        await model.load()
        XCTAssertNil(model.error)
        XCTAssertEqual(model.items.map(\.title), ["Aurora", "Journey", "Shore"])
        XCTAssertTrue(model.items.allSatisfy { $0.libraryID == "films" })
        model.query.media = .shows
        await model.load()
        XCTAssertEqual(model.items.map(\.title), ["Journey"])
        let requests = await server.requests
        XCTAssertFalse(requests.contains { $0.target.contains("ParentId=private") })
        XCTAssertTrue(requests.contains { $0.target.contains("StartIndex=2") })
        root.home.setEnabled(false, for: "\(east.account.id):films")
        XCTAssertTrue(model.items.isEmpty)
        var sparse = origin
        sparse.libraryID = nil
        XCTAssertNil(root.tagBrowser("Night", excluding: sparse, seed: origin, session: session))
        root.home.setEnabled(true, for: "\(east.account.id):films")
        session.addProfile(named: "Other")
        XCTAssertFalse(model.scopeIsCurrent)
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertNil(root.tagBrowser("Night", excluding: origin, seed: nil, session: session))
    }

    func testMountedTagOpensTitleAndReturnsToSameGridAndFocusedTag() async throws {
        let poster = try XCTUnwrap(ImageRenderer(content:
            LinearGradient(colors: [.orange, .red], startPoint: .top, endPoint: .bottom)
                .frame(width: 220, height: 330).overlay {
                    Image(systemName: "moon.stars.fill").font(.system(size: 72)).foregroundStyle(.white)
                }).nsImage?.tiffRepresentation)
        let night = try XCTUnwrap(ImageRenderer(content:
            LinearGradient(colors: [.teal, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(width: 220, height: 330).overlay {
                    Image(systemName: "sparkles").font(.system(size: 78)).foregroundStyle(.white)
                }).nsImage?.tiffRepresentation)
        let source = #"{"Id":"origin","Type":"Movie","Name":"First Light","ProductionYear":2024,"Overview":"The crew reaches the edge of the solar system.","Genres":["Science Fiction","Adventure"],"Studios":[{"Name":"Horizon Pictures"}],"Tags":["A long tag that should wrap naturally when there is not enough room for every word in the window without clipping","Space travel","SPACE TRAVEL","First contact","Exploration","Deep space"]}"#
        let movie = #"{"Id":"moon","Type":"Movie","Name":"Moonrise","ProductionYear":2025,"Tags":["Space travel"],"ImageTags":{"Primary":"art"}}"#
        let show = #"{"Id":"star","Type":"Series","Name":"Starlight","ProductionYear":2023,"Tags":["Space travel"],"ImageTags":{"Primary":"art"}}"#
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.hasSuffix("/SpecialFeatures") || path.hasSuffix("/LocalTrailers") { return .json("[]") }
            if path.hasSuffix("/Views") { return .json(#"{"Items":[{"Id":"films","Name":"Films","CollectionType":"movies"}]}"#) }
            if path.contains("/Images/Primary") {
                return .init(headers: ["Content-Type": "image/tiff"], body: path.contains("/star/") ? night : poster)
            }
            if request.target.contains("Ids=origin") { return .json(#"{"Items":[\#(source)]}"#) }
            if request.target.contains("Ids=moon") { return .json(#"{"Items":[\#(movie)]}"#) }
            if request.target.contains("Tags=Space%20travel") {
                return .json(#"{"Items":[\#(source),\#(show),\#(movie)],"TotalRecordCount":3}"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let media = MediaServer(id: "s", name: "Cinema", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: media, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        let item = try await root.provider.item(id: "origin").taggingSource(root.account.id)
        XCTAssertTrue(item.tags.contains("Space travel"))
        for width in [760, 1240] {
            session.viewer?.appearance.theme = width == 760 ? .dark : .light
            let host = NSHostingView(rootView: TagHost(library: root, item: item)
                .environment(session).macAppearance(session.appearance).environment(\._accessibilityReduceTransparency, true)
                .environment(\._accessibilityReduceMotion, true))
            host.sizingOptions = []
            let window = keyboardFixtureWindow(size: .init(width: width, height: width == 760 ? 480 : 650))
            window.contentView = host
            window.orderBack(nil)
            window.makeKey()
            defer { window.close() }
            func capture(_ name: String) throws {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                              uniformTypeIdentifier: "public.png")
                attachment.name = "Tag-\(name)-\(width)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            var posterX: CGFloat = 0
            func hasPoster() -> Bool {
                host.layoutSubtreeIfNeeded()
                let area = CGRect(x: posterX, y: host.isFlipped ? 114 : host.bounds.height - 118, width: 4, height: 4)
                guard let image = host.bitmapImageRepForCachingDisplay(in: area) else { return false }
                host.cacheDisplay(in: area, to: image)
                guard let pixel = image.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB) else { return false }
                return pixel.redComponent > pixel.blueComponent + 0.55
            }
            func scroll() -> NSScrollView? { firstView(NSScrollView.self, in: host) }
            try await waitFor("Missing scrollable tag section") {
                host.layoutSubtreeIfNeeded()
                return (scroll()?.documentView?.bounds.height ?? 0) > host.bounds.height + 50
            }
            let rail = try XCTUnwrap(scroll())
            let document = try XCTUnwrap(rail.documentView)
            try await waitFor("Detail did not scroll to tags") {
                host.layoutSubtreeIfNeeded()
                document.scroll(.init(x: 0, y: document.bounds.height - rail.contentView.bounds.height))
                return rail.contentView.bounds.minY > 30 && abs(rail.contentView.bounds.maxY - document.bounds.maxY) < 1
            }
            await Task.yield()
            let offset = rail.contentView.bounds.minY
            try capture("List")
            try click(window, at: await renderedPoint("Space travel", in: host))
            posterX = try await renderedPoint("Moonrise", in: host).x
            try await waitFor("Tag did not show the matching poster") { hasPoster() }
            try capture("Grid")
            let before = await server.requests.count
            try click(window, at: .init(x: posterX, y: host.bounds.height - 114))
            try await waitFor("Tag result did not open Moonrise") {
                let requested = await server.requests.dropFirst(before).contains { $0.target.contains("Ids=moon") }
                return requested && !hasPoster()
            }
            try goBack(window)
            try await waitFor("Back did not restore tag grid") { hasPoster() }
            let space = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
            let prior = await server.requests.count
            window.sendEvent(space)
            try await waitFor("Keyboard focus didn't return to the matching movie") {
                let fetched = await server.requests.dropFirst(prior).contains { $0.target.contains("Ids=moon") }
                return fetched && !hasPoster()
            }
            try goBack(window)
            try await waitFor("The grid did not survive the second open") { hasPoster() }
            let count = await server.requests.filter { $0.target.contains("Tags=") }.count
            try goBack(window)
            try await waitFor("Back lost tag scroll position") {
                guard let current = scroll(), !hasPoster() else { return false }
                return abs(current.contentView.bounds.minY - offset) < 3
            }
            _ = try await renderedPoint("Space travel", in: host)
            try await waitFor("Tag responder was not restored") {
                window.firstResponder != nil && window.firstResponder !== window
            }
            window.sendEvent(space)
            try await waitFor("Space did not reopen the focused tag") { hasPoster() }
            let reopened = await server.requests.filter { $0.target.contains("Tags=") }
            XCTAssertEqual(reopened.count, count + 1)
        }
    }

    func testTagFilterDropsOnlyTheWatchedCopyAndRestoresKeyboardFocus() async throws {
        func poster(_ color: Color, _ symbol: String) throws -> Data {
            try XCTUnwrap(ImageRenderer(content: Rectangle().fill(color.gradient)
                .frame(width: 220, height: 330)
                .overlay { Image(systemName: symbol).font(.system(size: 72)).foregroundStyle(.white) }
            ).nsImage?.tiffRepresentation)
        }
        let posters = try ["lake": poster(.blue, "water.waves"), "peak": poster(.orange, "mountain.2.fill"),
                           "moon": poster(.purple, "moon.stars.fill")]
        let lake = #"{"Id":"lake","Name":"Blue Lake","Type":"Movie","Tags":["Night"],"ImageTags":{"Primary":"lake"}}"#
        let peak = #"{"Id":"42","Name":"High Peak","Type":"Movie","Tags":["Night"],"ImageTags":{"Primary":"peak"},"ProviderIds":{"Tmdb":"701"}}"#
        let moon = #"{"Id":"42","Name":"Moonrise","Type":"Movie","Tags":["Night"],"ImageTags":{"Primary":"moon"},"ProviderIds":{"Tmdb":"702"}}"#
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.hasSuffix("/Views") {
                return .json(#"{"Items":[{"Id":"films","Name":"Films","CollectionType":"movies"}]}"#)
            }
            if path.hasSuffix("/SpecialFeatures") || path.hasSuffix("/LocalTrailers") { return .json("[]") }
            if path.contains("/Images/Primary"), let art = posters.first(where: { request.target.contains("tag=\($0.key)") }) {
                return .init(headers: ["Content-Type": "image/tiff"], body: art.value)
            }
            if path.contains("/PlayedItems/") { return .init(status: path.contains("/east/") ? 204 : 404) }
            let east = path.contains("/east/")
            if request.target.contains("Tags=Night") {
                let items = east ? peak : "\(moon),\(lake)"
                return .json(#"{"Items":[\#(items)],"TotalRecordCount":\#(east ? 1 : 2)}"#)
            }
            if request.target.contains("Ids=42") {
                return .json(#"{"Items":[\#(east ? peak : moon)]}"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let address = try await server.start()
        for id in ["east", "west"] {
            let media = MediaServer(id: id, name: id.capitalized, baseURL: address, provider: .jellyfin)
            session.choosingServer = true
            try session.connect(UserSession(server: media, userID: id, userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        }
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        session.viewer?.appearance.theme = .dark
        let origin = MediaItem(id: "origin", title: "Opening", kind: .movie, sourceAccountID: root.account.id, libraryID: "films")
        let model = try XCTUnwrap(root.tagBrowser("Night", excluding: origin, seed: nil, session: session))
        let host = NSHostingView(rootView: FilteredTagHost(library: root, model: model)
            .environment(session).macAppearance(session.appearance)
            .environment(\._accessibilityReduceTransparency, true).environment(\._accessibilityReduceMotion, true))
        host.sizingOptions = []
        let window = keyboardFixtureWindow(size: .init(width: 760, height: 480))
        window.contentView = host
        window.setContentSize(.init(width: 760, height: 480))
        window.orderBack(nil)
        window.makeKey()
        defer { window.close() }
        func capture(_ name: String) throws {
            let image = try renderedShelf(host)
            let attachment = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                          uniformTypeIdentifier: "public.png")
            attachment.name = "TagWatch-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        func color(_ x: CGFloat) -> NSColor? {
            host.layoutSubtreeIfNeeded()
            let area = CGRect(x: x, y: host.isFlipped ? 114 : host.bounds.height - 118, width: 4, height: 4)
            guard let image = host.bitmapImageRepForCachingDisplay(in: area) else { return nil }
            host.cacheDisplay(in: area, to: image)
            return image.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB)
        }
        try await waitFor("Missing tags") { model.items.count == 3 && !model.isLoading }
        func fromTop(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            host.convert(.init(x: x, y: host.isFlipped ? y : host.bounds.height - y), to: nil)
        }
        host.layoutSubtreeIfNeeded()
        try await choose("Name", in: "Sort By") {
            try queueClick(window, at: fromTop(560, 35))
        }
        try await waitFor("Name sort wasn't applied") {
            guard let pixel = color(238) else { return false }
            return model.appliedQuery.sort?.field == .name && pixel.redComponent > pixel.blueComponent + 0.5
        }
        try await choose("Unwatched", in: "Watch status") {
            // The top of the hero-sized filter bezel must open the menu too.
            try queueClick(window, at: fromTop(668, 21))
        }
        try await waitFor("Unwatched filter wasn't applied") {
            guard let pixel = color(238) else { return false }
            return model.appliedQuery.filters.filter == .unwatched && pixel.redComponent > pixel.blueComponent + 0.5
        }
        XCTAssertEqual(model.items.map(\.title), ["Blue Lake", "High Peak", "Moonrise"])
        let query = model.query
        try capture("Before")
        let initialReads = await server.requests.filter { $0.target.contains("Tags=Night") }.count
        let revision = root.revision
        try click(window, at: fromTop(238, 114))
        try await waitFor("High Peak didn't open on the east server") {
            let requests = await server.requests
            return requests.contains { $0.target.hasPrefix("/Users/east/Items?") && $0.target.contains("Ids=42") }
                && requests.contains { $0.target.contains("SpecialFeatures") }
        }
        try capture("Detail")
        let heroHeight = MacHero.detailHeight(width: host.bounds.width, viewport: host.bounds.height)
        try click(window, at: fromTop(MacDetail.pageInset + 125, heroHeight - 42))
        try await waitFor("Watched action did not commit") { root.revision != revision }
        try goBack(window)
        try await waitFor("Unwatched didn't remove just the east copy") {
            guard model.items.map(\.title) == ["Blue Lake", "Moonrise"], let pixel = color(238) else { return false }
            return pixel.blueComponent > pixel.greenComponent + 0.35 && pixel.redComponent > pixel.greenComponent + 0.25
        }
        XCTAssertEqual(model.items.last?.sourceAccountID, root.account.id)
        XCTAssertEqual(model.query, query)
        XCTAssertEqual(model.appliedQuery, query)
        try capture("After")
        let prior = await server.requests
        XCTAssertEqual(prior.filter { $0.target.contains("Tags=Night") }.count, initialReads)
        let writes = prior.filter { $0.target.contains("/PlayedItems/") }
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.first?.method, "POST")
        XCTAssertTrue(writes.first?.target.hasPrefix("/Users/east/PlayedItems/42") == true)
        let space = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        window.sendEvent(space)
        try await waitFor("Space did not open the surviving card in the same slot") {
            await server.requests.dropFirst(prior.count).contains {
                $0.target.hasPrefix("/Users/west/Items?") && $0.target.contains("Ids=42")
            }
        }
        let survivor = try XCTUnwrap(model.items.last)
        do {
            try await root.toggle(survivor, favorite: false)
            XCTFail("Failed watch write was accepted")
        } catch AppError.notFound {}
        XCTAssertEqual(model.items.map(\.title), ["Blue Lake", "Moonrise"])
    }

    private struct FilteredTagHost: View {
        let library: MacLibrary
        let model: HomeRowBrowseModel
        @State private var path = NavigationPath()

        var body: some View {
            NavigationStack(path: $path) {
                MacTagGrid(library: library, model: model)
                    .navigationDestination(for: MacTitleRoute.self) { route in
                        if let owner = library.source(route.item.sourceAccountID) {
                            MacDetail(library: owner, item: route.item)
                        }
                    }
            }
            .environment(\.macBrowserPath, $path)
            .background { MacPageBackground() }
        }
    }

    private struct TagHost: View {
        let library: MacLibrary
        let item: MediaItem
        @State private var path = NavigationPath()

        var body: some View {
            NavigationStack(path: $path) {
                MacDetail(library: library, item: item)
                    .navigationDestination(for: HomeRowBrowseModel.self) { model in
                        MacTagGrid(library: library, model: model)
                    }
                    .navigationDestination(for: MacTitleRoute.self) { route in
                        MacDetail(library: library, item: route.item)
                    }
            }
            .environment(\.macBrowserPath, $path)
            .background { MacPageBackground() }
        }
    }

    func testPeopleKeepNamesakesSeparateAndDropLateCreditsOnProfileSwitch() async throws {
        let gate = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish() }
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            let first = path.contains("/first/")
            let title = first ? "North Shore" : "Skyline"
            if path == "/Persons" {
                return .json(#"{"Items":[{"Id":"p","Name":"Alex Rivera","Type":"Person"}]}"#)
            }
            if request.target.contains("PersonIds=slow") {
                for await _ in gate.stream { break }
                return .json(#"{"Items":[{"Id":"late","Name":"Private","Type":"Movie"}]}"#)
            }
            if request.target.contains("PersonIds=p") {
                return .json(#"{"Items":[{"Id":"work","Name":"\#(title)","Type":"Movie","People":[{"Id":"p","Name":"Alex Rivera","Type":"Actor"}]}]}"#)
            }
            if request.target.contains("searchTerm=") {
                return .json(#"{"Items":[{"Id":"mention","Name":"Alex Rivera revisited","Type":"Movie"}]}"#)
            }
            return .json(#"{"Items":[]}"#)
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let address = try await server.start()
        for id in ["first", "second"] {
            let media = MediaServer(id: id, name: id, baseURL: address, provider: .jellyfin)
            session.choosingServer = true
            try session.connect(UserSession(server: media, userID: id, userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        }
        defer { session.library?.deactivate() }
        let library = try XCTUnwrap(session.library)
        let search = MacSearchState()
        search.query = "Alex Rivera"
        let request = search.request(in: library)
        await search.load(request, in: library)
        let results = search.results(for: request, in: library)
        XCTAssertEqual(results.people.count, 2)
        XCTAssertEqual(Set(results.people.compactMap(\.distinguishingCredit)), ["North Shore", "Skyline"])
        XCTAssertEqual(Set(results.items.prefix(2).map(\.title)), ["North Shore", "Skyline"])
        let selection = try XCTUnwrap(results.people.first)
        XCTAssertTrue(search.record(.person(selection), for: request, in: library, session: session))
        XCTAssertEqual(try session.searchHistory(for: library)?.store.results().count, 1)
        for hit in results.people {
            let owner = try XCTUnwrap(library.source(hit.accountID))
            let route = MacPersonRoute(person: hit.person, owner: owner, sources: hit.sources)
            let page = try await route.credits(in: library)
            XCTAssertEqual(page.value.map(\.title), [try XCTUnwrap(hit.distinguishingCredit)])
            XCTAssertEqual(page.value.compactMap(\.sourceAccountID), [owner.account.id])
        }
        let slow = MacPersonRoute(person: .init(id: "slow", name: "Alex Rivera"), owner: library)
        let pending = Task { try await slow.credits(in: library) }
        defer { pending.cancel() }
        try await waitFor("No pending person request") {
            await server.requests.contains { $0.target.contains("PersonIds=slow") }
        }
        session.addProfile(named: "Another viewer")
        gate.continuation.finish()
        XCTAssertFalse(library.active)
        XCTAssertTrue(search.results(for: request, in: library).people.isEmpty)
        XCTAssertNil(session.searchHistory(for: library))
        XCTAssertFalse(search.record(.person(selection), for: request, in: library, session: session))
        do {
            _ = try await pending.value
            XCTFail("An old person's credits survived the viewer change")
        } catch AppError.accessRestricted {}
    }

    func testSearchAndDetailOpenScopedPersonAndRestoreSearchOnBack() async throws {
        let poster = try XCTUnwrap(ImageRenderer(content:
            LinearGradient(colors: [.orange, .red], startPoint: .top, endPoint: .bottom)
                .frame(width: 260, height: 390).overlay {
                    Image(systemName: "water.waves").font(.system(size: 72)).foregroundStyle(.white)
                }).nsImage?.tiffRepresentation)
        let portrait = try XCTUnwrap(ImageRenderer(content:
            LinearGradient(colors: [.teal, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(width: 250, height: 250).overlay {
                    Image(systemName: "person.fill").font(.system(size: 130)).foregroundStyle(.white)
                }).nsImage?.tiffRepresentation)
        let person = #"{"Id":"person","Name":"Alex Rivera","Type":"Person","ImageTags":{"Primary":"portrait"},"Overview":"A filmmaker based on the coast."}"#
        let work = #"{"Id":"coast","Type":"Movie","Name":"The Coast","ImageTags":{"Primary":"one"},"ProductionYear":2025,"People":[{"Id":"person","Name":"Alex Rivera","Type":"Director"}]}"#
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.contains("/Images/Primary") {
                return .init(headers: ["Content-Type": "image/tiff"], body: path.contains("/person/") ? portrait : poster)
            }
            if path == "/Users/u/Views" {
                return .json(#"{"Items":[{"Id":"hidden","Name":"Private"},{"Id":"allowed","Name":"Movies"}]}"#)
            }
            if path.hasSuffix("/SpecialFeatures") || path.hasSuffix("/LocalTrailers") { return .json("[]") }
            if path == "/Persons" || request.target.contains("?Ids=person") || request.target.contains("&Ids=person") {
                return .json(#"{"Items":[\#(person)]}"#)
            }
            if request.target.contains("PersonIds=person") {
                if request.target.contains("ParentId=allowed") { return .json(#"{"Items":[\#(work)]}"#) }
                return .json(#"{"Items":[{"Id":"hidden","Name":"Hidden credit","Type":"Movie"}]}"#)
            }
            if request.target.contains("searchTerm="), request.target.contains("ParentId=allowed") {
                return .json(#"{"Items":[{"Id":"show","Name":"Alex Rivera: The Series","Type":"Series"},{"Id":"episode","Name":"Meeting Alex Rivera","Type":"Episode","SeriesId":"show"}]}"#)
            }
            if request.target.contains("Ids=coast") { return .json(#"{"Items":[\#(work)]}"#) }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let media = MediaServer(id: "s", name: "Cinema", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: media, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        session.choosingServer = false
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        root.hero.settings.isEnabled = false
        root.loaded = true
        root.home.setEnabled(false, for: "\(root.account.id):hidden")
        let search = MacSearchState()
        search.query = "Alex Rivera"
        let request = search.request(in: root)
        await search.load(request, in: root)
        let results = search.results(for: request, in: root)
        XCTAssertEqual(results.items.first?.id, "coast")
        XCTAssertEqual(results.scopes, [.topResults, .castAndCrew, .movies, .tvShows, .episodes])
        XCTAssertEqual(results.sections.first { $0.kind == .tvShows }?.items.map(\.id), ["show"])
        XCTAssertEqual(results.sections.first { $0.kind == .episodes }?.items.map(\.id), ["episode"])
        let workItem = try XCTUnwrap(results.items.first)
        let hit = try XCTUnwrap(results.people.first)
        let route = MacPersonRoute(person: hit.person, owner: root, sources: hit.sources)
        let credits = try await route.credits(in: root)
        XCTAssertEqual(credits.value.map(\.id), ["coast"])
        let url = try XCTUnwrap(workItem.posterURL)
        _ = try await root.artwork.image(url: url, maxPixels: 560, library: root)
        let others = (1...18).map { MediaPerson(id: "other\($0)", name: "Performer \($0)", kind: "Actor") }
        var actor = hit.person
        actor.role = "Morgan"
        actor.kind = "Actor"
        let cast = MediaPersonCredit.ordered(others + [actor])
        for width in [760, 1240] {
            session.viewer?.appearance.theme = width == 760 ? .dark : .light
            let window = keyboardFixtureWindow(size: .init(width: width, height: width == 760 ? 480 : 800))
            window.toolbarStyle = .unified
            window.titleVisibility = .hidden
            let host = NSHostingView(rootView: Group {
                if width == 760 { MacBrowser(library: root) }
                else { CastHost(library: root, credits: cast) }
            }.environment(session).defaultAppStorage(defaults).macAppearance(session.appearance)
                .environment(\._accessibilityReduceMotion, true))
            host.sizingOptions = []
            window.contentView = host
            window.orderBack(nil)
            window.makeKey()
            defer { window.close() }
            func capture(_ name: String) throws {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: image)
                let shot = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                         uniformTypeIdentifier: "public.png")
                shot.name = "People-\(name)-\(width)"
                shot.lifetime = .keepAlways
                add(shot)
            }
            await Task.yield()
            var previousOffset: CGFloat?
            var leading = MacPageLayout.inset
            let frame = try XCTUnwrap(host.superview)
            func field() -> NSSearchField? { firstView(NSSearchField.self, in: frame) }
            func pixel(_ x: CGFloat, _ y: CGFloat) -> NSColor? {
                host.layoutSubtreeIfNeeded()
                let rect = CGRect(x: x - 2, y: (host.isFlipped ? y : host.bounds.height - y) - 2, width: 4, height: 4)
                guard let image = host.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
                host.cacheDisplay(in: rect, to: image)
                return image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB)
            }
            let posterY: CGFloat = width == 760 ? 285 : 395
            func hasPoster() -> Bool {
                guard let pixel = pixel(leading + 27, posterY) else { return false }
                return pixel.redComponent > pixel.blueComponent + 0.4
            }
            func castRail() -> NSScrollView? {
                guard let scroll = firstView(NSScrollView.self, in: host), let view = scroll.documentView else { return nil }
                return firstView(NSScrollView.self, in: view)
            }
            if width == 760 {
                try await waitFor("Missing sidebar") { self.firstView(NSTableView.self, in: host)?.selectedRow == 0 }
                let sidebar = try XCTUnwrap(firstView(NSTableView.self, in: host))
                sidebar.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
                try await waitFor("Missing search field") { field() != nil }
                let input = try XCTUnwrap(field())
                XCTAssertTrue(window.makeFirstResponder(input))
                let editor = try XCTUnwrap(input.currentEditor() as? NSTextView)
                editor.insertText("Alex Rivera", replacementRange: editor.selectedRange())
                try await waitFor("Cannot filter to people") { self.firstView(NSSegmentedControl.self, in: host) != nil }
                let filter = try XCTUnwrap(firstView(NSSegmentedControl.self, in: host))
                leading = filter.convert(filter.bounds, to: nil).minX
                XCTAssertEqual(filter.segmentCount, 5)
                let queries = await server.requests.filter { $0.target.contains("searchTerm=") }.count
                XCTAssertTrue(try XCTUnwrap(session.searchHistory(for: root)).store.results().isEmpty)
                filter.selectedSegment = 2
                XCTAssertTrue(filter.sendAction(filter.action, to: filter.target))
                try await waitFor("Movie filter didn't show The Coast") {
                    guard let color = pixel(leading + 30, 150) else { return false }
                    return color.redComponent > color.blueComponent + 0.4
                }
                try capture("Movies")
                filter.selectedSegment = 1
                XCTAssertTrue(filter.sendAction(filter.action, to: filter.target))
                let after = await server.requests.filter { $0.target.contains("searchTerm=") }.count
                XCTAssertEqual(after, queries)
            } else {
                let layout = MacRailLayout(width: host.bounds.width - MacRailLayout.inset, preferredWidth: 112, scale: 1)
                try await waitFor("Cast rail not mounted") { (castRail()?.documentView?.bounds.width ?? 0) > 2400 }
                let rail = try XCTUnwrap(castRail())
                let document = try XCTUnwrap(rail.documentView)
                let rect = rail.convert(rail.bounds, to: nil)
                let next = CGPoint(x: rect.maxX - 30, y: rect.midY)
                let firstPage = rail.contentView.bounds.minX + CGFloat(layout.count) * layout.pitch
                try click(window, at: next)
                try await waitFor("First cast page didn't settle") {
                    host.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    return abs(rail.contentView.bounds.minX - firstPage) < 1
                }
                await Task.yield()
                try click(window, at: next)
                try await waitFor("Final cast card didn't scroll into view") {
                    abs(rail.contentView.bounds.maxX - document.bounds.maxX) < 1
                }
                previousOffset = rail.contentView.bounds.minX
            }
            let portraitX: CGFloat = width == 760 ? leading + 27 : try await renderedPoint("Alex Rivera", in: host).x
            let portraitY: CGFloat = width == 760 ? 132 : 104
            func portraitVisible() -> Bool {
                guard let color = pixel(portraitX - (width == 760 ? 19 : 34), portraitY) else { return false }
                return color.blueComponent > color.redComponent + 0.43
            }
            try await waitFor("Selected portrait not visible at \(width)") { portraitVisible() }
            try capture("Origin")
            let before = await server.requests.count
            try click(window, at: .init(x: portraitX, y: host.bounds.height - portraitY))
            try await waitFor("Portrait didn't open the person") {
                await server.requests.dropFirst(before).contains { $0.target.contains("PersonIds=person") }
            }
            try await waitFor("Known for artwork didn't appear") { hasPoster() }
            try await waitFor("Actor portrait did not resolve") {
                let x = width == 760 ? leading + 29 : (host.bounds.width - 810) / 2 + 48
                guard let color = pixel(x, width == 760 ? 79 : 126) else { return false }
                return color.blueComponent > color.redComponent + 0.4
            }
            try capture("Detail")
            let chrome = try renderedShelf(frame)
            try captureControl(chrome, name: "Actor-Window-\(width)")
            if width == 760 {
                let opened = await server.requests.count
                try click(window, at: .init(x: leading + 40, y: host.bounds.height - posterY))
                try await waitFor("Known for didn't open The Coast") {
                    let fetched = await server.requests.dropFirst(opened).contains { $0.target.contains("Ids=coast") }
                    return fetched && !hasPoster()
                }
                try goBack(window)
                try await waitFor("Back from The Coast didn't restore the person") { hasPoster() }
                // The cached poster can reappear before AppKit replaces the title's Back button.
                try await waitFor("The restored person page has no accessible Back button") {
                    window.displayIfNeeded()
                    return window.toolbar?.visibleItems?.contains { self.isBackButton($0) } == true
                }
            }
            try goBack(window)
            if width == 760 {
                try await waitFor("Search scope didn't survive Back") {
                    self.firstView(NSSegmentedControl.self, in: host)?.selectedSegment == 1 && field()?.stringValue == "Alex Rivera"
                }
            } else if let previousOffset {
                try await waitFor("Back lost the scrolled cast position") {
                    guard let rail = castRail() else { return false }
                    return abs(rail.contentView.bounds.minX - previousOffset) < 1
                }
            }
            let returned = await server.requests.count
            try await waitFor("No restored portrait at \(width)") { portraitVisible() }
            _ = try await renderedPoint("Alex Rivera", in: host)
            try await waitFor("Portrait responder not restored at \(width)") {
                window.firstResponder != nil && window.firstResponder !== window
            }
            try capture("Returned")
            let space = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
            window.sendEvent(space)
            try await waitFor("Keyboard focus did not return to the selected portrait at \(width)") {
                let selected = await server.requests.dropFirst(returned).contains {
                    $0.target.contains("?Ids=person") || $0.target.contains("&Ids=person")
                }
                return selected && hasPoster()
            }
            if width == 760 {
                try goBack(window)
                try await waitFor("Search field didn't return") { field()?.stringValue == "Alex Rivera" && portraitVisible() }
                let history = try XCTUnwrap(session.searchHistory(for: root))
                let recent = try history.store.results()
                XCTAssertEqual(recent.count, 1, "Nested titles and repeated opens should not add entries")
                guard case .person(let saved) = recent.first else { return XCTFail("Expected the selected person") }
                XCTAssertEqual(saved.id, hit.id)

                let filter = try XCTUnwrap(firstView(NSSegmentedControl.self, in: host))
                filter.selectedSegment = 2
                XCTAssertTrue(filter.sendAction(filter.action, to: filter.target))
                func movieVisible(at y: CGFloat) -> Bool {
                    guard let color = pixel(leading + 9, y) else { return false }
                    return color.redComponent > color.blueComponent + 0.4
                }
                func personVisible(at y: CGFloat) -> Bool {
                    guard let color = pixel(leading + 9, y) else { return false }
                    return color.blueComponent > color.redComponent + 0.43
                }
                func openMovie(at y: CGFloat) async throws {
                    let before = await server.requests.count
                    try click(window, at: .init(x: leading + 25, y: host.bounds.height - y))
                    try await waitFor("Movie didn't open The Coast") {
                        let fetched = await server.requests.dropFirst(before).contains { $0.target.contains("Ids=coast") }
                        return fetched && field() == nil
                    }
                    try goBack(window)
                }
                try await waitFor("Movie missing after switching filters") { movieVisible(at: 150) }
                try await openMovie(at: 150)
                try await waitFor("Movie filter didn't return") {
                    field()?.stringValue == "Alex Rivera" && movieVisible(at: 150)
                }
                let input = try XCTUnwrap(field())
                XCTAssertTrue(window.makeFirstResponder(input))
                let editor = try XCTUnwrap(input.currentEditor() as? NSTextView)
                editor.selectAll(nil)
                editor.deleteBackward(nil)
                let movieID = "item:" + workItem.stablePresentationID
                let personID = "person:" + hit.id
                let first = host.bounds.height - (try await renderedPoint("The Coast", in: host)).y
                let second = host.bounds.height - (try await renderedPoint("Alex Rivera", in: host)).y
                XCTAssertLessThan(first, second)
                try await waitFor("Recently Searched didn't show movie then person") {
                    field()?.stringValue == "" && movieVisible(at: first) && personVisible(at: second)
                }
                XCTAssertEqual(try history.store.results().map(\.id), [movieID, personID])
                try capture("Recent")
                // A full-size card mask cuts both ends off the 44 × 66 poster near its sides.
                let image = try renderedShelf(host)
                let scale = CGFloat(image.pixelsWide) / host.bounds.width
                for offset in [3, 40] {
                    let x = Int((leading + CGFloat(offset)) * scale)
                    let rows = (-44...44).filter { dy in
                        let y = Int((first + CGFloat(dy)) * scale)
                        guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                        return color.redComponent > color.blueComponent + 0.4
                    }
                    XCTAssertGreaterThanOrEqual(rows.count, 61, "Recent poster clipped at offset \(offset)")
                }
                try click(window, at: .init(x: leading + 25, y: host.bounds.height - second))
                try await waitFor("Recent person didn't reopen the credit grid") { hasPoster() }
                try goBack(window)
                try await waitFor("Reopened person didn't move ahead of the movie") {
                    field()?.stringValue == "" && personVisible(at: first) && movieVisible(at: second)
                }
                XCTAssertEqual(try history.store.results().map(\.id), [personID, movieID])
                try capture("RecentPersonFirst")
                try await openMovie(at: second)
                try await waitFor("Reopened movie didn't move ahead of the person") {
                    field()?.stringValue == "" && movieVisible(at: first) && personVisible(at: second)
                }
                XCTAssertEqual(try history.store.results().map(\.id), [movieID, personID])
                root.home.setEnabled(true, for: "\(root.account.id):hidden")
                try await waitFor("History from another library selection remained visible") {
                    !movieVisible(at: first) && !personVisible(at: second)
                }
                XCTAssertTrue(try XCTUnwrap(session.searchHistory(for: root)).store.results().isEmpty)
                root.home.setEnabled(false, for: "\(root.account.id):hidden")
                try await waitFor("Restoring library access didn't restore recent order") {
                    movieVisible(at: first) && personVisible(at: second)
                }
                try click(window, at: await renderedPoint("Clear", in: host))
                try await waitFor("Clear didn't restore editing") {
                    guard let editor = field()?.currentEditor() else { return false }
                    return window.firstResponder === editor && !movieVisible(at: first) && !personVisible(at: second)
                }
                let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
                window.sendEvent(key)
                try await waitFor("Typing after Clear didn't reach Search") { field()?.stringValue == "a" }
                XCTAssertTrue(try history.store.results().isEmpty)
            }
        }
        let requests = await server.requests
        XCTAssertFalse(requests.contains { $0.target.contains("PersonIds=") && !$0.target.contains("ParentId=allowed") })
    }

    func testCastPreservesPortraitAndCaptionContrastWithoutNavigation() async throws {
        let image = try XCTUnwrap(ImageRenderer(content: LinearGradient(colors: [.teal, .indigo],
            startPoint: .topLeading, endPoint: .bottomTrailing)
            .frame(width: 240, height: 240)
            .overlay { Image(systemName: "person.fill").font(.system(size: 120)).foregroundStyle(.white) }
        ).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            if request.target.hasPrefix("/photo") {
                return .init(headers: ["Content-Type": "image/tiff"], body: image)
            }
            return .json(#"{"Items":[]}"#)
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let address = try await server.start()
        let media = MediaServer(id: "cinema", name: "Cinema", baseURL: address, provider: .jellyfin)
        session.choosingServer = true
        try session.connect(.init(server: media, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let owner = try XCTUnwrap(session.library)
        defer { owner.deactivate() }
        owner.viewer.appearance.theme = .pureBlack
        owner.viewer.appearance.gradientEnabled = false
        let url = address.appendingPathComponent("photo")
        _ = try await owner.artwork.image(url: url, maxPixels: 320, library: owner)
        let credits = MediaPersonCredit.ordered([
            MediaPerson(id: "a", name: "Alex Rivera", role: "Morgan", kind: "Actor", imageURL: url),
            MediaPerson(id: "b", name: "Lee Davis", role: "Chris", kind: "Actor"),
            MediaPerson(id: "", name: "Sam Taylor", kind: "Director", imageURL: url)
        ])
        let window = backgroundFixturePanel(size: .init(width: 600, height: 450))
        defer { window.close() }
        let host = NSHostingView(rootView: VStack(spacing: 16) {
            MacDetailCredits(owner: owner, credits: credits)
                .environment(\.macBrowserPath, .constant(NavigationPath()))
            MacDetailCredits(owner: owner, credits: credits)
        }
        .background { MacPageBackground() }
        .environment(session).macAppearance(owner.viewer.appearance)
        .environment(\._accessibilityReduceMotion, true))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        let alex = try await renderedPoint("Alex Rivera", in: host)
        let sam = try await renderedPoint("Sam Taylor", in: host)
        let frame = try renderedShelf(host)
        let scale = window.backingScaleFactor
        for point in [alex, sam] {
            // Sample the center of the white head, not the antialiased neckline.
            let pixel = try XCTUnwrap(frame.colorAt(x: Int(point.x * scale),
                                                    y: Int((host.bounds.height - point.y - 87) * scale))?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(pixel.brightnessComponent, 0.95)
        }
        try captureControl(await compositedFixture(window), name: "Cast-contrast")
    }

    private struct CastHost: View {
        let library: MacLibrary
        let credits: [MediaPersonCredit]
        @State private var path = NavigationPath()

        var body: some View {
            NavigationStack(path: $path) {
                ScrollView { MacDetailCredits(owner: library, credits: credits).padding(.vertical, 20) }
                .navigationDestination(for: MacPersonRoute.self) { route in
                    MacPersonDetail(library: library, route: route)
                }
            }
            .environment(\.macBrowserPath, $path)
            .background { MacPageBackground() }
        }
    }

    func testEscapeDefersToEditingSheetsAndPlaybackAndStopsAtRoot() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        let window = keyboardFixtureWindow(size: .init(width: 400, height: 160))
        let field = NSSearchField(frame: .init(x: 12, y: 12, width: 260, height: 30))
        window.contentView?.addSubview(field)
        window.orderBack(nil)
        window.makeKey()
        defer { window.close() }
        var peeking = true
        var depth = 2
        let handler = MacBrowseEscape(session: session, dismissPeek: {
            guard peeking else { return false }
            peeking = false
            return true
        }, pop: {
            guard depth > 0 else { return false }
            depth -= 1
            return true
        })
        func escape(_ modifiers: NSEvent.ModifierFlags = [], repeated: Bool = false) throws -> Bool {
            handler.handle(try escapeEvent(window, modifiers: modifiers, repeated: repeated), in: window)
        }
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertFalse(try escape())
        XCTAssertTrue(window.makeFirstResponder(nil))
        let sheet = NSWindow(contentRect: .init(x: 0, y: 0, width: 200, height: 80),
                             styleMask: .titled, backing: .buffered, defer: false)
        sheet.animationBehavior = .none
        window.beginSheet(sheet, completionHandler: nil)
        try await waitForSheet(window, open: true)
        XCTAssertFalse(try escape())
        window.endSheet(sheet)
        try await waitForSheet(window, open: false)
        window.makeKey()
        XCTAssertTrue(window.makeFirstResponder(nil))
        session.musicPanel = .queue
        XCTAssertFalse(try escape())
        session.musicPanel = nil
        session.busy = true
        XCTAssertFalse(try escape())
        session.busy = false
        XCTAssertFalse(try escape(.command))
        XCTAssertFalse(try escape(repeated: true))
        XCTAssertTrue(peeking)
        XCTAssertTrue(try escape())
        XCTAssertFalse(peeking)
        XCTAssertEqual(depth, 2)
        XCTAssertTrue(try escape())
        XCTAssertEqual(depth, 1)
        XCTAssertTrue(try escape())
        XCTAssertEqual(depth, 0)
        XCTAssertFalse(try escape())
    }

    @MainActor @Observable fileprivate final class DetailNavigation {
        var path = [1]
        let stack = UUID()
    }

    private struct DetailFixture: View {
        @Bindable var navigation: DetailNavigation

        var body: some View {
            NavigationSplitView {
                Color.gray
            } detail: {
                NavigationStack(path: $navigation.path) {
                    Color.red.navigationDestination(for: Int.self) { number in
                        ScrollView {
                            (number == 1 ? Color.green : Color.white).frame(height: 1400)
                        }
                    }
                }
            }
            .background {
                MacPageTransition(stack: navigation.stack, depth: navigation.path.count,
                                  sharesHomeHero: !navigation.path.isEmpty)
            }
        }
    }

    func testDetailPushAndNativeBackAnimateTheColumnAndRestoreScrollUnlessMotionIsReduced() async throws {
        for reduced in [false, true] {
            let navigation = DetailNavigation()
            let window = keyboardFixtureWindow(size: .init(width: 800, height: 500))
            defer { window.close() }
            let host = NSHostingView(rootView: DetailFixture(navigation: navigation)
                .environment(\.layoutDirection, .leftToRight)
                .environment(\._accessibilityReduceMotion, reduced))
            host.sizingOptions = []
            window.contentView = host
            window.alphaValue = 1
            window.orderBack(nil)
            window.makeKey()
            func page() -> NSScrollView? {
                var hit = host.hitTest(host.convert(.init(x: 650, y: 200), from: nil))
                while let child = hit, !(child is NSScrollView) { hit = child.superview }
                return hit as? NSScrollView
            }
            try await waitFor("Missing first detail") {
                page()?.layer?.presentation() != nil &&
                    window.toolbar?.visibleItems?.contains(where: self.isBackButton) == true
            }
            let first = try XCTUnwrap(page())
            first.documentView?.scroll(.init(x: 0, y: 260))
            let offset = first.contentView.bounds.minY
            XCTAssertGreaterThan(offset, 200)
            let column = try XCTUnwrap(firstView(NSSplitView.self, in: host)?.arrangedSubviews.last?.layer)
            func checkTransition(_ message: String, returning: Bool, sharedHero: Bool = false) async throws {
                var blended = false
                try await waitFor("\(message), Reduce Motion: \(reduced)") {
                    if let transform = column.presentation()?.sublayerTransform {
                        XCTAssertTrue(CATransform3DIsIdentity(transform), message)
                    }
                    // An offscreen window can keep completed animations registered until its next display.
                    if let fade = column.animation(forKey: kCATransition) as? CATransition,
                       fade.beginTime == 0 || column.convertTime(CACurrentMediaTime(), from: nil) < fade.beginTime + fade.duration {
                        XCTAssertEqual(fade.type, .fade, message)
                        blended = true
                        return false
                    }
                    if sharedHero {
                        guard (page() == nil) == returning else { return false }
                    } else {
                        guard let current = page(), (current === first) == returning else { return false }
                    }
                    return column.presentation()?.sublayerTransform.m11 == 1
                }
                XCTAssertEqual(blended, !reduced, message)
            }
            navigation.path.append(2)
            try await checkTransition("Push", returning: false)
            page()?.documentView?.scroll(.init(x: 0, y: 130))
            try goBack(window)
            try await checkTransition("Back", returning: true)
            XCTAssertEqual(navigation.path, [1])
            XCTAssertEqual(first.contentView.bounds.minY, offset, accuracy: 1)
            try goBack(window)
            try await checkTransition("Return to Home hero", returning: true, sharedHero: true)
            navigation.path.append(1)
            try await checkTransition("Open Home hero", returning: false, sharedHero: true)
        }
    }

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
        let window = keyboardFixtureWindow(size: .init(width: 1100, height: 720))
        window.styleMask.insert([.fullSizeContentView, .resizable, .closable, .miniaturizable])
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.setContentSize(.init(width: 1100, height: 720))
        library.viewer.appearance.theme = .dark
        let opaque = await useOpaqueFixtureSurface(window)
        let presentation = MacSidebarPresentation()
        let host = NSHostingView(rootView: MacBrowser(library: library, sidebar: presentation).environment(session)
            .defaultAppStorage(defaults).macAppearance(session.viewer?.appearance).environment(\.appearsActive, true)
            .environment(\._accessibilityReduceMotion, false)
            .environment(\._accessibilityReduceTransparency, opaque))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        window.makeKey()
        defer { window.close() }
        let frame = try XCTUnwrap(host.superview)
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = true
        }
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
                if point == hero, !opaque, #available(macOS 26, *) {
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
        func nativeBackFrame() -> CGRect? {
            guard let back = window.toolbar?.visibleItems?.first(where: isBackButton)?.view else { return nil }
            return back.convert(back.bounds, to: nil)
        }
        try await waitFor("Back did not clear the pinned sidebar") {
            guard let back = nativeBackFrame() else { return false }
            return back.minX >= presentation.width
        }
        let pinned = try XCTUnwrap(nativeBackFrame())
        presentation.toggle(reduceMotion: true)
        try await waitFor("Back remained in the toolbar above the floating sidebar") {
            sidebar.isHiddenOrHasHiddenAncestor && nativeBackFrame() == nil
        }
        let controls = try XCTUnwrap(window.titlebarAccessoryViewControllers.first { $0.layoutAttribute == .leading })
        let start = controls.view.convert(controls.view.bounds, to: nil).maxX
        let backPoint = CGPoint(x: start + 14, y: host.bounds.height - MacSidebarHeader.height / 2)
        // Sample the actual chevron in the page layer, not the AppKit toolbar.
        func hasBack() -> Bool {
            let rect = CGRect(x: start, y: host.isFlipped ? MacSidebarHeader.height / 2 - 8 : backPoint.y - 8,
                              width: 28, height: 16)
            guard let image = capture(rect) else { return false }
            for x in 0..<image.pixelsWide {
                guard let pixel = image.colorAt(x: x, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB) else { continue }
                if pixel.redComponent > 0.7 && pixel.greenComponent > 0.7 { return true }
            }
            return false
        }
        try await waitFor("Missing Back beside the toggle") { hasBack() }
        // AppKit can bring a key window back onscreen. SwiftUI samples the real
        // pointer on toolbar layout even when AppKit ignores mouse events.
        window.ignoresMouseEvents = true
        window.setFrameOrigin(.init(x: (NSScreen.screens.map(\.frame.maxX).max() ?? 0) + 100, y: 0))
        presentation.hover(.ended)
        presentation.hover(.active(.init(x: 3, y: 200)))
        func floatingEdge() -> CGFloat? {
            var hit = host.hitTest(host.convert(.init(x: 45, y: host.bounds.height - 80), from: nil))
            while let view = hit, !(view is NSTableView) { hit = view.superview }
            guard let hit, hit !== sidebar, let layer = hit.layer?.presentation(),
                  let root = host.layer?.presentation() else { return nil }
            return layer.convert(layer.bounds, to: root).maxX
        }
        try await waitFor("Missing approach to Back") {
            guard let edge = floatingEdge(), edge > 0, edge < start else { return false }
            XCTAssertNil(nativeBackFrame())
            return true
        }
        presentation.hover(.ended)
        try await waitFor("Interrupted peek did not retract") {
            XCTAssertNil(nativeBackFrame())
            return !presentation.peekMounted && hasBack()
        }
        presentation.hover(.active(.init(x: 3, y: 200)))
        try await waitFor("Missing floating sidebar") {
            guard let edge = floatingEdge() else { return false }
            XCTAssertNil(nativeBackFrame())
            return edge >= presentation.width
        }
        XCTAssertFalse(hasBack(), "Back painted over the sidebar")
        try click(window, at: backPoint)
        presentation.hover(.ended)
        try await waitFor("Floating sidebar did not retract") {
            XCTAssertNil(nativeBackFrame())
            return !presentation.peekMounted && hasBack()
        }
        window.ignoresMouseEvents = false
        let fullWidthCard = CGPoint(x: card.x - presentation.width, y: card.y)
        for shortcut in [false, true] {
            if shortcut { try goBack(window) }
            else { try click(window, at: backPoint) }
            try await rendered("Search after collapsed Back", at: fullWidthCard, matches: orange)
            try await waitFor("The root still showed Back") { field() != nil && !hasBack() }
            try click(window, at: .init(x: fullWidthCard.x, y: host.bounds.height - fullWidthCard.y))
            try await rendered("Search detail", at: hero, matches: blue)
            try await waitFor("Missing collapsed Back") { hasBack() }
        }
        presentation.toggle(reduceMotion: true)
        try await waitFor("Sidebar and Back did not return") {
            !sidebar.isHiddenOrHasHiddenAncestor && nativeBackFrame() == pinned
        }
        let saved = try XCTUnwrap(session.searchHistory(for: library)).store.results()
        guard case .item(let selected) = saved.first else { return XCTFail("Opening a result didn't save the title") }
        XCTAssertEqual(selected.id, "sun")
        try await selectSearch(false)
        try await rendered("Home after detail", at: hero) { !blue($0) }
        try await selectSearch(true)
        try await rendered("Restored search detail", at: hero, matches: blue)
        // Sample Back only after the restored stack has finished sliding into place.
        try await rendered("Restored detail leading edge", at: .init(x: 260, y: 70), matches: blue)
        _ = try await renderedPoint("The last summer voyage", in: host)
        var frames = [try renderedShelf(host)]
        NSApp.sendEvent(try escapeEvent(window))
        while frames.count < 16, field() == nil {
            try await Task.sleep(for: .milliseconds(16))
            frames.append(try renderedShelf(host))
        }
        try await rendered("Search after Back", at: card, matches: orange)
        try await waitFor("Back did not restore search input") { field()?.stringValue == "Midnight" }
        frames.append(try renderedShelf(host))
        for (index, image) in frames.enumerated() {
            try captureControl(image, name: "Mac detail Back \(index)")
        }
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
        XCTAssertTrue(try XCTUnwrap(session.searchHistory(for: library)).store.results().isEmpty)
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

    func testSearchRecoversOnlyProviderConfirmedTitlesAndDiscardsLateRetries() async throws {
        let lateQuery = AsyncStream<Void>.makeStream()
        let lateViewer = AsyncStream<Void>.makeStream()
        defer { lateQuery.continuation.finish(); lateViewer.continuation.finish() }
        let server = try LoopbackHTTPServer { request in
            let parameters = URLComponents(string: request.target)?.queryItems ?? []
            let term = parameters.first { $0.name == "searchTerm" }?.value
            if request.target.contains("/Views") {
                return .json(#"{"Items":[{"Id":"films","Name":"Movies","CollectionType":"movies"}]}"#)
            }
            switch term {
            case "new york city":
                return .json(#"{"Items":[{"Id":"nyc","Name":"New York City","Type":"Movie"},{"Id":"other","Name":"New York City Nights","Type":"Movie"}]}"#)
            case "beetlejuice":
                return .json(#"{"Items":[{"Id":"film","Name":"Beetlejuice","Type":"Movie"},{"Id":"sequel","Name":"Beetlejuice Beetlejuice","Type":"Movie"}]}"#)
            case "night shift":
                for await _ in lateQuery.stream { break }
                return .json(#"{"Items":[{"Id":"old","Name":"Night Shift","Type":"Movie"}]}"#)
            case "halloween":
                for await _ in lateViewer.stream { break }
                return .json(#"{"Items":[{"Id":"private","Name":"Halloween","Type":"Movie"}]}"#)
            default: return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let media = MediaServer(id: "s", name: "Cinema", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: media, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        library.home.setEnabled(false, for: "\(library.account.id):hidden")
        library.recent = ["New York City", "Beetlejuice", "Night Shift", "Halloween", "Iron Man"].map {
            MediaItem(id: "hint-\($0)", title: $0, kind: .movie, sourceAccountID: library.account.id,
                      libraryID: $0 == "Iron Man" ? "hidden" : "films")
        }
        let search = MacSearchState()
        search.query = "ironman"
        let hidden = search.request(in: library)
        await search.load(hidden, in: library)
        XCTAssertTrue(search.results(for: hidden, in: library).items.isEmpty)
        search.query = "nightshift"
        let old = search.request(in: library)
        let pending = Task { await search.load(old, in: library) }
        defer { pending.cancel() }
        try await waitFor("No pending spaced title") {
            await server.requests.contains { $0.target.removingPercentEncoding?.contains("searchTerm=night shift") == true }
        }
        for (term, id) in [("newyorkcity", "nyc"), ("beatlejuice", "film")] {
            search.query = term
            let request = search.request(in: library)
            await search.load(request, in: library)
            lateQuery.continuation.finish()
            await pending.value
            let result = search.results(for: request, in: library)
            XCTAssertNil(result.failure)
            XCTAssertEqual(result.items.map(\.id), [id])
            XCTAssertEqual(result.items.first?.sourceAccountID, library.account.id)
            XCTAssertEqual(search.query, term)
        }
        search.query = "hallwoeen"
        let prior = search.request(in: library)
        let switching = Task { await search.load(prior, in: library) }
        defer { switching.cancel() }
        try await waitFor("No pending spelling correction") {
            await server.requests.contains { $0.target.contains("searchTerm=halloween") }
        }
        session.addProfile(named: "Other")
        lateViewer.continuation.finish()
        await switching.value
        XCTAssertTrue(search.results(for: prior, in: library).items.isEmpty)
        let requests = await server.requests
        XCTAssertFalse(requests.contains { $0.target.removingPercentEncoding?.contains("searchTerm=iron man") == true })
        XCTAssertFalse(requests.contains { $0.target.contains("ParentId=hidden") })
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

    private func escapeEvent(_ window: NSWindow, modifiers: NSEvent.ModifierFlags = [], repeated: Bool = false) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: repeated, keyCode: 53))
    }

    private func isBackButton(_ item: NSToolbarItem) -> Bool {
        item.label.contains("Back") || item.toolTip?.contains("Back") == true
    }

    private func goBack(_ window: NSWindow) throws {
        let back = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "[", charactersIgnoringModifiers: "[", isARepeat: false, keyCode: 33))
        if window.performKeyEquivalent(with: back) { return }
        let items = try XCTUnwrap(window.toolbar?.visibleItems)
        let item = try XCTUnwrap(items.first { isBackButton($0) },
                                 "Visible toolbar: \(items.map(\.label))")
        if let action = item.action {
            XCTAssertTrue(NSApp.sendAction(action, to: item.target, from: item))
        } else {
            let view = try XCTUnwrap(item.view)
            let rect = view.convert(view.bounds, to: nil)
            try click(window, at: .init(x: rect.midX, y: rect.midY))
        }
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
