#if os(iOS)
@testable import CoreModels
import CoreUI
import FeatureAuth
import FeatureHomeCore
@testable import MetadataKit
import Observation
import SwiftUI
import Synchronization
import UIKit
import Vision
import XCTest
@testable import AppShelliOS

@MainActor
final class HomeHeroVisibilityPresentationTests: XCTestCase {
    func testHomeMovieHeroUsesFetchedTitleWithoutASecondRootLookup() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "MovieRoot-\(UUID())"))
        let app = PlozziOSAppModel(
            accountStore: AccountStore(secureStore: InMemorySecureStore()),
            profileStore: ProfileStore(defaults: defaults)
        )
        let sparse = MediaItem(
            id: "movie", title: "Signal", kind: .movie,
            allowsTitleBasedMetadataMatching: false, sourceAccountID: "header-fixture"
        )
        let reads = Mutex<[String]>([])
        let provider = SeriesHeaderMobileProvider(itemLookup: { id in
            reads.withLock { $0.append(id) }
            guard id == sparse.id else { throw AppError.notFound }
            var movie = sparse
            movie.title = "Mountain"
            return movie
        })
        let account = Account(
            id: "header-fixture", server: provider.session.server, userID: "fixture",
            userName: "Fixture", deviceID: "fixture"
        )
        app.accountsProviders.registry.register(.jellyfin) { _ in provider }
        try app.accountsProviders.accountStore.add(account, token: "fixture")
        try app.accountsProviders.connectAuthenticatedSource(account)
        app.accountsProviders.reloadAccounts()
        let content = NavigationStack {
            PlozziOSHomeHeroCarousel(
                items: [sparse], autoAdvance: false, autoAdvanceSeconds: 30,
                onPlay: { _ in }, pullModel: PlozziOSHomeHeroPullModel()
            )
        }
        .environment(app)
        .environment(HeroTrailerController())
        .environment(PlozziOSSidebarGeometryModel())
        try await withWindow(content, sizeClass: .compact) { window in
            let deadline = ContinuousClock.now + .seconds(5)
            var text = ""
            repeat {
                try await self.settle(window)
                text = try self.renderedText(in: window)
            } while !text.localizedCaseInsensitiveContains("Mountain") && ContinuousClock.now < deadline
            XCTAssertTrue(text.localizedCaseInsensitiveContains("Mountain"), "Rendered hero: \(text)")
            let movieReads = reads.withLock { $0.filter { $0 == sparse.id }.count }
            XCTAssertGreaterThan(movieReads, 0)
            XCTAssertLessThanOrEqual(movieReads, 2, "The root and Play target may each hydrate the movie once.")
        }
    }

    func testHomeHeroAutoAdvancesExactlyOneItemAtATime() async throws {
        let app = PlozziOSAppModel()
        let items = (1...4).map { index in
            MediaItem(
                id: "hero-\(index)", title: "Hero \(index)", kind: .movie,
                allowsTitleBasedMetadataMatching: false
            )
        }
        let state = HeroAutoAdvanceFixtureState(items: items, autoAdvance: true, autoAdvanceSeconds: 2)
        let content = HeroAutoAdvanceFixtureView(state: state)
            .environment(app)
            .environment(HeroTrailerController())
            .environment(PlozziOSSidebarGeometryModel())
        try await withWindow(content, sizeClass: .compact) { window in
            try await self.settle(window)
            XCTAssertEqual(state.settledHistory.first?.id, "hero-1")

            let deadline = ContinuousClock.now + .seconds(12)
            while state.settledHistory.count < 4, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }

            let ids = state.settledHistory.prefix(4).map(\.id)
            XCTAssertEqual(ids, ["hero-1", "hero-2", "hero-3", "hero-4"],
                           "Auto-advance must step one item at a time; saw \(ids)")

            for idx in 1..<min(4, state.settledHistory.count) {
                let gap = state.settledHistory[idx - 1].at.duration(to: state.settledHistory[idx].at)
                XCTAssertGreaterThanOrEqual(
                    gap, .milliseconds(1400),
                    "Slide \(idx - 1) -> \(idx) advanced too soon (\(gap)), indicating a double-advance"
                )
            }
        }
    }

    func testHomeHeroArrivalKeepsViewerOnFirstItemAndFlowsNaturally() async throws {
        let app = PlozziOSAppModel()
        let first = MediaItem(
            id: "hero-1", title: "Hero 1", kind: .movie,
            allowsTitleBasedMetadataMatching: false
        )
        let second = MediaItem(
            id: "hero-2", title: "Hero 2", kind: .movie,
            allowsTitleBasedMetadataMatching: false
        )
        let third = MediaItem(
            id: "hero-3", title: "Hero 3", kind: .movie,
            allowsTitleBasedMetadataMatching: false
        )
        let state = HeroAutoAdvanceFixtureState(items: [first], autoAdvance: true, autoAdvanceSeconds: 2)
        let content = HeroAutoAdvanceFixtureView(state: state)
            .environment(app)
            .environment(HeroTrailerController())
            .environment(PlozziOSSidebarGeometryModel())
        try await withWindow(content, sizeClass: .compact) { window in
            try await self.settle(window)
            XCTAssertEqual(state.latestPinned, ["hero-1"], "First visible hero item must be pinned immediately.")

            // Wait longer than autoAdvanceSeconds while only the first item has arrived.
            try await Task.sleep(for: .milliseconds(2400))
            XCTAssertEqual(state.settledHistory.map(\.id), ["hero-1"])

            // Additional hero items arrive. Viewer must remain on hero-1 for a full dwell, not jump immediately.
            state.items = [first, second, third]
            try await Task.sleep(for: .milliseconds(900))
            XCTAssertEqual(state.settledHistory.last?.id, "hero-1",
                           "Arriving hero items must not immediately yank the viewer off the first hero.")

            let deadline = ContinuousClock.now + .seconds(5)
            while state.settledHistory.count < 2, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertEqual(state.settledHistory.prefix(2).map(\.id), ["hero-1", "hero-2"])

            // Ensure it does not double-advance to hero-3 right after reaching hero-2.
            try await Task.sleep(for: .milliseconds(900))
            XCTAssertEqual(state.settledHistory.last?.id, "hero-2",
                           "Must stay on hero-2 for its dwell instead of double-advancing to hero-3.")
        }
    }

    func testHomeHeroKeepsCurrentItemWhenLiveMergePrependsAndAppends() async throws {
        let app = PlozziOSAppModel()
        let zero = MediaItem(id: "hero-0", title: "Hero 0", kind: .movie, allowsTitleBasedMetadataMatching: false)
        let first = MediaItem(id: "hero-1", title: "Hero 1", kind: .movie, allowsTitleBasedMetadataMatching: false)
        let second = MediaItem(id: "hero-2", title: "Hero 2", kind: .movie, allowsTitleBasedMetadataMatching: false)
        let third = MediaItem(id: "hero-3", title: "Hero 3", kind: .movie, allowsTitleBasedMetadataMatching: false)
        let state = HeroAutoAdvanceFixtureState(items: [first, second], autoAdvance: false, autoAdvanceSeconds: 10)
        let content = HeroAutoAdvanceFixtureView(state: state)
            .environment(app)
            .environment(HeroTrailerController())
            .environment(PlozziOSSidebarGeometryModel())
        try await withWindow(content, sizeClass: .compact) { window in
            try await self.settle(window)
            XCTAssertEqual(state.settledHistory.last?.id, "hero-1")

            state.items = [zero, first, second, third]
            try await self.settle(window)
            XCTAssertEqual(state.settledHistory.last?.id, "hero-1",
                           "Prepending/appending arriving items must keep the viewer on the hero they are already viewing.")
            XCTAssertEqual(state.latestPinned, ["hero-1"])
        }
    }

    func testHomeHeroShowsMoreInfoPrimaryButtonWhenUnplayableAndUnrequestable() async throws {
        let app = PlozziOSAppModel()
        let upcoming = MediaItem(
            id: "tmdb:series:999", title: "Distant Horizon", kind: .series,
            discoverySources: Array(HeroDiscoverySource.allCases.prefix(1)),
            allowsTitleBasedMetadataMatching: false
        )
        let presentation = HeroPresentation(item: upcoming, artworkStyle: .compactPortrait, surface: .home)
        let content = PlozziOSHomeHeroForeground(
            item: upcoming,
            detailItem: upcoming,
            watchlistItem: upcoming,
            presentation: presentation,
            style: .compactPortrait,
            onPlay: { _ in },
            onOpenDetails: {},
            heroRequest: PlozziOSHeroRequest(
                cta: .unavailable,
                isRequesting: false,
                actingName: nil,
                onRequest: { _ in },
                readiness: .unavailable
            )
        )
        .environment(app)
        try await withWindow(content, sizeClass: .compact) { window in
            try await self.settle(window)
            let text = try self.renderedText(in: window)
            XCTAssertTrue(
                text.localizedCaseInsensitiveContains("More Info"),
                "Unplayable/unrequestable hero items must render a More Info primary button; saw: \(text)"
            )
        }
    }

    func testCompactDetailKeepsTitleAtArtworkBottomAndGrowsBelowIt() async throws {
        let app = PlozziOSAppModel()
        let original = app.profiles.activeProfileID
        let profile = app.profiles.add(name: "Extended detail fixture", isAwaitingSetup: false)
        app.selectProfile(profile.id)
        defer {
            app.selectProfile(original)
            app.profiles.remove(profile.id)
        }
        let item = MediaItem(
            id: "extended-detail", title: "SIGNAL", kind: .movie,
            overview: "Across the stars.", officialRating: "PG", genres: ["Documentary"],
            allowsTitleBasedMetadataMatching: false
        )
        let content = ScrollView {
            VStack(spacing: 0) {
                PlozziOSDetailHeroSection(
                    item: item, backdropItem: item, playableItem: item,
                    sources: [], selectedSourceAccountID: nil, versions: [], selectedVersionID: nil,
                    onSelectSource: { _ in }, onSelectVersion: { _ in },
                    actionHandler: SizingActions(), onPlay: { _, _ in }
                )
                .background(FrameProbe(identifier: "detail-header"))
                Text("Cast & Crew")
                    .frame(height: 180)
                    .background(FrameProbe(identifier: "next-detail-row"))
            }
        }
        .background(.black)
        .environment(app)
        .environment(HeroTrailerController())
        .environment(PlozziOSSidebarGeometryModel())
        try await withWindow(content, sizeClass: .compact) { window in
            try await Task.sleep(for: .milliseconds(600))
            let header = try XCTUnwrap(self.find("detail-header", in: window))
            let row = try XCTUnwrap(self.find("next-detail-row", in: window))
            let headerFrame = header.convert(header.bounds, to: window)
            let rowFrame = row.convert(row.bounds, to: window)
            let artworkHeight: CGFloat = 844 * 0.76
            XCTAssertGreaterThan(headerFrame.height, artworkHeight + 120,
                                 "Metadata and actions must grow below, not inside, the artwork.")
            XCTAssertEqual(rowFrame.minY, headerFrame.maxY, accuracy: 1)
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "extended-detail-initial-viewport"
            attachment.lifetime = .keepAlways
            self.add(attachment)
            let title = try XCTUnwrap(HeroTextInk.frames(in: image, terms: ["SIGNAL"])["SIGNAL"])
            XCTAssertGreaterThan(title.minY - headerFrame.minY, artworkHeight - 100,
                                 "The title must remain at the taller artwork's lower edge.")

            let scroll = try XCTUnwrap(self.scrollViews(in: window).first)
            scroll.setContentOffset(CGPoint(x: 0, y: 300), animated: false)
            try await self.settle(window)
            let lower = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let lowerAttachment = XCTAttachment(image: lower)
            lowerAttachment.name = "extended-detail-actions-and-next-row"
            lowerAttachment.lifetime = .keepAlways
            self.add(lowerAttachment)
            let play = try XCTUnwrap(HeroTextInk.frames(
                in: lower, terms: ["Play"], darkTerms: ["Play"]
            )["Play"])
            let scrolledHeader = header.convert(header.bounds, to: window)
            XCTAssertGreaterThan(play.minY - scrolledHeader.minY, artworkHeight)
        }
    }

    func testCompactSeriesPlayStaysPutAsMetadataAndTrailerArrive() async throws {
        let app = PlozziOSAppModel()
        let seed = MediaItem(id: "show", title: "Signal", kind: .series, allowsTitleBasedMetadataMatching: false)
        var partial = seed
        partial.overview = String(repeating: "An expedition beyond the stars. ", count: 5)
        partial.productionYear = 2026
        var show = partial
        show.officialRating = "PG"
        let episode = MediaItem(
            id: "episode", title: "Pilot", kind: .episode, seasonNumber: 1, episodeNumber: 1,
            mediaInfo: .init(video: .init(width: 1920, height: 1080))
        )
        let trailer = MediaItem(id: "trailer", title: "Preview", kind: .video)
        func foreground(_ item: MediaItem, trailer: MediaItem?) -> some View {
            let presentation = HeroPresentation(item: item, artworkStyle: .compactPortrait, surface: .detail)
            return PlozziOSDetailHeroForeground(
                item: item, rootItem: item, playableItem: episode,
                sources: [], selectedSourceAccountID: nil, versions: [], selectedVersionID: nil,
                onSelectSource: { _ in }, onSelectVersion: { _ in },
                presentation: presentation, fallbackPresentation: presentation,
                style: .compactPortrait, actionHandler: SizingActions(), onPlay: { _, _ in },
                trailerItem: trailer, onPlayTrailer: { _ in }
            )
            .frame(height: 265, alignment: .top)
        }
        let content = VStack(spacing: 0) {
            foreground(seed, trailer: nil)
            foreground(partial, trailer: nil)
            foreground(show, trailer: trailer)
        }
        .environment(app)
        .background(Color.black)
        .ignoresSafeArea()
        try await withWindow(content, sizeClass: .compact) { window in
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let width = Int(window.bounds.width), height = Int(window.bounds.height)
            var pixels = [UInt8](repeating: 0, count: width * height)
            let source = try XCTUnwrap(image.cgImage)
            try pixels.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(
                    data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0
                ))
                context.draw(source, in: window.bounds)
            }
            let frames = try (0..<3).map { index in
                let rows = (0..<265).compactMap { y -> CGPoint? in
                    let start = (index * 265 + y) * width
                    let row = pixels[start..<(start + width)]
                    guard let pill = row.split(whereSeparator: { $0 < 200 }).first(where: { $0.count > 100 }) else {
                        return nil
                    }
                    return CGPoint(x: pill.startIndex - start, y: y)
                }
                return CGPoint(x: try XCTUnwrap(rows.map(\.x).min()), y: try XCTUnwrap(rows.first).y)
            }
            for frame in frames.dropFirst() {
                XCTAssertEqual(frame.x, frames[0].x, accuracy: 1)
                XCTAssertEqual(frame.y, frames[0].y, accuracy: 1)
            }
        }
    }

    func testCompactDetailBadgesStayCloseToSynopsisAndActions() async throws {
        let app = PlozziOSAppModel()
        let original = app.profiles.activeProfileID
        let profile = app.profiles.add(name: "Detail spacing fixture", isAwaitingSetup: false)
        app.selectProfile(profile.id)
        defer {
            app.selectProfile(original)
            app.profiles.remove(profile.id)
        }
        let item = MediaItem(
            id: "spacing-fixture", title: "SIGNAL", kind: .movie,
            overview: "Across the stars.", officialRating: "PG", genres: ["Documentary"],
            allowsTitleBasedMetadataMatching: false,
            mediaInfo: .init(
                video: .init(width: 3840, height: 2160, videoRangeType: "DOVIWithHDR10"),
                audio: .init(codec: "eac3", channels: 6)
            )
        )
        let presentation = HeroPresentation(item: item, artworkStyle: .compactPortrait, surface: .detail)
        let foreground = PlozziOSDetailHeroForeground(
            item: item, rootItem: item, playableItem: item,
            sources: [], selectedSourceAccountID: nil, versions: [], selectedVersionID: nil,
            onSelectSource: { _ in }, onSelectVersion: { _ in },
            presentation: presentation, fallbackPresentation: presentation,
            style: .compactPortrait, actionHandler: SizingActions(), onPlay: { _, _ in }
        )
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(app)
        for colorScheme in [ColorScheme.dark, .light] {
            try await withWindow(
                foreground.background(colorScheme == .dark ? Color.black : Color.white),
                sizeClass: .compact, colorScheme: colorScheme
            ) { window in
                try await self.settle(window)
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "compact-detail-badge-spacing-\(colorScheme)"
                attachment.lifetime = .keepAlways
                self.add(attachment)
                let frames = try HeroTextInk.frames(
                    in: image, terms: ["Across the stars", "HDR", "Play"],
                    darkTerms: colorScheme == .dark ? ["Play"] : ["Across the stars", "HDR"]
                )
                let synopsis = try XCTUnwrap(frames["Across the stars"])
                let badge = try XCTUnwrap(frames["HDR"])
                let play = try XCTUnwrap(frames["Play"])
                let upperGap = badge.minY - synopsis.maxY
                let lowerGap = play.minY - badge.maxY
                XCTAssertGreaterThan(upperGap, 20, "Keep breathing room above the badges.")
                XCTAssertLessThanOrEqual(upperGap, 28, "Use 8-point padding, not a button-height slot.")
                XCTAssertGreaterThan(lowerGap, 36, "Keep breathing room below the badges.")
                XCTAssertLessThanOrEqual(lowerGap, 45, "Use 8-point padding without an extra action-row gap.")
                XCTAssertEqual(lowerGap - 14, upperGap, accuracy: 10,
                               "Allow for Play's native label inset, then keep the visible gaps balanced.")
            }
        }
    }

    func testSeriesDetailsKeepSeriesMetadataAcrossEntryRoutesAndSizeClasses() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SeriesHeader-\(UUID())"))
        let app = PlozziOSAppModel(
            accountStore: AccountStore(secureStore: InMemorySecureStore()),
            profileStore: ProfileStore(defaults: defaults)
        )
        let original = app.profiles.activeProfileID
        let profile = app.profiles.add(name: "Series header fixture", isAwaitingSetup: false)
        app.selectProfile(profile.id)
        app.settings.heroBackground.settings.detailMode = .off
        app.settings.spoilers.settings = .default
        defer {
            app.selectProfile(original)
            app.profiles.remove(profile.id)
        }
        let provider = SeriesHeaderMobileProvider()
        let server = MediaServer(
            id: "header-fixture", name: "Fixture",
            baseURL: URL(string: "https://fixture.invalid")!, provider: .jellyfin
        )
        let account = Account(
            id: "header-fixture", server: server,
            userID: "fixture", userName: "Fixture", deviceID: "fixture"
        )
        app.accountsProviders.registry.register(.jellyfin) { _ in provider }
        try app.accountsProviders.accountStore.add(account, token: "fixture")
        try app.accountsProviders.connectAuthenticatedSource(account)
        app.accountsProviders.reloadAccounts()
        for sizeClass in [UserInterfaceSizeClass.compact, .regular] {
            for item in [provider.show, provider.season, provider.episode] {
                let content = NavigationStack {
                    PlozziOSItemDetailView(appModel: app, provider: provider, item: item)
                }
                .environment(app)
                .environment(HeroTrailerController())
                .environment(PlozziOSSidebarGeometryModel())
                try await withWindow(content, sizeClass: sizeClass) { window in
                    let deadline = ContinuousClock.now.advanced(by: .seconds(12))
                    var text = ""
                    repeat {
                        try await self.settle(window)
                        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                        }
                        let request = VNRecognizeTextRequest()
                        request.recognitionLanguages = ["en-US"]
                        try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
                        text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                        if text.contains("quiet village") && text.contains("8.7") { break }
                    } while ContinuousClock.now < deadline
                    XCTAssertTrue(text.contains("quiet village"), "\(sizeClass), \(item.kind): \(text)")
                    XCTAssertTrue(text.contains("8.7"), "\(sizeClass), \(item.kind): \(text)")
                    XCTAssertFalse(text.contains("2.3"), "Episode ratings must not replace the series ratings: \(text)")
                }
            }
        }
    }

    func testSeriesDetailResolvesPlayButtonAndBadgesWithoutScrolling() async throws {
        let suite = "com.plozz.tests.no-scroll-detail.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = PlozziOSAppModel(
            accountStore: AccountStore(secureStore: InMemorySecureStore()),
            profileStore: ProfileStore(defaults: defaults)
        )
        let original = app.profiles.activeProfileID
        let profile = app.profiles.add(name: "No-scroll detail fixture", isAwaitingSetup: false)
        app.selectProfile(profile.id)
        app.settings.heroBackground.settings.detailMode = .off
        app.settings.spoilers.settings = .default
        defer {
            app.selectProfile(original)
            app.profiles.remove(profile.id)
        }

        let provider = NoScrollSeriesDetailProvider()
        let server = MediaServer(
            id: "no-scroll-fixture", name: "Fixture",
            baseURL: URL(string: "https://fixture.invalid")!, provider: .jellyfin
        )
        let account = Account(
            id: "no-scroll-fixture", server: server,
            userID: "fixture", userName: "Fixture", deviceID: "fixture"
        )
        app.accountsProviders.registry.register(.jellyfin) { _ in provider }
        try app.accountsProviders.accountStore.add(account, token: "fixture")
        app.profiles.setActiveAccountIDs([account.id], for: profile.id)
        app.accountsProviders.reloadAccounts()

        let content = NavigationStack {
            PlozziOSItemDetailView(appModel: app, provider: provider, item: provider.show)
        }
        .environment(app)
        .environment(HeroTrailerController())
        .environment(PlozziOSSidebarGeometryModel())

        try await withWindow(content, sizeClass: .compact) { window in
            let deadline = ContinuousClock.now.advanced(by: .seconds(12))
            var text = ""
            repeat {
                try await self.settle(window)
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let request = VNRecognizeTextRequest()
                request.recognitionLanguages = ["en-US"]
                try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
                text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                if text.contains("S1 E1") && text.contains("4K") { break }
            } while ContinuousClock.now < deadline

            XCTAssertTrue(
                text.contains("Start watching") || text.contains("Play"),
                "Hero Play button must resolve without scrolling: \(text)"
            )
            XCTAssertTrue(text.contains("S1 E1"), "Hero Play button must bind opening episode without scrolling: \(text)")
            XCTAssertTrue(text.contains("4K"), "Opening-episode technical badges must resolve without scrolling: \(text)")
            XCTAssertEqual(provider.seasonChildrenFetchCount(), 1, "Opening season should be fetched once without scrolling.")

            if let scroll = self.scrollViews(in: window).first {
                let targetY = max(0, scroll.contentSize.height - scroll.bounds.height)
                scroll.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
                try await self.settle(window)
            }
            XCTAssertEqual(provider.seasonChildrenFetchCount(), 1, "Scrolling to mount the episode browser must not duplicate the opening-season fetch.")
        }
    }

    func testHomeLogoWidthExpandsTheReadingColumnWithinTheViewport() async throws {
        let app = PlozziOSAppModel()
        let original = app.profiles.activeProfileID
        let profile = app.profiles.add(name: "Hero width fixture", isAwaitingSetup: false)
        app.selectProfile(profile.id)
        defer {
            app.selectProfile(original)
            app.profiles.remove(profile.id)
        }

        let item = MediaItem(
            id: "width-fixture", title: "Across the stars", kind: .movie,
            overview: String(repeating: "An expedition beyond the stars. ", count: 20),
            allowsTitleBasedMetadataMatching: false
        )
        for sizeClass in [UserInterfaceSizeClass.compact, .regular] {
            let style: HeroArtworkStyle = sizeClass == .compact ? .compactPortrait : .landscape
            let content = HomeWidthFixture(item: item, style: style).environment(app)
            try await withWindow(content, sizeClass: sizeClass) { window in
                var widths: [Int: CGFloat] = [:]
                for size in [-10, 0, 10] {
                    app.settings.hero.settings.logoSize = .init(rawValue: size)
                    for text in [0, 5] {
                        app.settings.hero.settings.textSize = .init(rawValue: text)
                        try await self.settle(window)
                        let probe = try XCTUnwrap(self.find("reading-column", in: window))
                        let frame = probe.convert(probe.bounds, to: window)
                        XCTAssertGreaterThanOrEqual(frame.minX, 0)
                        XCTAssertLessThanOrEqual(frame.maxX, window.bounds.width)
                        if let width = widths[size] {
                            XCTAssertEqual(frame.width, width, accuracy: 1, "Text size alone must not widen the column.")
                        } else {
                            widths[size] = frame.width
                        }
                    }
                }
                XCTAssertEqual(try XCTUnwrap(widths[-10]), try XCTUnwrap(widths[0]), accuracy: 1)
                if sizeClass == .regular {
                    XCTAssertEqual(try XCTUnwrap(widths[0]), 480, accuracy: 1)
                    XCTAssertEqual(try XCTUnwrap(widths[10]), 720, accuracy: 1)
                } else {
                    XCTAssertEqual(try XCTUnwrap(widths[10]), try XCTUnwrap(widths[0]), accuracy: 1)
                }
            }
        }
    }

    func testDetailActionsPreservePlaybackAndStandaloneSubjects() async throws {
        let app = PlozziOSAppModel()
        let provider = SeriesHeaderMobileProvider()
        var playable = provider.episode
        playable.id = "alternate-playback-copy"
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie)
        for sizeClass in [UserInterfaceSizeClass.compact, .regular] {
            for item in [provider.show, provider.episode, movie] {
                let actions = RecordingSeriesActions()
                let content = PlozziOSDetailHeroSection(
                    item: item, backdropItem: item, playableItem: playable,
                    sources: [], selectedSourceAccountID: nil, versions: [], selectedVersionID: nil,
                    onSelectSource: { _ in }, onSelectVersion: { _ in },
                    actionHandler: actions, onPlay: { _, _ in }
                )
                .environment(app)
                .environment(HeroTrailerController())
                .environment(PlozziOSSidebarGeometryModel())
                try await withWindow(content, sizeClass: sizeClass) { window in
                    try await self.settle(window)
                    XCTAssertEqual(actions.requestedSubjects.first?.id, item.kind == .series ? playable.id : item.id)
                    XCTAssertTrue(actions.requestedSubjects.contains(where: { $0.id == item.id }))
                }
            }
        }
    }

    private final class RecordingSeriesActions: MediaItemActionHandling {
        var requestedSubjects: [MediaItem] = []
        func actions(for item: MediaItem, context: MediaItemActionContext) -> [MediaItemAction] {
            requestedSubjects.append(item)
            return item.kind == .episode ? [.markWatched] : [.addToWatchlist]
        }

        func perform(_ action: MediaItemAction, on item: MediaItem, context: MediaItemActionContext) {}
    }

    func testHomeAndDetailTextSizingChangesMetadataAndDescriptionButNotActionText() async throws {
        let app = PlozziOSAppModel()
        let original = app.profiles.activeProfileID
        let profile = app.profiles.add(name: "Text sizing fixture", isAwaitingSetup: false)
        app.selectProfile(profile.id)
        defer {
            app.selectProfile(original)
            app.profiles.remove(profile.id)
        }
        let item = MediaItem(
            id: "text-sizing-fixture", title: "SIGNAL", kind: .movie,
            overview: "Across the stars.", officialRating: "PG", genres: ["Documentary"],
            allowsTitleBasedMetadataMatching: false
        )
        for detail in [false, true] {
            for sizeClass in [UserInterfaceSizeClass.compact, .regular] {
                let style: HeroArtworkStyle = sizeClass == .compact ? .compactPortrait : .landscape
                app.settings.hero.settings.textSize = .default
                app.settings.detailPage.settings.textSize = .default
                let foreground = Group {
                    if detail {
                        PlozziOSDetailHeroSection(
                            item: item, backdropItem: item, playableItem: item,
                            sources: [], selectedSourceAccountID: nil, versions: [], selectedVersionID: nil,
                            onSelectSource: { _ in }, onSelectVersion: { _ in },
                            actionHandler: SizingActions(), onPlay: { _, _ in }
                        )
                        .environment(HeroTrailerController())
                    } else {
                        PlozziOSHomeHeroForeground(
                            item: item, detailItem: item, watchlistItem: item,
                            presentation: HeroPresentation(item: item, artworkStyle: style, surface: .home),
                            style: style, onPlay: { _ in }
                        )
                        .padding(24)
                    }
                }
                .environment(app)
                .environment(PlozziOSSidebarGeometryModel())
                try await withWindow(
                    ScrollView { foreground },
                    sizeClass: sizeClass
                ) { window in
                    try await Task.sleep(for: .milliseconds(600))
                    var baseline: [String: CGFloat] = [:]
                    for step in [0, -5, 5] {
                        app.settings.hero.settings.textSize = HeroTextSize(rawValue: step)
                        app.settings.detailPage.settings.textSize = HeroTextSize(rawValue: step)
                        try await self.settle(window)
                        let scroll = try XCTUnwrap(self.scrollViews(in: window).first)
                        var frames: [String: CGRect] = [:]
                        let bottom = max(0, scroll.contentSize.height - scroll.bounds.height)
                        for offset in [CGFloat.zero, bottom] {
                            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
                            try await self.settle(window)
                            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                            }
                            let attachment = XCTAttachment(image: image)
                            attachment.name = "mobile-\(detail ? "detail" : "home")-text-\(sizeClass)-\(step)-\(offset)"
                            attachment.lifetime = .keepAlways
                            self.add(attachment)
                            frames.merge(try HeroTextInk.frames(
                                in: image, terms: ["SIGNAL", "Documentary", "Across the stars", "Play"],
                                darkTerms: ["Play"]
                            )) { current, _ in current }
                        }
                        for text in ["SIGNAL", "Documentary", "Across the stars", "Play"] {
                            let height = try XCTUnwrap(frames[text], "Missing \(text), \(sizeClass), step \(step)").height
                            if step == 0 { baseline[text] = height }
                            let scale = text == "Play" ? 1 : app.settings.hero.settings.textSize.scale
                            XCTAssertEqual(
                                height, try XCTUnwrap(baseline[text]) * scale, accuracy: 4, "\(text), \(step)")
                        }
                    }
                }
            }
        }
    }

    private final class SizingActions: MediaItemActionHandling {
        func actions(for item: MediaItem, context: MediaItemActionContext) -> [MediaItemAction] { [] }
        func perform(_ action: MediaItemAction, on item: MediaItem, context: MediaItemActionContext) {}
    }

    func testVisibleUpcomingCopyFetchesThePlayableEpisodeWhenTheOriginalRowIsHidden() async throws {
        let suite = "HomeEpisodeRelease.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let accounts = AccountStore(secureStore: InMemorySecureStore())
        let app = PlozziOSAppModel(accountStore: accounts, profileStore: ProfileStore(defaults: defaults))
        let availableAt = Mutex<Date?>(nil)
        let provider = ToggleLatestProvider(items: []) {
            guard availableAt.withLock({ $0.map { $0 <= Date() } == true }) else { return [] }
            return [MediaItem(id: "e8", title: "Episode 8", kind: .episode,
                              seasonNumber: 3, episodeNumber: 8, seriesID: "show")]
        }
        app.accountsProviders.registry.register(.jellyfin) { _ in provider }
        try accounts.add(provider.account, token: "fixture")
        let profile = app.profiles.add(name: "Viewer", activeAccountIDs: [provider.account.id], isAwaitingSetup: false)
        app.selectProfile(profile.id)
        app.settings.hero.settings.isEnabled = false
        let visibility = app.settings.homeVisibility
        let catalog = HomeSectionCatalog(libraries: [])
        try visibility.addUpcomingRow(name: "Weekly episodes", categories: [.otherEpisodes], catalog: catalog)
        try visibility.setHomeSectionVisible(false, id: .global(.upcoming), catalog: catalog)
        let model = HomeViewModel(accounts: [.init(account: provider.account, provider: provider)],
                                  layoutStore: InMemoryHomeLayoutStore(), currentVisibility: { visibility.visibility })
        defer { model.invalidate() }
        await model.load()
        let home = NavigationStack {
            PlozziOSHomeView(appModel: app, viewModel: model, onAddServer: {}, onShowSettings: {})
        }
        .environment(app)
        .environment(HeroTrailerController())
        .environment(PlozziOSSidebarGeometryModel())
        .environment(\.scenePhase, .active)
        try await withWindow(home, sizeClass: .compact) { _ in
            let air = Date().addingTimeInterval(2)
            let season = [8, 9].map { number in
                UpcomingEpisode(seriesIdentity: .external(source: "tvdb", value: "42"), seasonNumber: 3,
                                episodeNumber: number, airDate: number == 8 ? air : air.addingTimeInterval(7 * 86_400),
                                datePrecision: .dateAndTime, source: .tvmaze, refreshedAt: Date())
            }
            let show = MediaItem(id: "show", title: "Returning series", kind: .series, sourceAccountID: provider.account.id)
            let releases = UpcomingReleaseBuilder.episodes(season, for: show)
            availableAt.withLock { $0 = air }
            await model.upcoming.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { .init(releases: releases) }
            XCTAssertEqual(try model.contentSnapshot(for: .upcoming, visibility: visibility.visibility).map(\.id), ["show"])
            XCTAssertTrue(try model.contentSnapshot(for: .continueWatching, visibility: visibility.visibility).isEmpty)
            let timeout = ContinuousClock.now + .seconds(12)
            while model.state.value?.continueWatching.first?.id != "e8", ContinuousClock.now < timeout {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(try model.contentSnapshot(for: .continueWatching, visibility: visibility.visibility).map(\.id), ["e8"])
            XCTAssertTrue(try model.contentSnapshot(for: .upcoming, visibility: visibility.visibility).isEmpty)
        }
    }

    func testReturningToHomeCatchesAnEpisodeThatAiredWhileCovered() async throws {
        try await verifyEpisodeReleaseRefresh(coverHome: true)
    }

    func testEpisodeAiringDuringAnUnpublishedHistoryReadQueuesAFreshRead() async throws {
        try await verifyEpisodeReleaseRefresh(coverHome: false)
    }

    private func verifyEpisodeReleaseRefresh(coverHome: Bool) async throws {
        let firstRead = expectation(description: "Provider captured pre-release history")
        let gate = HomeHeroLoadingGate()
        let reads = Mutex(0)
        let availableAt = Mutex<Date?>(nil)
        let provider = ToggleLatestProvider(items: []) {
            let playable = availableAt.withLock { $0.map { $0 <= Date() } == true }
            let first = reads.withLock { $0 += 1; return $0 == 1 }
            if first {
                firstRead.fulfill()
                if !coverHome { await gate.wait() }
            }
            return playable ? [MediaItem(id: "e8", title: "Episode 8", kind: .episode, seriesID: "show")] : []
        }
        let model = HomeViewModel(accounts: [.init(account: provider.account, provider: provider)],
                                  layoutStore: InMemoryHomeLayoutStore())
        defer { gate.opened.withLock { $0 = true }; model.invalidate() }
        let load = Task { await model.load() }
        await fulfillment(of: [firstRead], timeout: 5)
        if coverHome { await load.value }
        let observer = Color.clear.refreshHomeAtContentBoundaries(model, visibility: .default, isVisible: true)
        var air = Date()
        try await withWindow(observer, sizeClass: .compact) { window in
            air = Date().addingTimeInterval(1)
            availableAt.withLock { $0 = air }
            let episode = UpcomingEpisode(seriesIdentity: .external(source: "tvdb", value: "42"),
                                          seasonNumber: 3, episodeNumber: 8, airDate: air,
                                          datePrecision: .dateAndTime, source: .tvmaze, refreshedAt: Date())
            let releases = UpcomingReleaseBuilder.episodes([episode], for: MediaItem(
                id: "show", title: "Returning series", kind: .series, sourceAccountID: provider.account.id
            ))
            await model.upcoming.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { .init(releases: releases) }
            try await self.settle(window)
            XCTAssertLessThan(Date(), air)
            if !coverHome {
                try await Task.sleep(for: .seconds(max(0, air.timeIntervalSinceNow)))
                try await self.settle(window)
                gate.opened.withLock { $0 = true }
                await load.value
                try await self.assertPlayableEpisode(on: model)
            }
        }
        if coverHome {
            try await Task.sleep(for: .seconds(max(0, air.timeIntervalSinceNow)))
            XCTAssertEqual(reads.withLock { $0 }, 1, "A covered Home must not fetch at air time")
            try await withWindow(observer, sizeClass: .compact) { _ in
                try await self.assertPlayableEpisode(on: model)
            }
        }
    }

    private func assertPlayableEpisode(on model: HomeViewModel) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while model.state.value?.continueWatching.first?.id != "e8", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(model.state.value?.continueWatching.map(\.id), ["e8"])
    }

    func testPaintedHeroRetiresWhenAConfirmedEmptyCurationArrives() async throws {
        let app = PlozziOSAppModel()
        let original = app.profiles.activeProfileID
        let profile = app.profiles.add(name: "Empty hero curation fixture", isAwaitingSetup: false)
        app.selectProfile(profile.id)
        defer {
            app.selectProfile(original)
            app.profiles.remove(profile.id)
        }
        let heroMovie = MediaItem(
            id: "hero-movie", title: "Cached hero", kind: .movie,
            allowsTitleBasedMetadataMatching: false
        )
        app.settings.hero.settings.sources = [.recentlyAdded]
        app.settings.hero.settings.collections = []
        for sizeClass in [UserInterfaceSizeClass.compact, .regular] {
            let provider = ToggleLatestProvider(items: [heroMovie])
            app.settings.hero.settings.isEnabled = true
            let model = HomeViewModel(
                accounts: [ResolvedAccount(account: provider.account, provider: provider)],
                layoutStore: InMemoryHomeLayoutStore(),
                currentVisibility: { app.settings.homeVisibility.visibility }
            )
            await model.load()
            let home = NavigationStack {
                PlozziOSHomeView(appModel: app, viewModel: model, onAddServer: {}, onShowSettings: {})
            }
            .environment(app)
            .environment(HeroTrailerController())
            .environment(PlozziOSSidebarGeometryModel())
            try await withWindow(home, sizeClass: sizeClass) { window in
                let scroll = try XCTUnwrap(self.scrollViews(in: window).first)
                try await self.settle(window)
                try await Task.sleep(for: .milliseconds(400))
                window.layoutIfNeeded()

                provider.setItems([])
                await model.load(showLoadingState: false)
                try await self.settle(window)
                try await Task.sleep(for: .milliseconds(500))
                window.layoutIfNeeded()
                let withConfirmedEmpty = scroll.contentSize.height

                app.settings.hero.settings.isEnabled = false
                try await self.settle(window)
                try await Task.sleep(for: .milliseconds(400))
                window.layoutIfNeeded()
                XCTAssertEqual(
                    withConfirmedEmpty, scroll.contentSize.height, accuracy: 1,
                    "A confirmed empty curation must retire the hero instead of leaving a skeleton."
                )
            }
        }
    }

    func testHomeHeroShowsTitleAndPlayBeforeASlowLogoResolves() async throws {
        let app = PlozziOSAppModel()
        let original = app.profiles.activeProfileID
        let profile = app.profiles.add(name: "Slow logo fixture", isAwaitingSetup: false)
        app.selectProfile(profile.id)
        defer {
            app.selectProfile(original)
            app.profiles.remove(profile.id)
        }
        let item = MediaItem(
            id: "slow-logo-fixture", title: "SIGNAL", kind: .movie,
            overview: "Across the stars.", officialRating: "PG", genres: ["Documentary"],
            allowsTitleBasedMetadataMatching: false
        )
        let lookup = HomeHeroLoadingGate()
        let requested = Mutex(false)
        defer { lookup.opened.withLock { $0 = true } }
        let slowLogo = HeroLogoFallback(for: item) {
            requested.withLock { $0 = true }
            await lookup.wait()
            return nil
        }
        let foreground = PlozziOSHomeHeroForeground(
            item: item, detailItem: item, watchlistItem: item,
            presentation: HeroPresentation(item: item, artworkStyle: .compactPortrait, surface: .home),
            style: .compactPortrait, onPlay: { _ in },
            logoFallbackOverride: slowLogo
        )
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .environment(app)
        try await withWindow(foreground, sizeClass: .compact) { window in
            let requestDeadline = ContinuousClock.now + .seconds(5)
            while !requested.withLock({ $0 }), ContinuousClock.now < requestDeadline {
                await Task.yield()
            }
            XCTAssertTrue(requested.withLock { $0 }, "The optional logo lookup must be in flight.")
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "slow-logo-title-and-play"
            attachment.lifetime = .keepAlways
            self.add(attachment)
            let frames = try HeroTextInk.frames(in: image, terms: ["Play"], darkTerms: ["Play"])
            let play = try XCTUnwrap(frames["Play"], "Play must stay usable while an optional logo loads.")
            let pending = try self.recognizedText(in: image).compactMap { $0.topCandidates(1).first?.string }
            XCTAssertFalse(pending.contains { $0.localizedCaseInsensitiveContains(item.title) },
                           "Home must not flash the fallback title before the logo resolves.")

            lookup.opened.withLock { $0 = true }
            let deadline = ContinuousClock.now + .seconds(5)
            var resolved: UIImage
            repeat {
                try await self.settle(window)
                resolved = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                if try self.recognizedText(in: resolved).contains(where: {
                    $0.topCandidates(1).first?.string.localizedCaseInsensitiveContains(item.title) == true
                }) { break }
            } while ContinuousClock.now < deadline
            let settled = try HeroTextInk.frames(in: resolved, terms: [item.title, "Play"], darkTerms: ["Play"])
            XCTAssertNotNil(settled[item.title], "Show the title when the lookup confirms there is no logo.")
            XCTAssertEqual(try XCTUnwrap(settled["Play"]).midY, play.midY, accuracy: 1)
        }
    }

    func testActualHomeRemovesCompletedEmptyHeroWithoutChangingItsSettings() async throws {
        let app = PlozziOSAppModel()
        let original = app.profiles.activeProfileID
        let profile = app.profiles.add(name: "Empty Hero fixture", isAwaitingSetup: false)
        app.selectProfile(profile.id)
        defer {
            app.selectProfile(original)
            app.profiles.remove(profile.id)
        }
        let provider = EmptyHeroHomeProvider()
        let model = HomeViewModel(
            accounts: [ResolvedAccount(account: provider.account, provider: provider)],
            layoutStore: InMemoryHomeLayoutStore(),
            currentVisibility: { app.settings.homeVisibility.visibility }
        )
        await model.load()
        XCTAssertNotNil(model.state.value)
        app.settings.hero.settings.sources = [.collection]
        app.settings.hero.settings.collections = []
        app.settings.hero.settings.isEnabled = false
        for sizeClass in [UserInterfaceSizeClass.compact, .regular] {
            let home = NavigationStack {
                PlozziOSHomeView(appModel: app, viewModel: model, onAddServer: {}, onShowSettings: {})
            }
            .environment(app)
            .environment(HeroTrailerController())
            try await withWindow(home, sizeClass: sizeClass) { window in
                let scroll = try XCTUnwrap(self.scrollViews(in: window).first)
                let rowsHeight = scroll.contentSize.height
                let rowsInset = scroll.adjustedContentInset.top
                app.settings.hero.settings.isEnabled = true
                try await self.settle(window)
                try await Task.sleep(for: .milliseconds(500))
                window.layoutIfNeeded()
                XCTAssertEqual(scroll.contentSize.height, rowsHeight, accuracy: 1,
                               "An empty curation must remove the Hero and its reserved height.")
                XCTAssertEqual(scroll.adjustedContentInset.top, rowsInset, accuracy: 1)
                XCTAssertTrue(app.settings.hero.settings.isEnabled)
                XCTAssertEqual(app.settings.hero.settings.sources, [.collection])

                app.settings.hero.settings.collections = [
                    HeroCollectionSelection(
                        accountID: "unavailable-account", libraryID: "movies",
                        collectionID: "missing-collection", title: "Unavailable collection"
                    )
                ]
                try await self.settle(window)
                try await Task.sleep(for: .milliseconds(500))
                window.layoutIfNeeded()
                XCTAssertEqual(scroll.contentSize.height, rowsHeight, accuracy: 1,
                               "An unavailable saved collection must also finish without a placeholder.")
                XCTAssertEqual(app.settings.hero.settings.collections.count, 1,
                               "Presentation must not erase saved collection choices.")
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "empty-hero-\(sizeClass)"
                attachment.lifetime = .keepAlways
                self.add(attachment)
                app.settings.hero.settings.isEnabled = false
                app.settings.hero.settings.collections = []
            }
        }
    }

    func testPortraitAndLandscapeFirstPaintIdentitiesCannotReuseEachOthersPinnedArtwork() {
        let identity = "home:movie"
        XCTAssertEqual(PlozziOSHeroArtworkFallback.cacheIdentity(identity, style: .landscape), identity)
        XCTAssertNotEqual(
            PlozziOSHeroArtworkFallback.cacheIdentity(identity, style: .compactPortrait),
            PlozziOSHeroArtworkFallback.cacheIdentity(identity, style: .landscape)
        )
        XCTAssertEqual(PlozziOSHeroArtworkFallback.cacheIdentity(identity, style: .compactPortrait),
                       "\(identity)|portrait-hero-v1")
    }

    func testOnlyCompactHeroesRequestThePortraitSelectionRegardlessOfLogoTiming() async throws {
        let portrait = try XCTUnwrap(URL(string: "https://metadata.example.test/clean-portrait.jpg"))
        let landscape = try XCTUnwrap(URL(string: "https://metadata.example.test/clean-landscape.jpg"))
        let cache = MetadataDiskCache(directory: nil)
        let router = heroArtworkRouter(settings: HeroArtworkProviderSettings(), cache: cache)
        var item = MediaItem(id: "movie", title: "Movie", kind: .movie, providerIDs: ["Tmdb": "42"])
        for (prefersPortrait, artwork) in [(true, portrait), (false, landscape)] {
            await cache.store(artwork, for: ArtworkRouter.providerCacheKey(
                query: MetadataQuery(item), kind: .hero, source: .tmdb, prefersPortraitHero: prefersPortrait
            ))
        }
        for hasLogo in [false, true] {
            item.logoURL = hasLogo ? URL(string: "https://library.example.test/logo.png") : nil
            for surfaceRole in [HeroTrailerSurfaceRole.home, .detail] {
                for style in [HeroArtworkStyle.compactPortrait, .landscape] {
                    let resolved = await PlozziOSHeroArtworkFallback.resolve(
                        for: item, style: style, surfaceRole: surfaceRole, router: router
                    )
                    XCTAssertEqual(resolved, style == .compactPortrait ? portrait : landscape)
                }
            }
        }
    }

    func testExternalHeroFallbackPlacementsMatchTheLibraryArtworkLadder() throws {
        let poster = try XCTUnwrap(URL(string: "https://library.example.test/poster.jpg"))
        let backdrop = try XCTUnwrap(URL(string: "https://library.example.test/backdrop.jpg"))
        let logo = try XCTUnwrap(URL(string: "https://library.example.test/logo.png"))
        for surfaceRole in [HeroTrailerSurfaceRole.home, .detail] {
            for style in [HeroArtworkStyle.compactPortrait, .landscape] {
                for hasLogo in [false, true] {
                    let item = MediaItem(
                        id: "hero-ladder", title: "Movie", kind: .movie,
                        posterURL: poster, backdropURL: backdrop, logoURL: hasLogo ? logo : nil
                    )
                    let presentation = HeroPresentation(
                        item: item, artworkStyle: style, surface: surfaceRole == .home ? .home : .detail
                    )
                    let placements = PlozziOSHeroArtworkFallback.placements(
                        surfaceRole: surfaceRole
                    )
                    let backdropPlacement: ArtworkPlacement = surfaceRole == .home ? .homeHero : .detailBackdrop
                    XCTAssertEqual(
                        placements, [backdropPlacement, .poster]
                    )
                    XCTAssertEqual(
                        presentation.artworkReferences,
                        placements.flatMap { item.artworkReferences(for: $0) }
                    )
                    XCTAssertFalse(placements.contains(.episodeThumbnail))
                }
            }
        }
    }

    func testExternalPosterOnlyHeroesRemainAvailableUntilTheirProviderIsDisabled() async throws {
        let poster = try XCTUnwrap(URL(string: "https://metadata.example.test/poster-only.jpg"))
        let settings = HeroArtworkProviderSettings()
        let router = heroArtworkRouter(settings: settings)
        for surfaceRole in [HeroTrailerSurfaceRole.home, .detail] {
            for style in [HeroArtworkStyle.compactPortrait, .landscape] {
                var item = MediaItem(
                    id: "poster-only", title: "Poster Only", kind: .movie, posterURL: poster
                )
                item.metadataProvenance[.posterURL] = MetadataAttribution(source: .tmdb)
                let presentation = HeroPresentation(
                    item: item, artworkStyle: style, surface: surfaceRole == .home ? .home : .detail
                )
                XCTAssertTrue(presentation.artworkReferences.isEmpty, "External art must not bypass the router.")
                settings.save(.init(orderMode: .custom, enabledOrder: ["tmdb"]))
                let resolved = await PlozziOSHeroArtworkFallback.resolve(
                    for: item, style: style, surfaceRole: surfaceRole, router: router
                )
                XCTAssertEqual(resolved, poster)
                settings.save(.init(orderMode: .custom, disabledOrder: ["tmdb"]))
                let disabled = await PlozziOSHeroArtworkFallback.resolve(
                    for: item, style: style, surfaceRole: surfaceRole, router: router
                )
                XCTAssertNil(disabled, "Do not restore disabled-provider posters through a raw URL fallback.")
            }
        }
    }

    func testExternalHeroFallbackIsIndependentOfWhetherTheLogoHasResolved() async throws {
        let poster = try XCTUnwrap(URL(string: "https://metadata.example.test/poster.jpg"))
        let backdrop = try XCTUnwrap(URL(string: "https://metadata.example.test/backdrop.jpg"))
        let logo = try XCTUnwrap(URL(string: "https://library.example.test/logo.png"))
        let router = heroArtworkRouter(settings: HeroArtworkProviderSettings())
        for surfaceRole in [HeroTrailerSurfaceRole.home, .detail] {
            for style in [HeroArtworkStyle.compactPortrait, .landscape] {
                for hasLogo in [false, true] {
                    var item = MediaItem(
                        id: "both-placements", title: "Movie", kind: .movie,
                        posterURL: poster, backdropURL: backdrop, logoURL: hasLogo ? logo : nil
                    )
                    item.metadataProvenance[.posterURL] = MetadataAttribution(source: .tmdb)
                    item.metadataProvenance[.backdropURL] = MetadataAttribution(source: .tmdb)
                    let presentation = HeroPresentation(
                        item: item, artworkStyle: style, surface: surfaceRole == .home ? .home : .detail
                    )
                    XCTAssertTrue(presentation.artworkReferences.isEmpty)
                    let resolved = await PlozziOSHeroArtworkFallback.resolve(
                        for: item, style: style, surfaceRole: surfaceRole, router: router
                    )
                    XCTAssertEqual(resolved, backdrop)
                }
            }
        }
    }

    func testExternalHeroPosterFallbackDoesNotUseAnEpisodesCachedStill() async throws {
        let still = try XCTUnwrap(URL(string: "https://metadata.example.test/episode-still.jpg"))
        var item = MediaItem(id: "episode", title: "Episode", kind: .episode, posterURL: still)
        item.parentTitle = "Show"
        item.seriesID = "show"
        item.metadataProvenance[.posterURL] = MetadataAttribution(source: .tmdb)
        let router = heroArtworkRouter(settings: HeroArtworkProviderSettings())
        for surfaceRole in [HeroTrailerSurfaceRole.home, .detail] {
            for style in [HeroArtworkStyle.compactPortrait, .landscape] {
                let resolved = await PlozziOSHeroArtworkFallback.resolve(
                    for: item, style: style, surfaceRole: surfaceRole, router: router
                )
                XCTAssertNil(resolved, "A show-level hero fallback must never reinterpret an episode still as a poster.")
            }
        }
    }

    private func heroArtworkRouter(
        settings: HeroArtworkProviderSettings, cache: MetadataDiskCache = MetadataDiskCache(directory: nil)
    ) -> ArtworkRouter {
        ArtworkRouter(
            config: .init(tmdb: .disabled),
            cache: cache,
            enrichmentBaseline: .init(order: [.tmdb], priority: .init(rules: [])),
            settingsStore: settings
        )
    }

    func testHeroSettingRemovesPlaceholderAndContentWithoutLeavingSpace() async throws {
        for sizeClass in [UserInterfaceSizeClass.compact, .regular] {
            for showsContent in [false, true] {
                let model = HeroFixtureModel()
                let style: HeroArtworkStyle = sizeClass == .compact ? .compactPortrait : .landscape
                let fixture = HeroFixture(model: model, style: style, showsContent: showsContent)
                try await withWindow(fixture, sizeClass: sizeClass) { window in
                    try self.assertHeroVisible(in: window)

                    model.settings.isEnabled = false
                    try await self.settle(window)
                    try self.assertRowsOnly(in: window)

                    model.settings.isEnabled = true
                    model.settings.sources = []
                    try await self.settle(window)
                    try self.assertRowsOnly(in: window)

                    model.settings.sources = HeroSettings.default.sources
                    try await self.settle(window)
                    try self.assertHeroVisible(in: window)
                }
            }
        }
    }

    func testEmptyAndPendingHeroSlotsUseTheSamePhoneAndTabletGeometry() async throws {
        for sizeClass in [UserInterfaceSizeClass.compact, .regular] {
            let model = HeroFixtureModel()
            model.settings.sources = [.collection]
            model.settings.collections = []
            let style: HeroArtworkStyle = sizeClass == .compact ? .compactPortrait : .landscape
            try await withWindow(HeroFixture(model: model, style: style, showsContent: false), sizeClass: sizeClass) {
                window in
                try self.assertRowsOnly(in: window)
                model.settings.collections = [
                    .init(accountID: "account", collectionID: "collection", title: "Collection")
                ]
                try await self.settle(window)
                try self.assertHeroVisible(in: window)
                model.recomputeComplete = true
                try await self.settle(window)
                try self.assertRowsOnly(in: window)
                model.hasItems = true
                try await self.settle(window)
                try self.assertHeroVisible(in: window)
            }
        }
    }

    func testColdLoadingScreenOmitsHeroOnFirstPaintAndRespondsToSettings() async throws {
        let app = PlozziOSAppModel()
        let original = app.profiles.activeProfileID
        let profile = app.profiles.add(name: "Cold Hero fixture", isAwaitingSetup: false)
        app.selectProfile(profile.id)
        defer {
            app.selectProfile(original)
            app.profiles.remove(profile.id)
        }
        app.settings.homeVisibility.applyRows(
            .init(enabled: [.global(.recentlyAdded)],
                  disabled: [.global(.continueWatching), .global(.watchlist), .libraries]),
            choices: HomeRowChoice.shared
        )
        let provider = EmptyHeroHomeProvider()
        for sizeClass in [UserInterfaceSizeClass.compact, .regular] {
            let model = HomeViewModel(
                accounts: [ResolvedAccount(account: provider.account, provider: provider)],
                layoutStore: InMemoryHomeLayoutStore(), contentStore: NoOpHomeContentStore(),
                currentVisibility: { app.settings.homeVisibility.visibility },
                isLoadingAllowed: { false }
            )
            defer { model.invalidate() }
            app.settings.hero.settings.sources = [.recentlyAdded]
            app.settings.hero.settings.isEnabled = false
            let home = PlozziOSHomeView(appModel: app, viewModel: model, onAddServer: {}, onShowSettings: {})
                .environment(app)
                .environment(HeroTrailerController())
                .environment(PlozziOSSidebarGeometryModel())
            try await withWindow(home, sizeClass: sizeClass) { window in
                let scroll = try XCTUnwrap(self.scrollViews(in: window).first)
                let rowsHeight = scroll.contentSize.height
                let rowsTop = scroll.convert(.zero, to: window).y - scroll.contentOffset.y
                XCTAssertGreaterThanOrEqual(rowsTop, window.safeAreaInsets.top + 44 - 1)

                app.settings.hero.settings.isEnabled = true
                try await self.settle(window)
                let addedHeight = scroll.contentSize.height - rowsHeight
                if sizeClass == .compact {
                    let inset = try XCTUnwrap(window.rootViewController?.view.safeAreaInsets.top)
                    let reserved = addedHeight + inset + 44
                    let expected = PlozziOSHeroMetrics.height(
                        style: .compactPortrait, surfaceRole: .home, dynamicTypeSize: .large,
                        containerHeight: window.bounds.height
                    )
                    XCTAssertEqual(reserved, expected, accuracy: 1)
                } else {
                    XCTAssertGreaterThan(addedHeight, 520, "The hero must reserve its band.")
                    XCTAssertLessThanOrEqual(addedHeight, 712, "The hero must not take the whole page.")
                }

                app.settings.hero.settings.sources = []
                try await self.settle(window)
                XCTAssertEqual(scroll.contentSize.height, rowsHeight, accuracy: 1)

                app.settings.hero.settings.sources = [.collection]
                app.settings.hero.settings.collections = []
                try await self.settle(window)
                XCTAssertEqual(scroll.contentSize.height, rowsHeight, accuracy: 1,
                               "Known-empty Collections must not reserve a Hero even on the first Home load.")
            }
        }
    }

    func testMixedHomeRowsKeepTheirSlotsAsIndependentSourcesFinish() async throws {
        let suite = "MixedHome.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let accounts = AccountStore(secureStore: InMemorySecureStore())
        let app = PlozziOSAppModel(accountStore: accounts, profileStore: ProfileStore(defaults: defaults))
        let url = try cacheRecentHeroArtwork()
        defer { ArtworkSession.shared.configuration.urlCache?.removeCachedResponse(for: URLRequest(url: url)) }
        let provider = EmptyHeroHomeProvider(artworkURL: url)
        app.accountsProviders.registry.register(.jellyfin) { _ in provider }
        try accounts.add(provider.account, token: "fixture")
        let id = provider.account.id
        let profile = app.profiles.add(name: "Viewer", activeAccountIDs: [id], isAwaitingSetup: false)
        app.selectProfile(profile.id)
        app.settings.hero.settings.sources = [.recentlyAdded]
        app.settings.hero.settings.autoAdvance = false
        let library = AggregatedLibrary(
            accountID: id, accountName: "Viewer", serverName: "Fixture", providerKind: .jellyfin,
            library: .init(id: "movies", title: "Films", kind: .movie)
        )
        let server = HomeServerRowDefinition(
            accountID: id, serverName: "Fixture", providerKind: .jellyfin,
            section: .init(id: "picks", kind: .recommendations, title: "Server picks")
        )
        let catalog = HomeSectionCatalog(libraries: [library], serverRows: [server], recommendations: [
            library.key: [.init(id: "classics", title: "Classics", items: [])]
        ])
        let settings = app.settings.homeVisibility
        let list = CollectionSection(name: "Festival picks", sources: [.init(mdbList: .init(id: 42, title: "Films"))])
        try settings.saveCollectionSection(list, catalog: catalog)
        let weekly = try settings.addUpcomingRow(
            name: "This week", categories: [.otherEpisodes], appearance: .init(style: .landscape), catalog: catalog
        )
        settings.setUpcomingCategories([.movies], for: .global(.upcoming))
        let recent = HomeRowID.library(library.key, kind: .recentlyAdded)
        let hub = HomeRowID.library(key: library.key, section: "classics")
        let order: [HomeRowID] = [.global(.upcoming), list.rowID, recent, weekly, .liveTV, hub, server.id, .global(.recentlyAdded)]
        let choices = catalog.availableChoices(in: settings.visibility)
        settings.applyRows(.init(enabled: order, disabled: choices.map(\.id).filter { !order.contains($0) }), choices: choices)
        let channels = HomeLiveTVSnapshot(channels: [.init(
            route: .init(profileID: profile.id, channelID: "news", sourceID: "tv",
                         sourceAuthorizationID: "approval", serverAuthorizationID: "servers"),
            name: "News", sourceName: "Fixture", number: 1
        )])
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for hero in [false, true] {
            app.settings.hero.settings.isEnabled = hero
            if hero {
                app.settings.navigation.updateContentLibraries([library], accountIDs: [id], unreachableAccountIDs: [])
            }
            let preparation = HomeHeroLoadingGate(), movies = HomeHeroLoadingGate(), listRead = HomeHeroLoadingGate()
            let source = EmptyHeroHomeProvider(moviesGate: movies, artworkURL: url)
            let reader = MDBListHomeContext(isCurrent: { true }, allowsDiscovery: { true }) { _, _, _, _, _ in
                await listRead.wait()
                return HomeRowPage(items: [.init(id: "festival", title: "Festival film", kind: .movie)], nextOffset: nil)
            }
            let model = HomeViewModel(
                accounts: [.init(account: source.account, provider: source)], mdbListHome: reader,
                layoutStore: InMemoryHomeLayoutStore(), currentVisibility: { settings.visibility },
                prepareVisibility: { await preparation.wait() }
            )
            defer {
                for gate in [preparation, movies, listRead] { gate.opened.withLock { $0 = true } }
                model.invalidate()
            }
            let liveTV = HomeLiveTVModel(profileID: profile.id)
            let home = PlozziOSHomeView(appModel: app, viewModel: model, onAddServer: {}, onShowSettings: {})
                .environment(app)
                .environment(HeroTrailerController())
                .environment(PlozziOSSidebarGeometryModel())
                .environment(\.plozzMetrics, .touch(density: .standard))
                .modifier(PreparingLiveTV(model: liveTV))
            let sizeClass: UserInterfaceSizeClass = scene.traitCollection.horizontalSizeClass == .regular ? .regular : .compact
            try await withWindow(home, sizeClass: sizeClass, windowSize: scene.coordinateSpace.bounds.size) { window in
                let scroll = try XCTUnwrap(self.scrollViews(in: window).first)
                let height = scroll.contentSize.height
                let offset = scroll.contentOffset.y
                var festivalY: CGFloat?
                @MainActor func check(_ phase: String, until ready: () -> Bool = { true }) async throws {
                    let deadline = ContinuousClock.now + .seconds(5)
                    while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
                    try await self.settle(window)
                    let label = "mixed-home-hero-\(hero)-\(phase)"
                    XCTAssertTrue(ready(), label)
                    XCTAssertTrue(self.scrollViews(in: window).first === scroll, label)
                    XCTAssertEqual(scroll.contentSize.height, height, accuracy: 1, label)
                    XCTAssertEqual(scroll.contentOffset.y, offset, accuracy: 1, label)
                    let content = model.state.value ?? model.loadingPresentationContent
                    let entries = model.presentationRows(
                        rows: PlozziOSHomeView.homeRows(for: content, appModel: app, viewModel: model),
                        content: content, visibility: settings.visibility, liveTV: liveTV.snapshot,
                        fallbacks: PlozziOSTabShell.homeRowFallbacks(
                            appModel: app, viewModel: model, preparingLiveTV: liveTV.snapshot.isEmpty
                        )
                    )
                    XCTAssertEqual(entries.map(\.id), order, label)
                    let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    }
                    let attachment = XCTAttachment(image: image)
                    attachment.name = label
                    attachment.lifetime = .keepAlways
                    self.add(attachment)
                    if hero, phase == "list" {
                        let frames = try HeroTextInk.frames(in: image, terms: ["Available movie", "Play"], darkTerms: ["Play"])
                        XCTAssertNotNil(frames["Available movie"], label)
                        XCTAssertNotNil(frames["Play"], label)
                    }
                    if !hero {
                        let lines = try self.recognizedText(in: image, level: .fast)
                        let heading = try XCTUnwrap(lines.first {
                            $0.topCandidates(1).first?.string.localizedCaseInsensitiveContains("Festival picks") == true
                        }, "\(label) \(lines.compactMap { $0.topCandidates(1).first?.string })")
                        let y = (1 - heading.boundingBox.midY) * image.size.height
                        if let festivalY { XCTAssertEqual(y, festivalY, accuracy: 2, label) }
                        else { festivalY = y }
                        let aboveFestival = lines.filter { $0.boundingBox.midY > heading.boundingBox.midY }
                        XCTAssertEqual(aboveFestival.contains {
                            $0.topCandidates(1).first?.string.localizedCaseInsensitiveContains("No upcoming releases") == true
                        }, phase == "empty", label)
                    }
                }
                try await check("initial")
                preparation.opened.withLock { $0 = true }
                try await check("server") {
                    model.state.value?.latest.first?.id == "movie" && model.state.value?.serverRows.first?.failure != nil
                }
                liveTV.publish(channels)
                try await check("channels")
                await model.upcoming.refresh(scope: suite, namespace: suite, isCurrent: { true }) { .init() }
                try await check("empty")
                let date = Date().addingTimeInterval(86_400)
                let movie = UpcomingRelease(id: "film", titleKey: "film", item: .init(id: "film", title: "Opening night", kind: .movie),
                                            date: date, datePrecision: .dateOnly, kind: .digital, interests: [.watchlist])
                let episode = UpcomingRelease(id: "ep", titleKey: "ep", item: .init(id: "ep", title: "New episode", kind: .series),
                                              date: date, datePrecision: .dateOnly, kind: .episode, interests: [.watching])
                await model.upcoming.refresh(scope: suite, namespace: suite, force: true, isCurrent: { true }) {
                    .init(releases: [movie, episode])
                }
                try await check("releases")
                movies.opened.withLock { $0 = true }
                try await check("library") { model.state.value?.librarySections.first?.sections.first?.items.first?.id == "local" }
                listRead.opened.withLock { $0 = true }
                try await check("list") { model.hasCompletedLiveLoad && !model.isRefreshing }
                let content = try XCTUnwrap(model.state.value)
                XCTAssertEqual(content.collectionRows.first?.items.first?.id, "festival")
                XCTAssertEqual(Set(content.sectionIssues.map(\.id)), [hub, server.id])
            }
        }
    }

    private func cacheRecentHeroArtwork() throws -> URL {
        let url = try XCTUnwrap(URL(string: "https://hero-preview.invalid/\(UUID()).png"))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 450)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 800, height: 450))
        }
        let cache = try XCTUnwrap(ArtworkSession.shared.configuration.urlCache)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "image/png", "Cache-Control": "max-age=86400"]
        ))
        cache.storeCachedResponse(CachedURLResponse(response: response, data: try XCTUnwrap(image.pngData())),
                                  for: URLRequest(url: url))
        return url
    }

    func testEmptyHistoryShowsRecentHeroWhileLibraryInventoryIsPending() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ColdHero-\(UUID())"))
        let app = PlozziOSAppModel(
            accountStore: AccountStore(secureStore: InMemorySecureStore()),
            profileStore: ProfileStore(defaults: defaults)
        )
        let url = try cacheRecentHeroArtwork()
        defer { ArtworkSession.shared.configuration.urlCache?.removeCachedResponse(for: URLRequest(url: url)) }
        app.settings.hero.settings = .default
        app.settings.homeVisibility.applyRows(
            .init(enabled: [.libraries], disabled: [.global(.recentlyAdded), .global(.continueWatching), .global(.watchlist)]),
            choices: HomeRowChoice.shared
        )
        for sizeClass in [UserInterfaceSizeClass.compact, .regular] {
            let inventory = HomeHeroLoadingGate()
            let provider = EmptyHeroHomeProvider(inventoryGate: inventory, artworkURL: url)
            let model = HomeViewModel(
                accounts: [ResolvedAccount(account: provider.account, provider: provider)],
                layoutStore: InMemoryHomeLayoutStore(), contentStore: InMemoryHomeContentStore(),
                currentVisibility: { app.settings.homeVisibility.visibility }
            )
            defer { inventory.opened.withLock { $0 = true }; model.invalidate() }
            let home = NavigationStack {
                PlozziOSHomeView(appModel: app, viewModel: model, onAddServer: {}, onShowSettings: {})
            }
            .environment(app)
            .environment(HeroTrailerController())
            .environment(PlozziOSSidebarGeometryModel())
            try await withWindow(home, sizeClass: sizeClass) { window in
                let loading = Task { await model.loadIfNeeded(for: app.settings.homeVisibility.visibility) }
                defer { loading.cancel() }
                let feedDeadline = ContinuousClock.now + .seconds(5)
                while !model.pendingHeroFeeds.isDisjoint(with: [.continueWatching, .recentlyAdded]),
                      ContinuousClock.now < feedDeadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertTrue(model.hasLiveContinueWatching)
                let content = try XCTUnwrap(model.state.value)
                XCTAssertTrue(content.continueWatching.isEmpty)
                XCTAssertEqual(content.latest.first?.id, "movie")
                let deadline = ContinuousClock.now + .seconds(5)
                var text = ""
                repeat {
                    try await self.settle(window)
                    text = try self.renderedText(in: window)
                } while (!text.contains("Play") || !text.localizedCaseInsensitiveContains("Available movie"))
                    && ContinuousClock.now < deadline
                XCTAssertTrue(model.loadingRows.contains(.libraries))
                XCTAssertTrue(text.localizedCaseInsensitiveContains("Available movie"), text)
                XCTAssertTrue(text.contains("Play"), text)
                let capture = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                })
                capture.name = "Recent hero before inventory-\(sizeClass)"
                capture.lifetime = .keepAlways
                self.add(capture)
                inventory.opened.withLock { $0 = true }
                await loading.value
            }
        }
    }

    func testActualHomeKeepsHeroAndScrollThroughPreparationAndPartialProviderResponses() async throws {
        let app = PlozziOSAppModel()
        let original = app.profiles.activeProfileID
        let profile = app.profiles.add(name: "Progressive Hero fixture", isAwaitingSetup: false)
        app.selectProfile(profile.id)
        defer {
            app.selectProfile(original)
            app.profiles.remove(profile.id)
        }
        app.settings.hero.settings.sources = [.recentlyAdded]
        app.settings.hero.settings.isEnabled = true
        app.settings.hero.settings.autoAdvance = false
        app.settings.homeVisibility.applyRows(
            .init(enabled: [.global(.recentlyAdded)],
                  disabled: [.global(.continueWatching), .global(.watchlist), .libraries]),
            choices: HomeRowChoice.shared
        )
        for sizeClass in [UserInterfaceSizeClass.compact, .regular] {
            for cached in [false, true] {
                let preparation = HomeHeroLoadingGate()
                let response = HomeHeroLoadingGate()
                let provider = EmptyHeroHomeProvider(latestGate: response)
                let store = InMemoryHomeContentStore()
                if cached {
                    store.saveHero((0..<2).map {
                        MediaItem(
                            id: "cached-\($0)", title: $0 == 0 ? "Cached sunrise" : "Cached sunset", kind: .movie,
                            allowsTitleBasedMetadataMatching: false
                        )
                    }, for: HeroConfigurationKey(settings: app.settings.hero.effectiveSettings))
                }
                let model = HomeViewModel(
                    accounts: [ResolvedAccount(account: provider.account, provider: provider)],
                    layoutStore: InMemoryHomeLayoutStore(), contentStore: store,
                    currentVisibility: { app.settings.homeVisibility.visibility },
                    prepareVisibility: { await preparation.wait() }
                )
                defer {
                    preparation.opened.withLock { $0 = true }
                    response.opened.withLock { $0 = true }
                    model.invalidate()
                }
                let home = PlozziOSHomeView(appModel: app, viewModel: model, onAddServer: {}, onShowSettings: {})
                    .environment(app)
                    .environment(HeroTrailerController())
                    .environment(PlozziOSSidebarGeometryModel())
                try await withWindow(home, sizeClass: sizeClass) { window in
                    let scroll = try XCTUnwrap(self.scrollViews(in: window).first)
                    let initialHeight = scroll.contentSize.height
                    let initialInset = scroll.adjustedContentInset.top
                    XCTAssertNil(model.state.value)
                    let initialText = try self.renderedText(in: window)
                    XCTAssertEqual(initialText.localizedCaseInsensitiveContains("Cached sunrise"), cached,
                                   "The durable carousel must paint before row preparation: \(initialText)")
                    let loading = Task { await model.load() }
                    defer { loading.cancel() }
                    preparation.opened.withLock { $0 = true }
                    let deadline = ContinuousClock.now + .seconds(3)
                    while model.state.value == nil, ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(5))
                    }
                    XCTAssertNotNil(model.state.value)
                    XCTAssertTrue(model.loadingRows.contains(.recentlyAdded))
                    try await Task.sleep(for: .milliseconds(500))
                    try await self.settle(window)
                    XCTAssertTrue(self.scrollViews(in: window).first === scroll,
                                  "The first publication must not replace the native scroll view.")
                    XCTAssertEqual(scroll.contentSize.height, initialHeight, accuracy: 1,
                                   "An incomplete empty curation must not collapse the hero.")
                    XCTAssertEqual(scroll.adjustedContentInset.top, initialInset, accuracy: 1)
                    let pendingText = try self.renderedText(in: window)
                    XCTAssertEqual(pendingText.localizedCaseInsensitiveContains("Cached sunrise"), cached, pendingText)
                    let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    })
                    attachment.name = "home-progressive-\(sizeClass)-cached-\(cached)"
                    attachment.lifetime = .keepAlways
                    self.add(attachment)
                    response.opened.withLock { $0 = true }
                    await loading.value
                    let refreshDeadline = ContinuousClock.now + .seconds(2)
                    while model.isRefreshing, ContinuousClock.now < refreshDeadline {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    try await self.settle(window)
                    XCTAssertFalse(model.isRefreshing, "The load chain must settle, including a follow-up reload.")
                    XCTAssertTrue(self.scrollViews(in: window).first === scroll)
                }
            }
        }
    }

    private func assertRowsOnly(in window: UIWindow) throws {
        XCTAssertNil(find("hero", in: window), "A disabled hero must not mount its content or placeholder.")
        let row = try XCTUnwrap(find("first-row", in: window))
        let frame = row.convert(row.bounds, to: window)
        XCTAssertEqual(frame.minY, window.safeAreaInsets.top + 44, accuracy: 1,
                       "The first row must start below navigation, without a hero-sized gap.")
    }

    private func renderedText(in window: UIWindow) throws -> String {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        return try recognizedText(in: image).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private func recognizedText(
        in image: UIImage, level: VNRequestTextRecognitionLevel = .accurate
    ) throws -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
        return request.results ?? []
    }

    private func assertHeroVisible(in window: UIWindow) throws {
        let hero = try XCTUnwrap(find("hero", in: window))
        let row = try XCTUnwrap(find("first-row", in: window))
        let heroFrame = hero.convert(hero.bounds, to: window)
        let rowFrame = row.convert(row.bounds, to: window)
        XCTAssertEqual(heroFrame.minY, 0, accuracy: 1, "Enabled heroes remain full bleed.")
        XCTAssertEqual(rowFrame.minY, heroFrame.maxY + 32, accuracy: 1)
    }

    private func find(_ identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        return view.subviews.lazy.compactMap { self.find(identifier, in: $0) }.first
    }

    private func scrollViews(in view: UIView) -> [UIScrollView] {
        (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
    }

    private func settle(_ window: UIWindow) async throws {
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        window.layoutIfNeeded()
    }

    private func withWindow<Content: View>(
        _ content: Content,
        sizeClass: UserInterfaceSizeClass,
        colorScheme: ColorScheme = .dark,
        windowSize: CGSize? = nil,
        exercise: (UIWindow) async throws -> Void
    ) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let size = windowSize ?? (sizeClass == .compact
            ? CGSize(width: 390, height: 844)
            : CGSize(width: 1024, height: 768))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let host = UIHostingController(rootView: content
            .environment(\.horizontalSizeClass, sizeClass)
            .environment(\.dynamicTypeSize, .large)
            .environment(\.plozziOSHeroContainerHeight, size.height)
            .environment(\.themePalette, colorScheme == .dark ? ThemePalette.dark : .light))
        host.additionalSafeAreaInsets.top = 44
        host.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await settle(window)
        try await exercise(window)
    }
}

