import AppKit
import CoreModels
import FeatureAuthCore
import ProviderJellyfin
import SharedRendering
import SwiftUI
import Vision
import XCTest
@testable import AppShellMac

@MainActor
func settledHero(in host: NSView, scheme: ColorScheme, playOrigin: CGPoint) async throws -> NSBitmapImageRep {
    let deadline = ContinuousClock.now + .seconds(5)
    repeat {
        let image = try renderedShelf(host)
        let scale = CGFloat(image.pixelsWide) / host.bounds.width
        let x = Int((playOrigin.x + 18) * scale)
        let y = Int(playOrigin.y * scale)
        let ink = try (0..<Int(42 * scale)).filter { offset in
            let color = try XCTUnwrap(image.colorAt(x: x, y: y + offset)?.usingColorSpace(.sRGB))
            return scheme == .dark ? color.brightnessComponent > 0.92 : color.brightnessComponent < 0.15
        }
        if CGFloat(ink.count) >= 34 * scale {
            XCTAssertEqual(CGFloat(ink.count) / scale, 36, accuracy: 2)
            return image
        }
        try await Task.sleep(for: .milliseconds(20))
    } while ContinuousClock.now < deadline
    XCTFail("Play did not settle at \(playOrigin) in \(host.bounds.size), \(scheme)")
    throw AppError.invalidResponse
}