private final class HeroArtworkProviderSettings: MetadataProviderSettingsStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var value = MetadataProviderSettings(orderMode: .custom, enabledOrder: ["tmdb"])

    func load() -> MetadataProviderSettings {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func save(_ value: MetadataProviderSettings) {
        lock.lock()
        defer { lock.unlock() }
        self.value = value
    }
}

@MainActor
@Observable
private final class HeroFixtureModel {
    var settings = HeroSettings.default
    var recomputeComplete = false
    var hasItems = false
}

private struct HeroFixture: View {
    let model: HeroFixtureModel
    let style: HeroArtworkStyle
    let showsContent: Bool

    var body: some View {
        let slot = HomeHeroSlotState.resolve(
            settings: model.settings, hasItems: showsContent || model.hasItems,
            recomputeComplete: model.recomputeComplete
        )
        PlozziOSHomeScrollView(heroActive: slot != .hidden) {
            Group {
                if slot == .content {
                    Color.blue.frame(height: 500)
                } else {
                    PlozziOSHomeHeroSkeleton(style: style)
                }
            }
            .background(FrameProbe(identifier: "hero"))
        } rows: {
            Color.red.frame(height: 120)
                .background(FrameProbe(identifier: "first-row"))
            Color.clear.frame(height: 1200)
        }
    }
}

private struct FrameProbe: UIViewRepresentable {
    let identifier: String

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.accessibilityIdentifier = identifier
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

private struct HomeWidthFixture: View {
    @Environment(PlozziOSAppModel.self) private var app
    let item: MediaItem
    let style: HeroArtworkStyle

    var body: some View {
        PlozziOSHomeHeroForeground(
            item: item, detailItem: item, watchlistItem: item,
            presentation: HeroPresentation(item: item, artworkStyle: style, surface: .home),
            style: style, onPlay: { _ in }
        )
        .background(FrameProbe(identifier: "reading-column"))
        .plozziOSHeroForegroundPlacement(style: style, logoSize: app.settings.hero.settings.logoSize)
    }
}

struct SeriesHeaderMobileProvider: MediaProvider {
    var artworkURL: URL? = nil
    var latestItems: [MediaItem] = []
    var itemLookup: (@Sendable (String) throws -> MediaItem)?
    var kind: ProviderKind { .jellyfin }
    var session: UserSession {
        UserSession(
            server: .init(id: "header-fixture", name: "Fixture", baseURL: URL(string: "https://fixture.invalid")!,
                          provider: kind),
            userID: "fixture", userName: "Fixture", deviceID: "fixture", accessToken: ""
        )
    }
    var show: MediaItem {
        MediaItem(
            id: "show", title: "Village stories", kind: .series,
            overview: "A quiet village beside the ocean.",
            posterURL: artworkURL, backdropURL: artworkURL,
            ratings: [.init(source: .imdb, value: 8.7, scale: .outOfTen)],
            allowsTitleBasedMetadataMatching: false, sourceAccountID: "header-fixture"
        )
    }
    var season: MediaItem {
        MediaItem(
            id: "season", title: "Season two", kind: .season, parentTitle: show.title,
            seasonNumber: 2, seriesID: show.id, allowsTitleBasedMetadataMatching: false,
            sourceAccountID: "header-fixture"
        )
    }
    var episode: MediaItem {
        MediaItem(
            id: "episode", title: "Secret doorway", kind: .episode, overview: "A secret doorway opens.",
            parentTitle: show.title, seasonNumber: 2, episodeNumber: 4, seriesID: show.id, seasonID: season.id,
            runtime: 1800, resumePosition: 120, ratings: [.init(source: .imdb, value: 2.3, scale: .outOfTen)],
            allowsTitleBasedMetadataMatching: false, sourceAccountID: "header-fixture"
        )
    }
    func item(id: String) async throws -> MediaItem {
        if let itemLookup { return try itemLookup(id) }
        guard let item = [show, season, episode].first(where: { $0.id == id }) else { throw AppError.notFound }
        return item
    }
    func children(of itemID: String) async throws -> [MediaItem] {
        itemID == show.id ? [season] : itemID == season.id ? [episode] : []
    }
    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [episode] }
    func latest(limit: Int) async throws -> [MediaItem] { Array(latestItems.prefix(limit)) }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

private final class ToggleLatestProvider: MediaProvider, @unchecked Sendable {
    let kind: ProviderKind = .jellyfin
    let account = Account(
        id: "toggle-latest-account",
        server: MediaServer(
            id: "toggle-latest-server", name: "Fixture",
            baseURL: URL(string: "https://fixture.invalid")!, provider: .jellyfin
        ),
        userID: "viewer", userName: "Viewer", deviceID: "fixture"
    )
    private let lock = NSLock()
    private var latestItems: [MediaItem]