@MainActor
func heroActionPanel(size: CGSize) -> NSPanel {
    // A borderless window cannot become key, and overriding `appearsActive` changes the label
    // but leaves the glass inactive.
    let panel = NSPanel(contentRect: .init(origin: .zero, size: size), styleMask: [.titled, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.animationBehavior = .none
    return panel
}

@MainActor
func backgroundFixturePanel(size: CGSize) -> NSPanel {
    let panel = heroActionPanel(size: size)
    panel.becomesKeyOnlyIfNeeded = true
    panel.setFrameOrigin(.init(x: (NSScreen.screens.map(\.frame.maxX).max() ?? 0) + 100, y: 0))
    return panel
}

@MainActor
func activeHeroCapture(_ window: NSPanel) async throws -> NSBitmapImageRep {
    window.makeKeyAndOrderFront(nil)
    let deadline = ContinuousClock.now + .seconds(3)
    while !window.isKeyWindow || !NSApp.isActive {
        guard ContinuousClock.now < deadline else {
            XCTFail("Hero fixture did not become active")
            throw AppError.invalidResponse
        }
        try await Task.sleep(for: .milliseconds(20))
    }
    window.contentView?.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    let image = try await compositedFixture(window)
    XCTAssertTrue(window.isKeyWindow && NSApp.isActive)
    return image
}

@MainActor
func heroControlFrame(_ id: String, in host: NSView, screenY: CGFloat) -> CGRect? {
    heroControlFrame(in: host, screenY: screenY) { $0.accessibilityIdentifier?() == id }
}

@MainActor
private func heroControlFrame(in host: NSView, screenY: CGFloat, matching matches: (AnyObject) -> Bool) -> CGRect? {
    guard let window = host.window else { return nil }
    host.layoutSubtreeIfNeeded()
    for x in stride(from: window.frame.minX, to: window.frame.maxX, by: MacPageLayout.headerHeight / 2) {
        let element = host.accessibilityHitTest(.init(x: x, y: screenY)) as AnyObject
        if matches(element) { return element.accessibilityFrame?() }
    }
    return nil
}

@MainActor
func detailMorePoint(in host: NSView) async throws -> CGPoint {
    try await detailActionPoint("More actions", in: host) { $0.accessibilityIdentifier?() == "detail-more-actions" }
}

@MainActor
func detailActionPoint(_ name: String, in host: NSView, matching matches: (AnyObject) -> Bool) async throws -> CGPoint {
    let window = try XCTUnwrap(host.window)
    let deadline = ContinuousClock.now + .seconds(4)
    let hero = MacHero.detailHeight(width: host.bounds.width, viewport: host.bounds.height)
    let y = window.convertPoint(toScreen: .init(x: 0, y: host.bounds.height - hero + 24 + MacPageLayout.headerHeight / 2)).y
    repeat {
        if let frame = heroControlFrame(in: host, screenY: y, matching: matches) {
            return window.convertPoint(fromScreen: .init(x: frame.midX, y: frame.midY))
        }
        try await Task.sleep(for: .milliseconds(20))
    } while ContinuousClock.now < deadline
    XCTFail("Missing \(name) in the detail hero")
    throw AppError.invalidResponse
}

final class MacHeroBadgeTests: XCTestCase {
    @MainActor
    func testHeroMenuAndWatchActionsUseMatchingNativeCircles() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Liquid Glass requires macOS 26") }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: suite, name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")),
                                 provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let movie = MediaItem(id: "bay", title: "Across the Bay", kind: .movie, sourceAccountID: library.account.id)
        let trailer = MediaItem(id: "trailer", title: "Trailer", kind: .video, sourceAccountID: library.account.id)
        let actions = MacDetailActions(library: library, item: movie, downloadVersion: nil, trailer: trailer, versions: [],
                                       checkedVersions: true, versionID: .constant(nil), quality: .constant(.original),
                                       loadingVersions: .constant(false)) { _, _ in }
        let window = heroActionPanel(size: .init(width: 540, height: 150))
        window.appearance = NSAppearance(named: .darkAqua)
        defer { window.close() }
        for glass in [true, false] {
            let host = NSHostingView(rootView: HStack(spacing: MacHeroButton.spacing) {
                MacHeroPlay(item: movie, detail: true, version: nil, quality: .original)
                actions
            }
            .environment(session).environment(\.macHeroControlSize, .extraLarge)
            .environment(\.macTransparencyPreference, glass ? .on : .off)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.themePalette, .dark).environment(\.colorScheme, .dark)
            .frame(width: 540, height: 150)
            .background(Color(white: 0.1)))
            window.contentView = host
            let image = try await activeHeroCapture(window)
            try captureControl(image, name: glass ? "Hero-glass" : "Hero-opaque")
            let scale = CGFloat(image.pixelsWide) / host.bounds.width
            let y = image.pixelsHigh - Int(host.bounds.midY * scale)
            let background = try XCTUnwrap(image.colorAt(x: image.pixelsWide / 8, y: y)?.usingColorSpace(.sRGB))
            let surfaces = IndexSet(try (0..<image.pixelsWide).filter { x in
                let color = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                return color.brightnessComponent > background.brightnessComponent + 0.04
            })
            let circles = Array(surfaces.rangeView.filter { CGFloat($0.count) > 20 * scale }.suffix(4))
            XCTAssertEqual(circles.count, 4)
            for (left, right) in zip(circles, circles.dropFirst()) {
                let gap = CGFloat(right.lowerBound - left.upperBound) / scale
                XCTAssertEqual(gap, MacHeroButton.spacing, accuracy: 1)
            }
            let more = try XCTUnwrap(circles.last)
            XCTAssertEqual(CGFloat(more.count), CGFloat(try XCTUnwrap(circles.first).count), accuracy: 3 * scale)
            let center = CGFloat(more.lowerBound + more.upperBound) / (2 * scale)
            try await choose("1080p · 8 Mbps", in: "Quality") {
                try click(window, at: .init(x: center + 10, y: host.bounds.midY))
            }
        }
    }

    @MainActor
    func testHeroMoreOpensTheCompleteSynopsisOnlyWhenClipped() async throws {
        let summary = "A lighthouse keeper follows a forgotten route across the bay. The last ferry has sailed."
        let window = offscreenWindow(size: .init(width: 620, height: 400))
        defer { window.close() }
        func preview(width: CGFloat) -> some View {
            MacHeroOverview(title: "Across the Bay", summary: summary, font: .body, lines: 2)
                .frame(width: width).environment(\.locale, Locale(identifier: "en_US"))
        }
        let host = NSHostingView(rootView: preview(width: 180))
        window.contentView = host
        window.orderBack(nil)
        try click(window, at: await renderedPoint("More", in: host, wordOnly: true))
        try await waitForSheet(window, open: true)
        _ = try await renderedPoint("last ferry", in: XCTUnwrap(window.attachedSheet?.contentView))
        window.attachedSheet?.cancelOperation(nil)
        try await waitForSheet(window, open: false)
        host.rootView = preview(width: 500)
        _ = try await renderedPoint("last ferry", in: host)
    }

    private struct VersionRow: View {
        let library: MacLibrary
        let movie: MediaItem
        let changed: (String?) -> Void
        @State var selected: String? = "one"

        var body: some View {
            let versions = [MediaVersion(id: "one"), MediaVersion(id: "two")]
            let version = versions.first { $0.id == selected }
            let actions = MacDetailActions(library: library, item: movie, downloadVersion: version, trailer: nil,
                                           versions: versions, checkedVersions: true, versionID: $selected,
                                           quality: .constant(.original), loadingVersions: .constant(false)) { _, _ in }
            HStack(spacing: MacHeroButton.spacing) {
                MacHeroPlay(item: movie, detail: true, version: version, quality: .original, versionPicker: actions.versionPicker)
                actions
            }.onChange(of: selected) { _, value in changed(value) }
        }
    }

    @MainActor
    func testVersionArrowPreservesPlayAndResumeGlassAndLabelWidth() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: suite, name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")),
                                 provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let movie = MediaItem(id: "bay", title: "Across the Bay", kind: .movie, runtime: 6240, sourceAccountID: library.account.id)
        var resumed = movie
        resumed.resumePosition = 420
        let window = heroActionPanel(size: .init(width: 480, height: 136))
        defer { window.close() }
        for scheme in [ColorScheme.dark, .light] {
            let palette = ThemePalette.palette(for: .system, systemColorScheme: scheme)
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            var sizes: [CGSize] = Array(repeating: .zero, count: 4)
            window.contentView = NSHostingView(rootView: VStack(spacing: 0) {
                ForEach(0..<2) { row in
                    let item = row == 0 ? movie : resumed
                    let picker = MacHeroVersionPicker(library: library, item: item,
                        versions: [MediaVersion(id: "one"), MediaVersion(id: "two")], versionID: .constant(nil))
                    HStack(spacing: 0) {
                        ForEach(0..<2) { column in
                            MacHeroPlay(item: item, detail: true, version: nil, quality: .original,
                                        versionPicker: column == 0 ? nil : picker)
                                .fixedSize()
                                .onGeometryChange(for: CGSize.self) { $0.size } action: { sizes[row * 2 + column] = $0 }
                                .frame(width: 240, height: 68)
                        }
                    }
                }
            }
            .background(palette.backgroundBase)
            .environment(session).environment(\.macHeroControlSize, .extraLarge)
            .environment(\.macTransparencyPreference, .on)
            .environment(\.themePalette, palette).environment(\.colorScheme, scheme)
            .environment(\.locale, Locale(identifier: "en_US")))
            let image = try await activeHeroCapture(window)
            try captureControl(image, name: "Version-glass-\(scheme)")
            let scale = window.backingScaleFactor
            for row in 0..<2 {
                let plain = sizes[row * 2], split = sizes[row * 2 + 1]
                XCTAssertEqual(split.height, plain.height, accuracy: 1)
                XCTAssertEqual(split.width - plain.width, 36, accuracy: 1)
                func brightness(_ center: CGFloat, _ width: CGFloat, _ dx: CGFloat, _ dy: CGFloat) throws -> CGFloat {
                    let x = Int((center - width / 2 + dx) * scale)
                    let y = image.pixelsHigh - Int((CGFloat(102 - row * 68) - dy) * scale)
                    return try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).brightnessComponent
                }
                var differences: [CGFloat] = []
                for dx in stride(from: CGFloat(12), to: plain.width - 12, by: 1) {
                    for dy in -8...8 {
                        let original = try brightness(120, plain.width, dx, CGFloat(dy))
                        let extended = try brightness(360, split.width, dx, CGFloat(dy))
                        differences.append(abs(original - extended))
                    }
                }
                XCTAssertLessThan(differences.reduce(0, +) / CGFloat(differences.count), 0.03)
            }
        }
    }

    @MainActor
    func testVersionSelectionStaysOnPlayWhenTheRowNarrows() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: suite, name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")),
                                 provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let movie = MediaItem(id: "bay", title: "Across the Bay", kind: .movie, sourceAccountID: library.account.id)
        let second = expectation(description: "Selected second version")
        let first = expectation(description: "Restored first version")
        let panel = backgroundFixturePanel(size: .init(width: 480, height: 100))
        defer { panel.close() }
        let host = NSHostingView(rootView: VersionRow(library: library, movie: movie) { id in
            if id == "two" { second.fulfill() }
            if id == "one" { first.fulfill() }
        }
            .environment(session).environment(\.macHeroControlSize, .extraLarge)
            .environment(\.macTransparencyPreference, .off).environment(\.appearsActive, true)
            .environment(\.accessibilityEnabled, true).environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.themePalette, .dark).environment(\.colorScheme, .dark)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).background(Color(white: 0.1)))
        host.sizingOptions = []
        panel.contentView = host
        panel.makeKeyAndOrderFront(nil)
        func indicator() throws -> CGPoint {
            let point = panel.convertPoint(toScreen: .init(x: 32, y: host.bounds.midY))
            let primary = host.accessibilityHitTest(point) as AnyObject
            let frame = try XCTUnwrap(primary.accessibilityFrame?())
            let arrow = CGPoint(x: frame.maxX + 12, y: frame.midY)
            let menu = host.accessibilityHitTest(arrow) as AnyObject
            XCTAssertEqual(menu.accessibilityRole?(), .menuButton)
            XCTAssertEqual(try XCTUnwrap(menu.accessibilityFrame?()).minX, frame.maxX, accuracy: 1)
            return panel.convertPoint(fromScreen: arrow)
        }
        try captureControl(renderedShelf(host), name: "Versions-wide")
        try await selectMenuItem("Version 2", replacing: "Version 1", in: panel, at: indicator())
        await fulfillment(of: [second], timeout: 3)
        panel.setContentSize(.init(width: 230, height: 100))
        try captureControl(renderedShelf(host), name: "Versions-compact")
        try await selectMenuItem("Version 1", replacing: "Version 2", in: panel, at: indicator())
        await fulfillment(of: [first], timeout: 3)
        XCTAssertFalse(session.busy)
        try click(panel, at: .init(x: 32, y: host.bounds.midY))
        XCTAssertTrue(session.busy)
        session.cancelPreparation()
    }

    @MainActor
    func testEmbyDetailUsesBackdropsInsteadOfTheLandscapeCard() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let viewer = try XCTUnwrap(session.viewer)
        let server = MediaServer(id: suite, name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")), provider: .emby)
        let http = StubHTTPClient()
        let provider = JellyfinProvider(session: .init(server: server, userID: "u1", userName: "Viewer",
                                                       deviceID: "test", accessToken: "fixture"), http: http)
        for (id, tags) in [("one", #"["a"]"#), ("two", #"["a","b"]"#)] {
            http.stubPresentation(id, kind: .emby, json: """
            {"Id":"\(id)","Name":"Bay","Type":"Movie","BackdropImageTags":\(tags),"ImageTags":{"Thumb":"card"}}
            """)
            let item = try await provider.item(id: id)
            for preference in ArtworkPreference.allCases {
                viewer.cards.artwork.applyPreset(preference)
                let artwork = MacEpisodeArtwork(hero: item, session: session, detail: true)
                guard case .remote(let url)? = artwork.candidates.first else { return XCTFail("Missing backdrop") }
                let alternate = id == "two" && preference != .library
                XCTAssertEqual(url.lastPathComponent, alternate ? "1" : "Backdrop")
                XCTAssertTrue(url.absoluteString.contains("maxWidth=3840"))
            }
        }
    }

    @MainActor
    func testDetailHeroKeepsTopOfLandscapeArtworkAndCompactFormatsAcrossWindowSizes() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: suite, name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")), provider: .plex)
        try session.connect(UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let sky = LinearGradient(colors: [.indigo, .purple, .orange], startPoint: .top, endPoint: .bottom)
            .overlay(alignment: .top) { Color.cyan.frame(height: 36) }
            .frame(width: 1600, height: 900)
        try XCTUnwrap(ImageRenderer(content: sky).nsImage?.tiffRepresentation).write(to: url)
        _ = try await library.artwork.image(url: url, maxPixels: 2560, library: library)
        let logo = url.deletingPathExtension().appendingPathExtension("logo.tiff")
        defer { try? FileManager.default.removeItem(at: logo) }
        let wordmark = Text(verbatim: "ACROSS THE BAY").font(.system(size: 62, weight: .bold, design: .serif))
            .tracking(5).foregroundStyle(.black).padding(32).background(.white)
        try XCTUnwrap(ImageRenderer(content: wordmark).nsImage?.tiffRepresentation).write(to: logo)
        var movie = MediaItem(id: "bay", title: "Across the Bay", kind: .movie,
                              overview: "A lighthouse keeper follows a forgotten route across the bay. A storm closes the harbor just as a light appears on the far shore. With the last ferry gone, the keeper sets out alone to find who is sending the signal.",
                              productionYear: 2025, officialRating: "PG-13", genres: ["Adventure", "Drama"],
                              runtime: 5_400, backdropURL: url)
        let thumb = ArtworkReference.remote(try XCTUnwrap(URL(string: "https://example.invalid/Images/Thumb")))
        movie.artworkSelections = [.init(placement: .logo, references: [.remote(logo)]),
                                   .init(placement: .landscapeCard, references: [thumb]),
                                   .init(placement: .detailBackdrop, references: [thumb, .remote(url)])]
        XCTAssertEqual(MacEpisodeArtwork(hero: movie, session: session, detail: true).candidates.first, .remote(url))
        movie.mediaInfo = .init(video: .init(width: 3840, videoRangeType: "DOVIWithHDR10"),
                                audio: .init(codec: "eac3", profile: "Dolby Digital+ Atmos", channels: 6))
        movie.familyGuidance = .init(recommendedAge: 12, qualityRating: 4)
        movie.people = [.init(id: "1", name: "Avery Blake", kind: "Actor"),
                        .init(id: "2", name: "Sam Chen", kind: "Actor"),
                        .init(id: "3", name: "Riley Park", kind: "Actor"),
                        .init(id: "4", name: "Taylor Reed", kind: "Director")]
        movie.ratings = [.init(source: .imdb, value: 8.2, scale: .outOfTen),
                         .init(source: .rottenTomatoesAudience, value: 84, scale: .percent),
                         .init(source: .rottenTomatoes, value: 91, scale: .percent),
                         .init(source: .tmdb, value: 7.7, scale: .outOfTen)]
        let formats = MacHeroCopy.formats(for: movie, version: nil)
        for resume in [false, true] {
            movie.resumePosition = resume ? 900 : nil
            let sizes = [false, true].map { detail in
                let button = MacHeroPlay(item: movie, detail: detail, version: nil, quality: .original)
                    .environment(session).environment(\.macHeroControlSize, .extraLarge)
                    .environment(\.locale, Locale(identifier: "en_US"))
                    .environment(\._accessibilityReduceTransparency, true)
                return NSHostingView(rootView: button.fixedSize()).fittingSize
            }
            XCTAssertEqual(sizes[0], sizes[1])
            XCTAssertEqual(sizes[0].width, resume ? 156 : 92, accuracy: 12)
            XCTAssertEqual(sizes[0].height, 36, accuracy: 2)
            if !resume {
                let season = MediaItem(id: "first", title: "Season 1", kind: .season)
                for style in [SeasonPickerStyle.tabs, .adaptive] {
                    let picker = SeriesSeasonPicker(
                        seasons: [season, MediaItem(id: "next", title: "Season 2", kind: .season)],
                        selection: season.id, style: style, horizontalInset: 0,
                        tabStyle: MacSeasonTabStyle.init(isSelected:), onSelect: { _ in }
                    )
                    let row = NSHostingView(rootView: picker.frame(width: 540).fixedSize(horizontal: false, vertical: true))
                    let buttonHeight = row.fittingSize.height - 2 * PlozzContentTabsLayout.verticalInset
                    XCTAssertEqual(buttonHeight, sizes[0].height, accuracy: 1, "\(style)")
                }
            }
        }
        movie.resumePosition = nil
        let chips = MacHeroBadges(ratings: [], familyGuidanceAge: nil, formats: formats)
        let bounds = NSHostingView(rootView: chips.fixedSize()).fittingSize
        XCTAssertEqual(bounds.height, 16, accuracy: 1)
        XCTAssertLessThan(bounds.width, 220)
        let dense = MacHeroMetadata(item: movie, detail: true, spoilers: .default, ratings: movie.ratings,
                                    logoSize: .default, textSize: .default, familyGuidanceAge: 12)
        let wide = NSHostingView(rootView: dense.environment(session).frame(width: 760).fixedSize(horizontal: false, vertical: true))
        let narrow = NSHostingView(rootView: dense.environment(session).frame(width: 480).fixedSize(horizontal: false, vertical: true))
        XCTAssertGreaterThan(narrow.fittingSize.height, wide.fittingSize.height + 12)
        let enlarged = MacHeroBadges(ratings: movie.ratings, familyGuidanceAge: nil, formats: formats,
                                     textSize: .init(rawValue: 5), facts: "2025  ·  1h 30m")
        let wrapped = NSHostingView(rootView: enlarged.frame(width: 360).fixedSize(horizontal: false, vertical: true))
        XCTAssertGreaterThan(wrapped.fittingSize.height, 2 * bounds.height, "Wrap enlarged metadata instead of clipping")
        let actions = MacDetailActions(library: library, item: movie, downloadVersion: nil, trailer: nil, versions: [],
                                       checkedVersions: true, versionID: .constant(nil), quality: .constant(.original),
                                       loadingVersions: .constant(false)) { _, _ in }
        let sizes = [CGSize(width: 540, height: 480), .init(width: 760, height: 480), .init(width: 1240, height: 800),
                     .init(width: 1440, height: 600), .init(width: 2300, height: 900)]
        func check(_ size: CGSize, scheme: ColorScheme) async throws {
            library.viewer.detailPage.settings.textSize = size.width == 540 ? .init(rawValue: 5) : .default
            let window = offscreenWindow(size: size)
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            defer { window.close() }
            var height: CGFloat = 0
            let host = NSHostingView(rootView: ScrollView {
                MacHero(item: movie, detail: true, detailWidth: size.width, detailActions: actions)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                Color.clear.frame(height: 240)
            }
            .background { MacPageBackground() }
            .macAppearance(library.viewer.appearance)
            .environment(session).environment(\.appearsActive, true)
            .environment(\._accessibilityReduceTransparency, true))
            host.sizingOptions = []
            window.contentView = host
            window.orderBack(nil)
            let deadline = ContinuousClock.now + .seconds(3)
            while height == 0, ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                await Task.yield()
            }
            XCTAssertGreaterThanOrEqual(height, size.height * 0.78)
            XCTAssertLessThan(height, size.height)
            _ = try await renderedPoint("ACROSS THE BAY", in: host)
            let bitmap = try await settledHero(in: host, scheme: scheme, playOrigin: .init(x: MacDetail.pageInset, y: height - 24 - 36))
            let scale = bitmap.pixelsWide / Int(size.width)
            for x in [8, Int(size.width / 2), Int(size.width) - 8] {
                let pixel = try XCTUnwrap(bitmap.colorAt(x: x * scale, y: 5 * scale)?.usingColorSpace(.sRGB))
                XCTAssertGreaterThan(pixel.greenComponent - pixel.redComponent, 0.2, "Lost the top at \(x), \(size)")
            }
            try captureControl(bitmap, name: "Detail-hero-\(scheme == .dark ? "dark" : "light")-\(Int(size.width))")
            if size.width == 1240 {
                let starring = try await renderedPoint("Starring", in: host)
                let director = try await renderedPoint("Director", in: host)
                XCTAssertGreaterThan(starring.x, size.width * 0.70)
                XCTAssertGreaterThan(starring.y, director.y)
            }
        }
        for scheme in [ColorScheme.light, .dark] {
            library.viewer.appearance.theme = scheme == .dark ? .dark : .light
            for size in sizes { try await check(size, scheme: scheme) }
        }
    }

    @MainActor
    func testDetailReflectionStaysInThePageWithTheScrolledArtworkUnlessTransparencyIsReduced() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Sidebar reflections require macOS 26") }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        let bands = VStack(spacing: 0) {
            Color.green.frame(height: 100)
            Color.blue
        }.frame(width: 800, height: 450)
        let artwork = try XCTUnwrap(MacHeroPicture(ImageRenderer(content: bands).cgImage, .remote(URL(filePath: "/coast"))))
        let movie = MediaItem(id: "coast", title: "Coast", kind: .movie)
        for transparent in [true, false] {
            let window = offscreenWindow(size: .init(width: 960, height: 560))
            defer { window.close() }
            let host = NSHostingView(rootView: ScrollView {
                MacHero(item: movie, detail: true, detailWidth: 800, preparedBackdrop: artwork)
                    .padding(.leading, 160)
                Color.clear.frame(height: 400)
            }.background(.black).environment(session)
                .environment(\.macTransparencyPreference, transparent ? .on : .off))
            host.sizingOptions = []
            window.contentView = host
            window.orderBack(nil)
            func checkBand(green: Bool) throws {
                let bitmap = try renderedShelf(host)
                let scale = bitmap.pixelsWide / 960
                for x in [80, 240] {
                    let color = try XCTUnwrap(bitmap.colorAt(x: x * scale, y: 40 * scale)?.usingColorSpace(.sRGB))
                    let tint = color.greenComponent - color.blueComponent
                    if x < 160 && !transparent { XCTAssertEqual(tint, 0, accuracy: 0.02) }
                    else { XCTAssertGreaterThan(green ? tint : -tint, 0.15) }
                }
            }
            try checkBand(green: true)
            var hit = host.hitTest(host.convert(.init(x: 480, y: 350), from: nil))
            while let view = hit, !(view is NSScrollView) { hit = view.superview }
            let scroll = try XCTUnwrap(hit as? NSScrollView)
            scroll.documentView?.scroll(.init(x: 0, y: 145))
            await Task.yield()
            try checkBand(green: false)
        }
    }

    @MainActor
    func testCommonSenseBadgeUsesTheOriginalMarkAndContrastingCheck() throws {
        for palette in [ThemePalette.light, .dark, .pureBlack] {
            let renderer = ImageRenderer(content: MacHeroBadges(ratings: [], familyGuidanceAge: 12, formats: [])
                .fixedSize().environment(\.themePalette, palette)
                .environment(\.colorScheme, palette.isLight ? .dark : .light).tint(.pink))
            renderer.scale = 4
            let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            var green = 0
            var check = 0
            for y in 0..<image.pixelsHigh {
                for x in 0..<min(80, image.pixelsWide) {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.95 else { continue }
                    if color.greenComponent > max(color.redComponent, color.blueComponent) + 0.12 { green += 1 }
                    else if palette.isLight ? color.brightnessComponent < 0.32 : color.brightnessComponent > 0.86 { check += 1 }
                }
            }
            XCTAssertGreaterThan(green, 80)
            XCTAssertGreaterThan(check, 80)
        }
    }

    @MainActor
    func testCommonSenseOpensOnDemandRetriesAndReadsEachPage() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "reader", defaults: defaults)
        let http = StubHTTPClient()
        http.stubSequence(pathSuffix: "/commonsensemedia", jsons: ["not-json", """
        {"MediaContainer":{"CommonSenseMedia":[{
          "AgeRating":[{"type":"official","age":13},{"type":"adult","rating":4,"age":12.5},{"type":"child","rating":3}],
          "ParentalAdvisoryTopic":[
            {"id":"language","label":"Language","rating":2,"tag":"A few harsh words."},
            {"id":"drinking","label":"Drinking, Drugs & Smoking","rating":2,"tag":"A toast at dinner."},
            {"id":"diversity","label":"Diverse Representations","rating":3,"tag":"A diverse crew."}
          ],
          "parentsNeedToKnow":"The crew sails into a storm.","anyGood":"A thoughtful story of friendship.",
          "TalkingPoint":[{"tag":"What would you have done?"},{"tag":"Who helped the crew?"}]
        }]}}
        """])
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        let login = UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(login).account
        let root = try MacLibrary(account: account, store: store, http: http, profileID: viewer.profileID, viewer: viewer)
        defer { root.deactivate() }
        let item = MediaItem(id: "local", title: "Across the Bay", kind: .movie,
            familyGuidance: .init(recommendedAge: 12, qualityRating: 4, overview: "A daring voyage."),
            providerIDs: ["PlexGuid": "plex://movie/0123456789abcdef01234567"], sourceAccountID: account.id)
        let hidden = SpoilerSettings(hideRatingsUntilWatched: true)
        XCTAssertNil(MacDetailInformation(item: item, version: nil, spoilers: hidden).guidance)
        viewer.spoilers.settings = hidden
        do {
            _ = try await root.loadFamilyGuidance(for: item)
            XCTFail("Protected ratings triggered a lookup")
        } catch { XCTAssertEqual(error as? AppError, .accessRestricted) }
        viewer.spoilers.settings = .default
        let host = NSHostingView(rootView: MacDetailInformation(item: item, version: nil, spoilers: .default)
            .environment(\.detailInformationRatings, [
                .init(source: .rottenTomatoes, value: 91, scale: .percent),
                .init(source: .imdb, value: 8.2, scale: .outOfTen),
                .init(source: .tmdb, value: 8, scale: .outOfTen)
            ])
            .frame(width: 760, height: 480, alignment: .topLeading)
            .background { MacPageBackground() }
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.familyGuidanceProvider, root).macAppearance(viewer.appearance))
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func wait(_ message: String, until ready: () throws -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(40)
            while try !ready() {
                guard ContinuousClock.now < deadline else { XCTFail(message); throw AppError.invalidResponse }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        func capture(_ view: NSView, _ name: String) throws {
            let bitmap = try renderedShelf(view)
            let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                           uniformTypeIdentifier: "public.png")
            attachment.name = "Guidance-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        func table(_ view: NSView) -> NSTableView? {
            if let list = view as? NSTableView { return list }
            return view.subviews.lazy.compactMap(table).first
        }
        func renderedText(_ view: NSView) throws -> String {
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["en-US"]
            let image = try XCTUnwrap(renderedShelf(view).cgImage)
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        }
        let critic = try await renderedPoint("Rotten Tomatoes", in: host, capture: "Guidance-Ratings", wordOnly: true)
        let guidance = try await renderedPoint("Common Sense", in: host, wordOnly: true)
        XCTAssertEqual(critic.y, guidance.y, accuracy: 3)
        XCTAssertGreaterThan(guidance.x, critic.x)
        XCTAssertTrue(http.sentPaths.isEmpty)
        try click(window, at: guidance)
        try await wait("Ratings did not open guidance") { window.attachedSheet?.contentView != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        let content = try XCTUnwrap(sheet.contentView)
        try await wait("Missing guidance retry") { try renderedText(content).contains("Retry") }
        try capture(content, "Retry")
        try click(sheet, at: try await renderedPoint("Retry", in: content, wordOnly: true))
        try await wait("Retry did not load guidance") { table(content)?.numberOfRows == 6 }
        XCTAssertEqual(http.sentPaths, Array(repeating: "/library/metadata/0123456789abcdef01234567/commonsensemedia", count: 2))
        let list = try XCTUnwrap(table(content))
        let pages = [("Overview", "sails into a storm"), ("Language", "harsh words"),
                     ("Drinking", "toast at dinner"), ("Diversity", "diverse crew"),
                     ("Reviews", "story of friendship"), ("Discussion", "helped the crew")]
        try await wait("Missing initial overview") {
            guard list.selectedRow == 0 else { return false }
            return try renderedText(content).localizedCaseInsensitiveContains(pages[0].1)
        }
        for index in 2...3 {
            XCTAssertEqual(list.rect(ofRow: index).height, list.rect(ofRow: 1).height, accuracy: 1)
        }
        for index in pages.indices.dropFirst() + [0] {
            let (name, text) = pages[index]
            content.layoutSubtreeIfNeeded()
            let row = try XCTUnwrap(list.rowView(atRow: index, makeIfNecessary: false))
            let point = CGPoint(x: row.bounds.midX, y: row.bounds.midY)
            XCTAssertEqual(list.row(at: row.convert(point, to: list)), index)
            try click(sheet, at: row.convert(point, to: nil))
            try await wait("Failed to display \(name)") {
                guard list.selectedRow == index else { return false }
                return try renderedText(content).localizedCaseInsensitiveContains(text)
            }
            if index == 0 {
                let overview = try renderedText(content)
                XCTAssertTrue(overview.contains("13+"))
                XCTAssertTrue(overview.contains("A daring voyage"))
            }
            try capture(content, name)
        }
        root.deactivate()
        try await wait("A retired viewer retained the guidance sheet") { window.attachedSheet == nil }
    }

    @MainActor
    func testChangingViewerDismissesAndCancelsPendingGuidance() async throws {
        @MainActor final class Pending: FamilyGuidanceLoading {
            let library: MacLibrary
            let started = XCTestExpectation(description: "Guidance requested")
            let cancelled = XCTestExpectation(description: "Guidance cancelled")
            var contextID: String { library.contextID }
            init(_ library: MacLibrary) { self.library = library }
            func loadFamilyGuidance(for item: MediaItem) async throws -> FamilyGuidanceAvailability {
                started.fulfill()
                do {
                    try await Task.sleep(for: .seconds(30))
                    XCTFail("The previous viewer's request was not cancelled")
                    return .unavailable
                } catch is CancellationError {
                    cancelled.fulfill()
                    throw CancellationError()
                }
            }
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        try session.connect(UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        defer { session.library?.deactivate() }
        let pending = Pending(try XCTUnwrap(session.library))
        let item = MediaItem(id: "series", title: "Harbour", kind: .series,
                             familyGuidance: .init(recommendedAge: 10, qualityRating: nil))
        let host = NSHostingView(rootView: MacDetailInformation(item: item, version: nil, spoilers: .default)
            .frame(width: 760, height: 480, alignment: .topLeading)
            .environment(\.familyGuidanceProvider, pending).macAppearance(session.appearance))
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try click(window, at: .init(x: 120, y: 480 - 76))
        await fulfillment(of: [pending.started], timeout: 5)
        let old = session.profileID
        session.addProfile(named: "Another viewer")
        XCTAssertNotEqual(session.profileID, old)
        await fulfillment(of: [pending.cancelled], timeout: 5)
        let deadline = ContinuousClock.now + .seconds(4)
        while window.attachedSheet != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(window.attachedSheet)
    }

    @MainActor
    func testHidingClassificationMatchesAnUnratedTitleWithoutLosingScoresOrAge() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let viewer = try XCTUnwrap(session.viewer)
        var movie = MediaItem(id: "bay", title: "Across the Bay", kind: .movie, productionYear: 2025,
                              officialRating: "PG-13", genres: ["Adventure"], runtime: 5_400)
        movie.ratings = [.init(source: .imdb, value: 8.1, scale: .outOfTen)]
        movie.familyGuidance = .init(recommendedAge: 12, qualityRating: 4)
        var unrated = movie
        unrated.officialRating = nil
        func render(_ item: MediaItem, name: String? = nil) throws -> [NSBitmapImageRep] {
            let metadata = MacHeroMetadata(item: item, detail: true, spoilers: .default, ratings: item.ratings,
                                           logoSize: .default, textSize: .default, familyGuidanceAge: item.familyGuidance?.recommendedAge)
            let card = MacCardFace(item: item, style: .featured, titleLogo: .off).frame(width: 280)
            let information = MacDetailInformation(item: item, version: nil, spoilers: .default)
            func image(_ content: some View) throws -> NSBitmapImageRep {
                let renderer = ImageRenderer(content: content
                    .frame(width: 560, alignment: .leading).fixedSize(horizontal: true, vertical: true)
                    .padding(16).foregroundStyle(Color.white).background(ThemePalette.dark.backgroundBase)
                    .environment(session).macMediaPreferences(viewer)
                    .environment(\.themePalette, .dark).environment(\.colorScheme, .dark)
                    .environment(\.locale, Locale(identifier: "en_US")))
                renderer.scale = 2
                return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            }
            if let name {
                let preview = try image(VStack(alignment: .leading, spacing: 20) {
                    metadata.padding(.horizontal, 28)
                    information
                })
                let shot = XCTAttachment(data: try XCTUnwrap(preview.representation(using: .png, properties: [:])),
                                         uniformTypeIdentifier: "public.png")
                shot.name = "Classification-\(name)"
                shot.lifetime = .keepAlways
                add(shot)
            }
            return try [image(metadata), image(card), image(information)]
        }
        let shown = try render(movie, name: "Shown")
        let reference = try render(unrated)
        viewer.contentRatings.showsRatings = false
        let hidden = try render(movie, name: "Hidden")
        for (index, surface) in ["hero", "featured card", "information"].enumerated() {
            let expected = try ink(reference[index])
            XCTAssertGreaterThan(try ink(shown[index]).symmetricDifference(expected).count, 100,
                                 "Missing initial classification on \(surface)")
            XCTAssertLessThan(try ink(hidden[index]).symmetricDifference(expected).count, 20,
                              "Hiding classifications also changed other \(surface) metadata")
        }
        XCTAssertEqual(movie.officialRating, "PG-13")
    }

    private func ink(_ image: NSBitmapImageRep) throws -> Set<Int> {
        let width = image.pixelsWide
        let height = image.pixelsHigh
        var samples = [UInt8](repeating: 0, count: width * height)
        let cgImage = try XCTUnwrap(image.cgImage)
        try samples.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            context.draw(cgImage, in: .init(x: 0, y: 0, width: width, height: height))
        }
        return Set(samples.indices.filter { samples[$0] > 150 })
    }

    @MainActor
    func testDetailInformationRendersConnectedRatingsWithoutRequiringServerScores() throws {
        let item = MediaItem(id: "film", title: "The Coast", kind: .movie, productionYear: 2025)
        let scores: [ExternalRating] = [
            .init(source: .letterboxd, value: 4, scale: .outOfFive),
            .init(source: .provider, value: 85, scale: .outOfHundred,
                  providerDisplay: .init(sourceID: "mdblist", name: "MDBList", value: "85/100")),
            .init(source: .provider, value: 100, scale: .outOfHundred,
                  providerDisplay: .init(sourceID: "rogerebert", name: "RogerEbert.com", value: "100/100")),
            .init(source: .provider, value: 80, scale: .outOfHundred,
                  providerDisplay: .init(sourceID: "trakt", name: "Trakt", value: "80/100")),
            .init(source: .provider, value: 81, scale: .outOfHundred,
                  providerDisplay: .init(sourceID: "metacriticuser", name: "Metacritic User", value: "81/100")),
            .init(source: .provider, value: 76, scale: .outOfHundred,
                  providerDisplay: .init(sourceID: "tvmaze", name: "TVmaze", value: "76/100")),
            .init(source: .imdb, value: 8.2, scale: .outOfTen)
        ]
        func render(_ ratings: [ExternalRating], spoilers: SpoilerSettings = .default) throws -> NSBitmapImageRep {
            let view = MacDetailInformation(item: item, version: nil, spoilers: spoilers)
                .environment(\.detailInformationRatings, ratings)
                .frame(width: 560).fixedSize(horizontal: true, vertical: true)
                .foregroundStyle(ThemePalette.dark.primaryText).background(ThemePalette.dark.backgroundBase)
                .environment(\.themePalette, .dark).environment(\.colorScheme, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        }
        let shown = try render(scores)
        let empty = try render([])
        XCTAssertGreaterThan(shown.pixelsHigh, empty.pixelsHigh)
        XCTAssertEqual(try render(scores, spoilers: .init(hideRatingsUntilWatched: true)).pixelsHigh, empty.pixelsHigh)
        var userScore = try XCTUnwrap(scores.first { $0.icon == .metacriticUser })
        let captioned = try render([userScore])
        userScore.providerDisplay?.sourceID = "metacritic"
        let plain = try render([userScore])
        XCTAssertEqual(plain.size, captioned.size)
        XCTAssertLessThan(try ink(plain).symmetricDifference(ink(captioned)).count, 20,
                          "The caption already identifies the user score; the tile should show the plain logo.")
        let shot = XCTAttachment(data: try XCTUnwrap(shown.representation(using: .png, properties: [:])),
                                 uniformTypeIdentifier: "public.png")
        shot.name = "Connected ratings"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testFullInformationPreservesAllScoresAndConcealsUnwatchedTitles() throws {
        var movie = MediaItem(id: "coast", title: "The Coast", kind: .movie, productionYear: 2025)
        movie.overview = "A lighthouse keeper follows a forgotten route across the bay."
        movie.people = [.init(id: "alex", name: "Alex Rivera", kind: "Director")]
        movie.studios = ["Shoreline Films", "Shoreline Films"]
        movie.genres = ["Adventure", "Drama"]
        movie.runtime = 5_400
        movie.originalLanguage = "en"
        movie.officialRating = "PG"
        movie.ratings = [.init(source: .imdb, value: 8.2, scale: .outOfTen),
                         .init(source: .rottenTomatoesAudience, value: 84, scale: .percent),
                         .init(source: .rottenTomatoes, value: 91, scale: .percent),
                         .init(source: .tmdb, value: 8, scale: .outOfTen)]
        let version = MediaVersion(id: "version", width: 3840, videoRange: "HDR10", audioChannels: 6)
        let information = MacDetailInformation(item: movie, version: version, spoilers: .default)
        XCTAssertEqual(information.ratings.map(\.source), [.rottenTomatoes, .rottenTomatoesAudience, .imdb, .tmdb])
        let protected = MacDetailInformation(item: movie, version: version,
                                             spoilers: .init(hideRatingsUntilWatched: true))
        XCTAssertTrue(protected.ratings.isEmpty)
        movie.kind = .episode
        XCTAssertTrue(MacDetailInformation(item: movie, version: version, spoilers: .init(isEnabled: true)).ratings.isEmpty)
        for width in [540, 1040] {
            let palette = width == 540 ? ThemePalette.dark : .light
            let view = information.frame(width: CGFloat(width)).fixedSize(horizontal: true, vertical: true)
                .foregroundStyle(palette.primaryText).background(palette.backgroundBase)
                .environment(\.themePalette, palette).environment(\.colorScheme, palette.isLight ? .light : .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            XCTAssertEqual(image.pixelsWide, width * 2)
            let shot = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                     uniformTypeIdentifier: "public.png")
            shot.name = "Information-\(width)"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    func testSelectedFileReplacesAllFormatsIncludingWhenItsMetadataIsEmpty() {
        let original = MediaVersion(id: "original", width: 3840, videoRange: "HDR10", audioChannels: 8)
        let alternate = MediaVersion(id: "alternate", height: 720, videoRange: "SDR")
        let unknown = MediaVersion(id: "unknown", fileName: "Title.4K.HDR.mkv")
        var item = MediaItem(id: "movie", title: "River", kind: .movie,
                             mediaInfo: .init(video: .init(width: 3840, videoRangeType: "HDR10")),
                             versions: [original, alternate, unknown], selectedVersionID: alternate.id)

        XCTAssertEqual(MacHeroCopy.formats(for: item, version: nil).map(\.label), ["720p", "SDR"])
        XCTAssertEqual(MacHeroCopy.formats(for: item, version: original).map(\.label), ["4K", "HDR10", "7.1"])
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: unknown).isEmpty)
        item.selectedVersionID = "removed"
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: nil).isEmpty)
    }

    func testSingleFilePrefersRichStreamFactsWithoutRepeatingThemInCopy() {
        let metadata = MediaSourceMetadata(video: .init(width: 3840, videoRangeType: "DOVIWithHDR10"),
                                           audio: .init(codec: "eac3", channels: 6))
        var item = MediaItem(id: "episode", title: "The crossing", kind: .episode, seasonNumber: 1,
                             episodeNumber: 3, officialRating: "TV-G", genres: ["Adventure"], mediaInfo: metadata,
                             versions: [.init(id: "only", width: 3840)])
        XCTAssertEqual(MacHeroCopy.formats(for: item, version: nil).map(\.accessibilityText),
                       ["4K", "Dolby Vision HDR10", "Dolby Digital+ 5.1"])
        let copy = MacHeroCopy(item: item, detail: true, spoilers: .init(isEnabled: true))
        XCTAssertEqual(copy.facts, "S1 E3")
        item.mediaInfo = nil
        XCTAssertEqual(MacHeroCopy.formats(for: item, version: nil).map(\.label), ["4K"])
    }

    func testForeignExternalAndUnplayableFilesSupplyNoFormats() {
        let foreign = MediaVersion(id: "file", height: 720, sourceAccountID: "other")
        var item = MediaItem(id: "movie", title: "River", kind: .movie,
                             mediaInfo: .init(video: .init(width: 3840)), sourceAccountID: "current",
                             versions: [foreign])
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: foreign).isEmpty)
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: nil).isEmpty)
        item.versions = [.init(id: "link", height: 1080, container: "strmlnk")]
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: nil).isEmpty)
        item.versions = []
        XCTAssertEqual(MacHeroCopy.formats(for: item, version: nil).map(\.label), ["4K"])
        item.locallyValidatedPlayableSource = false
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: nil).isEmpty)
    }

    @MainActor
    func testScoresKeepServerOrderAndDistinctLabelsButOmitDuplicatesAndInvalidNumbers() {
        let server = ExternalRating(source: .provider, value: 8, scale: .outOfTen,
                                    providerDisplay: .init(sourceID: "club", name: "Film Club", value: "A", order: 1))
        let other = ExternalRating(source: .provider, value: 9, scale: .outOfTen,
                                   providerDisplay: .init(sourceID: "festival", name: "Festival", value: "9", order: 2))
        let invalid = ExternalRating(source: .critic, value: .infinity, scale: .percent)
        let badges = MacHeroBadges(ratings: [server, invalid, other, server], familyGuidanceAge: nil, formats: [])
        XCTAssertEqual(badges.ratings, [server, other])
    }

    @MainActor
    func testHeroRendersDistinctCriticAndAudienceMarksAndHonorsExplicitVerdicts() throws {
        func image(_ source: RatingSource, _ value: Double, _ verdict: RatingVerdict? = nil) throws -> Data {
            try renderedScore(.init(source: source, value: value, scale: .percent, verdict: verdict))
        }

        for source in [RatingSource.rottenTomatoes, .rottenTomatoesAudience] {
            XCTAssertEqual(try image(source, 60), try image(source, 60, .positive))
            XCTAssertNotEqual(try image(source, 60), try image(source, 60, .negative))
            XCTAssertEqual(try image(source, 59), try image(source, 59, .negative))
            XCTAssertNotEqual(try image(source, 59), try image(source, 59, .positive))
        }
        XCTAssertNotEqual(try image(.rottenTomatoes, 80), try image(.rottenTomatoesAudience, 80))
        XCTAssertNotEqual(try image(.rottenTomatoes, 35), try image(.rottenTomatoesAudience, 35))
    }

    @MainActor
    func testServerTextOverridesIMDbArtworkButNotTMDB() throws {
        let display = ExternalRating.ProviderDisplay(sourceID: "club", name: "Film Club", value: "7.7", order: 0)
        let tmdb = ExternalRating(source: .tmdb, value: 7.7, scale: .outOfTen)
        let imdb = ExternalRating(source: .imdb, value: 7.7, scale: .outOfTen)
        var server = ExternalRating(source: .provider, value: 7.7, scale: .outOfTen, providerDisplay: display)
        let custom = try renderedScore(server)
        server.source = .imdb
        XCTAssertEqual(try renderedScore(server), custom)
        XCTAssertNotEqual(try renderedScore(imdb), custom)
        server.source = .tmdb
        XCTAssertEqual(try renderedScore(server), try renderedScore(tmdb))
        XCTAssertNotEqual(try renderedScore(server), custom)
    }

    @MainActor
    func testKnownServerRatingsUseDirectArtworkWithoutLosingTheFormattedValue() throws {
        for (source, key) in [(RatingSource.imdb, "imdb"), (.rottenTomatoes, "rt_critic"),
                              (.rottenTomatoesAudience, "popcorn"), (.anilist, "anilist")] {
            let direct = ExternalRating(source: source, value: 42, scale: .percent)
            var server = direct
            server.providerDisplay = .init(sourceID: key, name: "Server label", value: direct.displayValue, order: 1)
            XCTAssertEqual(try renderedScore(server), try renderedScore(direct), key)
            if key == "popcorn" {
                server.source = .provider
                XCTAssertEqual(try renderedScore(server), try renderedScore(direct))
            }
            server.providerDisplay?.value = "8/10"
            XCTAssertNotEqual(try renderedScore(server), try renderedScore(direct), key)
        }
    }

    @MainActor
    func testNamedMarksFollowServiceAliasesAndKeepCustomLabelsAndCohortsDistinct() throws {
        func image(_ key: String, name: String = "Trakt") throws -> Data {
            try renderedScore(.init(source: .provider, value: 80, scale: .outOfHundred,
                                    providerDisplay: .init(sourceID: key, name: name, value: "80/100")))
        }
        XCTAssertEqual(try image("trakt"), try image("whatson_trakt", name: "Trakt (WhatsOn)"))
        XCTAssertEqual(try image("simkl_mal"), try image("myanimelist", name: "MyAnimeList"))
        XCTAssertNotEqual(try image("club"), try image("trakt"))
        XCTAssertNotEqual(try image("club"), try image("club", name: "Festival"))
        let services = ["trakt", "rogerebert", "myanimelist", "mdblist", "simkl",
                        "publicmetadb.overall", "tvmaze", "senscritique", "betaseries", "whatson",
                        "metacritic", "metacriticuser", "allocine_critics", "allocine_users"]
        XCTAssertEqual(try Set(services.map { try image($0) }).count, services.count)
    }

    @MainActor
    func testAlternateScoresReserveSpaceForAnInlineLabel() throws {
        func width(_ key: String) throws -> CGFloat {
            let rating = ExternalRating(source: .provider, value: 80, scale: .outOfHundred,
                                        providerDisplay: .init(sourceID: key, name: key, value: "80/100"))
            let badges = MacHeroBadges(ratings: [rating], familyGuidanceAge: nil, formats: [])
            return try XCTUnwrap(ImageRenderer(content: badges.fixedSize()).nsImage).size.width
        }
        for (primary, alternate) in [("metacritic", "metacriticuser"), ("allocine_critics", "allocine_users")] {
            XCTAssertGreaterThan(try width(alternate), try width(primary), alternate)
        }
    }

    @MainActor
    func testTVmazeContrastsWithTheActivePaletteWithoutABackgroundTile() throws {
        let rating = ExternalRating(source: .provider, value: 76, scale: .outOfHundred,
                                    providerDisplay: .init(sourceID: "tvmaze", name: "TVmaze", value: "76/100"))
        for palette in [ThemePalette.light, .dark, .pureBlack] {
            let badges = MacHeroBadges(ratings: [rating], familyGuidanceAge: nil, formats: [])
                .fixedSize()
                .environment(\.themePalette, palette)
                .environment(\.colorScheme, palette.isLight ? .dark : .light)
            let renderer = ImageRenderer(content: badges)
            renderer.scale = 8
            let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            let frame = try XCTUnwrap(image.colorAt(x: 10, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(frame.alphaComponent, 0.95)
            XCTAssertEqual(frame.brightnessComponent, palette.isLight ? 0 : 1, accuracy: 0.1)
            let gap = try XCTUnwrap(image.colorAt(x: 10, y: image.pixelsHigh / 2 - 38))
            XCTAssertLessThan(gap.alphaComponent, 0.05)
        }
    }

    @MainActor
    func testHeroUsesSourceIdentityForMDBListAndShowsMetascoreOnce() throws {
        var score = ExternalRating(source: .provider, value: 85, scale: .outOfHundred,
                                   providerDisplay: .init(sourceID: "mdblist", name: "MDBList", value: "85/100"))
        let branded = try renderedScore(score)
        score.providerDisplay?.sourceID = "club"
        XCTAssertNotEqual(try renderedScore(score), branded)
        score.providerDisplay?.sourceID = "score"
        XCTAssertEqual(try renderedScore(score), branded)

        var meta = ExternalRating(source: .metacritic, value: 81, scale: .outOfHundred)
        let direct = try renderedScore(meta)
        meta.providerDisplay = .init(sourceID: "metacritic", name: "Metacritic", value: "81/100", order: 0)
        XCTAssertEqual(try renderedScore(meta), direct)
        meta.value = 39
        XCTAssertEqual(try renderedScore(meta), direct, "The logo must not render the raw score a second time.")
    }

    @MainActor
    private func renderedScore(_ score: ExternalRating) throws -> Data {
        let badges = MacHeroBadges(ratings: [score], familyGuidanceAge: nil, formats: [])
        return try XCTUnwrap(ImageRenderer(content: badges.fixedSize()).nsImage?.tiffRepresentation)
    }

    @MainActor
    func testHeroRatingArtworkInBothPalettes() throws {
        let ratings: [ExternalRating] = [
            .init(source: .rottenTomatoes, value: 80, scale: .percent),
            .init(source: .rottenTomatoesAudience, value: 82, scale: .percent),
            .init(source: .imdb, value: 7.5, scale: .outOfTen),
            .init(source: .tmdb, value: 7.7, scale: .outOfTen,
                  providerDisplay: .init(sourceID: "tmdb", name: "TMDB", value: "7.7", order: 3)),
            .init(source: .metacritic, value: 63, scale: .outOfHundred),
            .init(source: .letterboxd, value: 3.7, scale: .outOfFive),
            .init(source: .provider, value: 79, scale: .outOfHundred,
                  providerDisplay: .init(sourceID: "mdblist", name: "MDBList", value: "79/100"))
        ]
        let other: [ExternalRating] = [
            .init(source: .rottenTomatoes, value: 39, scale: .percent),
            .init(source: .rottenTomatoesAudience, value: 48, scale: .percent),
            .init(source: .anilist, value: 85, scale: .percent),
            .init(source: .community, value: 8, scale: .outOfTen),
            .init(source: .critic, value: 86, scale: .percent),
            .init(source: .provider, value: 8, scale: .outOfTen,
                  providerDisplay: .init(sourceID: "club", name: "Film Club", value: "A", order: 5))
        ]
        let named = [
            ("myanimelist", 88), ("simkl", 76), ("publicmetadb.overall", 85), ("whatson", 79),
            ("metacriticuser", 81), ("allocine_critics", 82), ("allocine_users", 74),
            ("betaseries", 77), ("senscritique", 72), ("tvmaze", 76)
        ].map { key, value in
            ExternalRating(source: .provider, value: Double(value), scale: .outOfHundred,
                           providerDisplay: .init(sourceID: key, name: key, value: "\(value)/100"))
        }
        for palette in [ThemePalette.dark, .light] {
            let fixture = VStack(alignment: .leading) {
                MacHeroBadges(ratings: ratings + [
                    .init(source: .provider, value: 100, scale: .outOfHundred,
                          providerDisplay: .init(sourceID: "rogerebert", name: "RogerEbert.com", value: "100/100")),
                    .init(source: .provider, value: 80, scale: .outOfHundred,
                          providerDisplay: .init(sourceID: "trakt", name: "Trakt", value: "80/100"))
                ], familyGuidanceAge: 8, formats: [])
                MacHeroBadges(ratings: other, familyGuidanceAge: nil, formats: [])
                MacHeroBadges(ratings: Array(named.prefix(6)), familyGuidanceAge: nil, formats: [])
                MacHeroBadges(ratings: Array(named.dropFirst(6)), familyGuidanceAge: nil, formats: [])
            }
            .fixedSize()
            .padding()
            .foregroundStyle(palette.primaryText)
            .background(palette.backgroundBase)
            .tint(.pink)
            .environment(\.themePalette, palette)
            .environment(\.colorScheme, palette.isLight ? .dark : .light)
            let renderer = ImageRenderer(content: fixture)
            renderer.scale = 2
            let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = palette.isLight ? "Hero ratings – light" : "Hero ratings – dark"
            attachment.lifetime = .keepAlways
            add(attachment)

            let variant = palette.isLight ? "OnLight" : ""
            for asset in ["RatingTomatoFresh", "RatingTomatoRotten", "RatingPopcornFresh" + variant,
                          "RatingPopcornRotten" + variant, "IMDbLogo", "TMDBPrimaryShortBlue",
                          "MDBListLogo", "MetacriticLogo", "TraktLogo", "MyAnimeListLogo", "SimklLogo",
                          "PublicMetaDBLogo", "AlloCineLogo", "BetaSeriesLogo", "SensCritiqueLogo",
                          palette.isLight ? "TVmazeLogo" : "TVmazeLogoOnDark",
                          palette.isLight ? "AniListLogoOnLight" : "AniListLogoOnDark"] {
                XCTAssertNotNil(NSImage(named: asset), asset)
            }
        }
    }

    @MainActor func testScoresThatArriveLateFadeInUnlessMotionIsReduced() async throws {
        struct Row: View {
            let ratings: [ExternalRating]
            let reduced: Bool
            var body: some View {
                VStack { MacHeroBadges(ratings: ratings, familyGuidanceAge: nil, formats: []) }
                    .heroFactArrivals(ratings: ratings, familyGuidanceAge: nil, badges: [])
                    .foregroundStyle(.white)
                    .frame(width: 300, height: 60)
                    .background(.black)
                    .environment(\._accessibilityReduceMotion, reduced)
            }
        }
        for reduced in [false, true] {
            let host = NSHostingView(rootView: Row(ratings: [], reduced: reduced))
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 300, height: 60), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            window.orderBack(nil)
            func brightest() throws -> CGFloat {
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                var result: CGFloat = 0
                for y in 0..<bitmap.pixelsHigh { for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                    result = max(result, bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0)
                } }
                return result
            }
            XCTAssertLessThan(try brightest(), 0.05)
            host.rootView = Row(ratings: [.init(source: .imdb, value: 7.9, scale: .outOfTen)], reduced: reduced)
            var levels: [CGFloat] = []
            let deadline = ContinuousClock.now + .seconds(4)
            repeat {
                levels.append(try brightest())
                try await Task.sleep(for: .milliseconds(8))
            } while (levels.last ?? 0) < 0.9 && ContinuousClock.now < deadline
            XCTAssertGreaterThan(levels.last ?? 0, 0.9)
            XCTAssertEqual(levels.contains { $0 > 0.08 && $0 < 0.8 }, !reduced, "reduced: \(reduced), \(levels)")
        }
    }

}