    private let history: @Sendable () async -> [MediaItem]

    init(items: [MediaItem], history: @escaping @Sendable () async -> [MediaItem] = { [] }) {
        latestItems = items
        self.history = history
    }

    func setItems(_ newItems: [MediaItem]) {
        lock.lock(); defer { lock.unlock() }
        latestItems = newItems
    }

    var session: UserSession { account.session(token: "fixture") }

    func libraries() async throws -> [MediaLibrary] {
        [MediaLibrary(id: "movies", title: "Movies", kind: .movie)]
    }
    func continueWatching(limit: Int) async throws -> [MediaItem] { await history() }
    func latest(limit: Int) async throws -> [MediaItem] {
        lock.lock(); defer { lock.unlock() }
        return latestItems
    }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

private struct PreparingLiveTV: ViewModifier {
    let model: HomeLiveTVModel

    func body(content: Content) -> some View {
        content
            .environment(\.isPreparingHomeLiveTV, model.snapshot.isEmpty)
            .environment(\.homeLiveTVSnapshot, model.snapshot)
    }
}

private struct EmptyHeroHomeProvider: MediaProvider {
    var latestGate: HomeHeroLoadingGate? = nil
    var moviesGate: HomeHeroLoadingGate? = nil
    var inventoryGate: HomeHeroLoadingGate? = nil
    var artworkURL: URL? = nil
    let kind: ProviderKind = .jellyfin
    let account = Account(
        id: "empty-hero-account",
        server: MediaServer(
            id: "empty-hero-server", name: "Fixture",
            baseURL: URL(string: "https://fixture.invalid")!, provider: .jellyfin
        ),
        userID: "viewer", userName: "Viewer", deviceID: "fixture"
    )
    var session: UserSession { account.session(token: "fixture") }

    func libraries() async throws -> [MediaLibrary] {
        await inventoryGate?.wait()
        return [MediaLibrary(id: "movies", title: "Movies", kind: .movie)]
    }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] {
        await latestGate?.wait()
        return [MediaItem(id: "movie", title: "Available movie", kind: .movie, backdropURL: artworkURL,
                          allowsTitleBasedMetadataMatching: false)]
    }

    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        guard let moviesGate else { return MediaPage(items: [], startIndex: 0, totalCount: 0) }
        await moviesGate.wait()
        return MediaPage(items: [.init(id: "local", title: "Local film", kind: .movie)], startIndex: 0, totalCount: 1)
    }
    func libraryHubs(libraryID: String, kind: MediaItemKind, limit: Int) async throws -> [LibrarySection] {
        guard moviesGate != nil else { return [] }
        return [.init(id: "classics", title: "Classics", items: [])]
    }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

private final class HomeHeroLoadingGate: Sendable {
    let opened = Mutex(false)

    func wait() async {
        while !opened.withLock({ $0 }) {
            do { try await Task.sleep(for: .milliseconds(5)) }
            catch { return }
        }
    }
}

private final class NoScrollSeriesDetailProvider: MediaProvider, @unchecked Sendable {
    let kind: ProviderKind = .jellyfin
    private let seasonFetches = Mutex(0)

    var session: UserSession {
        UserSession(
            server: .init(
                id: "no-scroll-fixture", name: "Fixture",
                baseURL: URL(string: "https://fixture.invalid")!, provider: kind
            ),
            userID: "fixture", userName: "Fixture", deviceID: "fixture", accessToken: ""
        )
    }

    var show: MediaItem {
        MediaItem(
            id: "no-scroll-show", title: "Northern Lights", kind: .series,
            overview: "A quiet Arctic observatory tracks geomagnetic storms through the winter.",
            allowsTitleBasedMetadataMatching: false,
            sourceAccountID: "no-scroll-fixture"
        )
    }

    var season: MediaItem {
        MediaItem(
            id: "no-scroll-season-1", title: "Season 1", kind: .season,
            parentTitle: show.title, seasonNumber: 1, seriesID: show.id,
            allowsTitleBasedMetadataMatching: false,
            sourceAccountID: "no-scroll-fixture"
        )
    }

    var episode: MediaItem {
        MediaItem(
            id: "no-scroll-ep-1", title: "First Night", kind: .episode,
            overview: "The winter crew arrives at the station.",
            parentTitle: show.title, seasonNumber: 1, episodeNumber: 1,
            seriesID: show.id, seasonID: season.id,
            runtime: 2_700,
            allowsTitleBasedMetadataMatching: false,
            mediaInfo: MediaSourceMetadata(video: .init(width: 3840, height: 2160)),
            sourceAccountID: "no-scroll-fixture"
        )
    }

    func seasonChildrenFetchCount() -> Int {
        seasonFetches.withLock { $0 }
    }

    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }
    func item(id: String) async throws -> MediaItem {
        switch id {
        case show.id: return show
        case season.id: return season
        case episode.id: return episode
        default: throw AppError.notFound
        }
    }
    func children(of itemID: String) async throws -> [MediaItem] {
        switch itemID {
        case show.id:
            return [season]
        case season.id:
            seasonFetches.withLock { $0 += 1 }
            return [episode]
        default:
            return []
        }
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

@MainActor @Observable
private final class HeroAutoAdvanceFixtureState {
    struct Entry {
        let id: String
        let at: ContinuousClock.Instant
    }

    var items: [MediaItem]
    var autoAdvance: Bool
    var autoAdvanceSeconds: Int
    var latestPinned: Set<String> = []
    var settledHistory: [Entry] = []

    init(items: [MediaItem], autoAdvance: Bool, autoAdvanceSeconds: Int) {
        self.items = items
        self.autoAdvance = autoAdvance
        self.autoAdvanceSeconds = autoAdvanceSeconds
    }

    func recordPinned(_ pinned: Set<String>) {
        latestPinned = pinned
        guard pinned.count == 1, let id = pinned.first else { return }
        if settledHistory.last?.id != id {
            settledHistory.append(Entry(id: id, at: ContinuousClock.now))
        }
    }
}

private struct HeroAutoAdvanceFixtureView: View {
    let state: HeroAutoAdvanceFixtureState
    @State private var pullModel = PlozziOSHomeHeroPullModel()

    var body: some View {
        NavigationStack {
            PlozziOSHomeHeroCarousel(
                items: state.items,
                autoAdvance: state.autoAdvance,
                autoAdvanceSeconds: state.autoAdvanceSeconds,
                onPlay: { _ in },
                onPinnedItemsChanged: { state.recordPinned($0) },
                pullModel: pullModel
            )
            .environment(\.scenePhase, .active)
        }
    }
}
#endif
